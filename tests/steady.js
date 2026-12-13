// 장애 주입 중 고정 부하: 초당 RATE건 목록 조회. 요청별 결과를 CSV로 남겨 오류 구간(초)을 계산한다.
// 실행: k6 run -e BASE=... -e RATE=20 -e DUR=6m --out csv=out.csv tests/steady.js
import http from 'k6/http';

const BASE = __ENV.BASE;
http.setResponseCallback(http.expectedStatuses(200, 201, 409));

export const options = {
  discardResponseBodies: true,
  scenarios: {
    steady: {
      executor: 'constant-arrival-rate',
      rate: Number(__ENV.RATE || 20),
      timeUnit: '1s',
      duration: __ENV.DUR || '6m',
      preAllocatedVUs: 100,
      maxVUs: 400,
    },
  },
};

export default function () {
  const path = __ENV.PATHS === 'register' ? null : '/api/events';
  if (path) {
    http.get(`${BASE}${path}`, { timeout: '5s' });
  } else {
    const sid = String(20000000 + Math.floor(Math.random() * 9999999));
    http.post(`${BASE}/api/events/1/register`, JSON.stringify({ studentId: sid }),
      { headers: { 'content-type': 'application/json' }, timeout: '5s' });
  }
}
