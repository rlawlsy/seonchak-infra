// DB·Redis 장애와 서버 중단 뒤에도 남은 자리가 사라지지 않는지 본다.
'use strict';
const { test, before, after } = require('node:test');
const assert = require('node:assert/strict');
const { setup, sid, sleep, tally, until } = require('./support/harness');

const SEAT_TTL_SEC = 2;
let env; let app;
before(async () => { env = await setup(2); app = await env.startApp({ SEAT_TTL_SEC: String(SEAT_TTL_SEC) }); });
after(() => env.close());

const many = (ev, from, n) => Promise.all(Array.from({ length: n }, (_, i) => app.register(ev, sid(from + i))));

test('DB가 끊긴 동안 실패한 신청은 자리를 없애지 않는다', async () => {
  const ev = await env.createEvent(10);
  assert.deepEqual(tally(await many(ev, 0, 2)), { OK: 2 });

  env.dbProxy.cut();
  const during = await many(ev, 100, 5);
  env.dbProxy.restore();
  assert.deepEqual(during.map((r) => r.status), [503, 503, 503, 503, 503]);
  await until(app.ready, 10_000, 'DB 복구 뒤 앱이 돌아오지 않음');

  assert.deepEqual(tally(await many(ev, 200, 20)), { OK: 8, SOLD_OUT: 12 });
  assert.deepEqual(await env.state(ev), { remaining: 0, taken: 10 });
});

test('서버가 자리를 잡아 둔 채 죽어도 잠시 뒤 DB 기준으로 되돌아온다', async () => {
  const ev = await env.createEvent(10);
  assert.deepEqual(tally(await many(ev, 0, 1)), { OK: 1 });
  // 자리 9개를 잡은 서버가 DB에 쓰기 전에 죽은 상태: Redis만 0이고 DB에는 9자리가 남아 있다.
  for (let i = 0; i < 9; i++) await env.redis.decr(`seats:${ev}`);
  assert.equal(await env.redis.get(`seats:${ev}`), '0');

  await sleep(SEAT_TTL_SEC * 1000 + 300);
  assert.deepEqual(tally(await many(ev, 100, 12)), { OK: 9, SOLD_OUT: 3 });
  assert.deepEqual(await env.state(ev), { remaining: 0, taken: 10 });
});

test('Redis가 끊겨도 DB만으로 신청을 받고 정원을 지킨다', async () => {
  const ev = await env.createEvent(10);
  assert.deepEqual(tally(await many(ev, 0, 1)), { OK: 1 });
  env.redisProxy.cut();
  try {
    assert.deepEqual(tally(await many(ev, 100, 20)), { OK: 9, SOLD_OUT: 11 });
  } finally { env.redisProxy.restore(); }
  assert.deepEqual(await env.state(ev), { remaining: 0, taken: 10 });
});
