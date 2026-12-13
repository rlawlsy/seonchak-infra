#!/usr/bin/env bash
# Docker로 k6 실행. 사용: scripts/k6.sh <스크립트> <출력이름> [k6 추가 인자...]
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd -W 2>/dev/null || pwd)
S=$1; OUT=$2; shift 2
mkdir -p "$(dirname "$0")/../tmp/k6"
MSYS_NO_PATHCONV=1 docker run --rm -v "$ROOT:/w" -w /w grafana/k6:latest run \
  --summary-export "/w/tmp/k6/$OUT-summary.json" "$@" "$S"
