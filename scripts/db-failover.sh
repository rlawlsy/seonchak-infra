#!/usr/bin/env bash
# RDS Multi-AZ 강제 페일오버 중 신청 API(DB 쓰기) 오류 구간을 잰다.
# 사용: scripts/db-failover.sh <라벨>
set -euo pipefail
cd "$(dirname "$0")/.."
LABEL=${1:-run}
OUT=tmp/db-$LABEL; mkdir -p "$OUT"
BASE=$(terraform -chdir=terraform output -raw alb_url)
DB=$(terraform -chdir=terraform output -raw db_identifier)
aws rds describe-db-instances --db-instance-identifier "$DB" \
  --query 'DBInstances[0].[AvailabilityZone,SecondaryAvailabilityZone]' --output text | tee "$OUT/az-before.txt"

ROOT=$(pwd -W 2>/dev/null || pwd)
MSYS_NO_PATHCONV=1 docker run --rm -v "$ROOT:/w" -w /w grafana/k6:latest run -q \
  -e BASE="$BASE" -e RATE=10 -e DUR=${DUR:-5m} -e PATHS=register --out "csv=/w/$OUT/k6.csv" \
  --summary-export "/w/$OUT/summary.json" tests/steady.js > "$OUT/k6.log" 2>&1 &
K6=$!
sleep 45
T0=$(date +%s); echo "failover_at=$T0 ($(date '+%H:%M:%S'))" | tee "$OUT/meta.txt"
aws rds reboot-db-instance --db-instance-identifier "$DB" --force-failover --query 'DBInstance.DBInstanceStatus' --output text
wait $K6 || true
aws rds describe-db-instances --db-instance-identifier "$DB" \
  --query 'DBInstances[0].[AvailabilityZone,SecondaryAvailabilityZone]' --output text | tee "$OUT/az-after.txt"
aws rds describe-events --source-identifier "$DB" --source-type db-instance --duration 30 \
  --query 'Events[].[Date,Message]' --output text > "$OUT/rds-events.txt"
python -I scripts/error_window.py "$OUT/k6.csv" "$T0" | tee "$OUT/result.txt"
