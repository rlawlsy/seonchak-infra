"""k6 CSV에서 초 단위 오류율과 오류 구간(첫 오류~마지막 오류, 연속 오류 초)을 계산한다.
사용: python -I scripts/error_window.py out.csv [마커 epoch초]"""
import csv, sys, collections

path = sys.argv[1]
marker = int(sys.argv[2]) if len(sys.argv) > 2 else None
tot = collections.Counter(); bad = collections.Counter()
with open(path, newline='') as f:
    for row in csv.DictReader(f):
        if row['metric_name'] != 'http_req_failed':
            continue
        t = int(row['timestamp']); tot[t] += 1
        if row['metric_value'] == '1':
            bad[t] += 1
secs = sorted(tot)
errs = [t for t in secs if bad[t]]
n, e = sum(tot.values()), sum(bad.values())
print(f"요청 {n}건, 실패 {e}건, 성공률 {100*(n-e)/n:.3f}%")
if errs:
    print(f"첫 실패 {errs[0]}  마지막 실패 {errs[-1]}  실패가 있던 초: {len(errs)}초  구간 길이 {errs[-1]-errs[0]+1}초")
    if marker:
        print(f"장애 주입 후 첫 실패까지 {errs[0]-marker}초, 마지막 실패까지 {errs[-1]-marker}초")
for t in secs:
    if bad[t] or (marker and abs(t - marker) <= 2):
        print(t, f"{bad[t]}/{tot[t]}")
