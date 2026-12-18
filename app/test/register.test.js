// 신청의 기본 규칙과, 서버 두 대에 한꺼번에 몰릴 때 정원이 정확한지 본다.
'use strict';
const { test, before, after } = require('node:test');
const assert = require('node:assert/strict');
const { setup, sid, tally } = require('./support/harness');

let env; let a; let b; let dbOnly;
before(async () => {
  env = await setup(1);
  a = await env.startApp();
  [b, dbOnly] = await Promise.all([env.startApp(), env.startApp({ REDIS_GATE: 'false', CACHE_ENABLED: 'false' })]);
});
after(() => env.close());

test('신청하면 201, 같은 학번으로 또 신청하면 DUPLICATE이고 자리는 한 번만 준다', async () => {
  const ev = await env.createEvent(10);
  assert.equal((await a.register(ev, sid(1))).status, 201);
  const again = await b.register(ev, sid(1));
  assert.deepEqual([again.status, again.body.result], [409, 'DUPLICATE']);
  assert.deepEqual(await env.state(ev), { remaining: 9, taken: 1 });
});

test('학번이 숫자 8자리가 아니면 400', async () => {
  const ev = await env.createEvent(10);
  for (const bad of ['', '1234567', '123456789', 'abcdefgh']) assert.equal((await a.register(ev, bad)).status, 400);
  assert.deepEqual(await env.state(ev), { remaining: 10, taken: 0 });
});

for (const [name, app] of [['Redis 선차감', () => a], ['DB만', () => dbOnly]]) {
  test(`없는 행사는 404 (${name})`, async () => {
    const r = await app().register(999_999, sid(1));
    assert.deepEqual([r.status, r.body.result], [404, 'NOT_FOUND']);
  });
}

for (const [name, apps] of [['Redis 선차감, 서버 2대', () => [a, b]], ['DB만', () => [dbOnly]]]) {
  test(`정원 50에 300명이 동시에 신청하면 정확히 50명만 성공 (${name})`, async () => {
    const ev = await env.createEvent(50);
    const list = apps();
    const results = await Promise.all(Array.from({ length: 300 }, (_, i) => list[i % list.length].register(ev, sid(i))));
    assert.deepEqual(tally(results), { OK: 50, SOLD_OUT: 250 });
    assert.deepEqual(await env.state(ev), { remaining: 0, taken: 50 });
  });
}

test('같은 학번이 동시에 20번 신청해도 한 번만 성공하고 자리는 하나만 준다', async () => {
  const ev = await env.createEvent(30);
  const results = await Promise.all(Array.from({ length: 20 }, (_, i) => [a, b][i % 2].register(ev, sid(7))));
  assert.deepEqual(tally(results), { OK: 1, DUPLICATE: 19 });
  assert.deepEqual(await env.state(ev), { remaining: 29, taken: 1 });
  // 중복으로 돌려놓은 자리가 실제로 다시 팔리는지 확인한다.
  const rest = await Promise.all(Array.from({ length: 40 }, (_, i) => a.register(ev, sid(100 + i))));
  assert.deepEqual(tally(rest), { OK: 29, SOLD_OUT: 11 });
});
