// 신청 오픈 순간 부하: 목록 조회 80%, 신청 20%. 도착률을 단계별로 올려 피크 RPS와 p95를 본다.
// 실행: k6 run -e BASE=http://<alb> -e PEAK=300 tests/rush.js
import http from 'k6/http';
import { check } from 'k6';

const BASE = __ENV.BASE;
const PEAK = Number(__ENV.PEAK || 300);
const STAGE = __ENV.STAGE || '1m';

http.setResponseCallback(http.expectedStatuses(200, 201, 409));

export const options = {
  discardResponseBodies: true,
  scenarios: {
    rush: {
      executor: 'ramping-arrival-rate',
      startRate: Math.round(PEAK / 4),
      timeUnit: '1s',
      preAllocatedVUs: 200,
      maxVUs: 1500,
      stages: [
        { target: Math.round(PEAK / 2), duration: STAGE },
        { target: PEAK, duration: STAGE },
        { target: PEAK, duration: STAGE },
      ],
    },
  },
  thresholds: {
    http_req_failed: ['rate<0.01'],
    'http_req_duration{kind:list}': ['p(95)<300'],
    'http_req_duration{kind:register}': ['p(95)<500'],
  },
  summaryTrendStats: ['avg', 'med', 'p(90)', 'p(95)', 'p(99)', 'max'],
};

export default function () {
  if (Math.random() < 0.8) {
    const r = http.get(`${BASE}/api/events`, { tags: { kind: 'list' } });
    check(r, { 'list 200': (x) => x.status === 200 });
  } else {
    const sid = String(20000000 + Math.floor(Math.random() * 9999999));
    const ev = 1 + Math.floor(Math.random() * 4);
    const r = http.post(`${BASE}/api/events/${ev}/register`, JSON.stringify({ studentId: sid }),
      { headers: { 'content-type': 'application/json' }, tags: { kind: 'register' } });
    check(r, { 'register 201/409': (x) => x.status === 201 || x.status === 409 });
  }
}
