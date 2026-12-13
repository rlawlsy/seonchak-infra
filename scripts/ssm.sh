#!/usr/bin/env bash
# SSM으로 인스턴스에서 명령을 실행하고 출력을 받는다(SSH 없음).
# 사용: scripts/ssm.sh <instance-id> '<명령>'
set -euo pipefail
IID=$1; CMD=$2
PARAMS=$(python -I -c 'import json,sys; print(json.dumps({"commands":[sys.argv[1]]}))' "$CMD")
CID=$(aws ssm send-command --instance-ids "$IID" --document-name AWS-RunShellScript \
  --parameters "$PARAMS" --query Command.CommandId --output text)
for _ in $(seq 1 60); do
  ST=$(aws ssm get-command-invocation --command-id "$CID" --instance-id "$IID" --query Status --output text 2>/dev/null || echo Pending)
  case "$ST" in Success|Failed|TimedOut|Cancelled) break;; esac
  sleep 1
done
aws ssm get-command-invocation --command-id "$CID" --instance-id "$IID" --query '[Status,StandardOutputContent,StandardErrorContent]' --output text
