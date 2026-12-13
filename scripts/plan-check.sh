#!/usr/bin/env bash
# 사람이 plan을 확인하기 전 자동 검사: plan → JSON → Conftest 정책.
# 사용: scripts/plan-check.sh [-var ...]
set -euo pipefail
cd "$(dirname "$0")/../terraform"
terraform plan -input=false -out=tfplan "$@"
terraform show -json tfplan > plan.json
MSYS_NO_PATHCONV=1 docker run --rm -v "$(pwd -W 2>/dev/null || pwd):/w" -w /w openpolicyagent/conftest:latest test plan.json -p policy --all-namespaces
echo "정책 통과. 사람이 plan을 확인한 뒤: terraform apply tfplan"
