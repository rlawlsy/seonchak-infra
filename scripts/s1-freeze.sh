#!/usr/bin/env bash
# S1: 새벽에 앱 서버 1대가 멈춤(프로세스 정지, 응답 없음)을 재현하고 오류 구간을 잰다.
# 사용: scripts/s1-freeze.sh <라벨: before|after>
# 1) k6 고정 부하(초당 20건, 6분) 시작 → 2) 60초 뒤 인스턴스 1대의 node 프로세스를 SIGSTOP
# 3) k6 종료 후 CSV로 오류 구간 계산. 멈춘 인스턴스는 ELB 헬스 체크로 빠지고 ASG가 교체한다.
set -euo pipefail
cd "$(dirname "$0")/.."
LABEL=${1:-run}
OUT=tmp/s1-$LABEL; mkdir -p "$OUT"
BASE=$(terraform -chdir=terraform output -raw alb_url)
ASG=$(terraform -chdir=terraform output -raw asg_name)
TG=$(terraform -chdir=terraform output -raw target_group_arn)
VICTIM=$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG" \
  --query 'AutoScalingGroups[0].Instances[?LifecycleState==`InService`].InstanceId | [0]' --output text)
echo "victim=$VICTIM" | tee "$OUT/meta.txt"

ROOT=$(pwd -W 2>/dev/null || pwd)
MSYS_NO_PATHCONV=1 docker run --rm -v "$ROOT:/w" -w /w grafana/k6:latest run -q \
  -e BASE="$BASE" -e RATE=20 -e DUR=${DUR:-6m} --out "csv=/w/$OUT/k6.csv" \
  --summary-export "/w/$OUT/summary.json" tests/steady.js > "$OUT/k6.log" 2>&1 &
K6=$!
sleep 60
T0=$(date +%s); echo "freeze_at=$T0 ($(date '+%H:%M:%S'))" | tee -a "$OUT/meta.txt"
scripts/ssm.sh "$VICTIM" 'pkill -STOP -f "node /opt/seonchak/server.js"; echo frozen' | tee -a "$OUT/meta.txt"

# 타깃 상태와 ASG 활동을 10초마다 기록
( for _ in $(seq 1 36); do
    echo "$(date +%s) $(date '+%H:%M:%S') $(aws elbv2 describe-target-health --target-group-arn "$TG" \
      --query 'TargetHealthDescriptions[].[Target.Id,TargetHealth.State]' --output text | tr '\t\n' ': ')"
    sleep 10
  done ) > "$OUT/targets.log" &
wait $K6 || true
wait || true
aws autoscaling describe-scaling-activities --auto-scaling-group-name "$ASG" --max-items 4 \
  --query 'Activities[].[StartTime,EndTime,Description]' --output text > "$OUT/asg-activities.txt"
python -I scripts/error_window.py "$OUT/k6.csv" "$T0" | tee "$OUT/result.txt"
