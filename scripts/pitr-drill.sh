#!/usr/bin/env bash
# 백업·복구 훈련: RDS 자동 백업으로 "가장 최근 복구 가능 시점"에 새 DB를 만들고 RPO·RTO를 잰다.
# 복구본(seonchak-db-restore)은 훈련용이라 Terraform 밖에서 CLI로 만들고, 끝나면 바로 지운다.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=tmp/pitr; mkdir -p "$OUT"
DB=$(terraform -chdir=terraform output -raw db_identifier)
SG=$(aws rds describe-db-instances --db-instance-identifier "$DB" --query 'DBInstances[0].VpcSecurityGroups[0].VpcSecurityGroupId' --output text)
SUBNET=$(aws rds describe-db-instances --db-instance-identifier "$DB" --query 'DBInstances[0].DBSubnetGroup.DBSubnetGroupName' --output text)
PG=$(aws rds describe-db-instances --db-instance-identifier "$DB" --query 'DBInstances[0].DBParameterGroups[0].DBParameterGroupName' --output text)
T0=$(date -u +%Y-%m-%dT%H:%M:%SZ); T0S=$(date +%s)
LRT=$(aws rds describe-db-instances --db-instance-identifier "$DB" --query 'DBInstances[0].LatestRestorableTime' --output text)
echo "request_at=$T0 latest_restorable=$LRT" | tee "$OUT/meta.txt"
aws rds restore-db-instance-to-point-in-time --source-db-instance-identifier "$DB" \
  --target-db-instance-identifier seonchak-db-restore --use-latest-restorable-time \
  --db-instance-class db.t4g.micro --no-multi-az --no-publicly-accessible \
  --vpc-security-group-ids "$SG" --db-subnet-group-name "$SUBNET" --db-parameter-group-name "$PG" \
  --tags Key=Project,Value=seonchak Key=Purpose,Value=pitr-drill \
  --query 'DBInstance.DBInstanceStatus' --output text | tee -a "$OUT/meta.txt"
aws rds wait db-instance-available --db-instance-identifier seonchak-db-restore
T1S=$(date +%s)
EP=$(aws rds describe-db-instances --db-instance-identifier seonchak-db-restore --query 'DBInstances[0].Endpoint.Address' --output text)
echo "available_at=$(date -u +%Y-%m-%dT%H:%M:%SZ) rto_seconds=$((T1S - T0S)) endpoint_suffix=${EP#*.}" | tee -a "$OUT/meta.txt"
echo "$EP" > "$OUT/endpoint.txt"
