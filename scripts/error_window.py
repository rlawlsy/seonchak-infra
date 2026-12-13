"""k6 CSV에서 초 단위 실패(HTTP 실패 + 타임아웃)와 오류 구간을 계산한다.
k6 2.x는 요청 타임아웃을 http_req_failed에 세지 않는 경우가 있어, 응답 시간이 TIMEOUT_MS 이상인 요청도 실패로 센다.
사용: python -I scripts/error_window.py out.csv [장애주입 epoch초] [타임아웃ms=4900]"""
import collections
import csv
import sys

path = sys.argv[1]
marker = int(sys.argv[2]) if len(sys.argv) > 2 else None
timeout_ms = float(sys.argv[3]) if len(sys.argv) > 3 else 4900.0

tot = collections.Counter()
bad = collections.Counter()
with open(path, newline='') as f:
    for row in csv.DictReader(f):
        t = int(row['timestamp'])
        if row['metric_name'] == 'http_req_duration':
            tot[t] += 1
            if float(row['metric_value']) >= timeout_ms:
                bad[t] += 1
        elif row['metric_name'] == 'http_req_failed' and row['metric_value'] == '1':
            # 타임아웃이 아닌 HTTP 실패(5xx 등)
            bad[t] += 1
n, e = sum(tot.values()), sum(min(bad[t], tot[t]) for t in tot)
print(f"requests={n} failed_or_timeout={e} success_rate={100 * (n - e) / n:.3f}%")
errs = sorted(t for t in tot if bad[t])
if errs:
    print(f"first_fail={errs[0]} last_fail={errs[-1]} seconds_with_fail={len(errs)} window={errs[-1] - errs[0] + 1}s")
    if marker:
        print(f"from_injection: first_fail=+{errs[0] - marker}s last_fail=+{errs[-1] - marker}s")
else:
    print("no failures")
