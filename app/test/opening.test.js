// 오픈 시각 전에는 신청을 받지 않고, 열리는 순간부터 받는지 본다.
'use strict';
const { test, before, after } = require('node:test');
const assert = require('node:assert/strict');
const { setup, sid, sleep, tally } = require('./support/harness');

let env; const apps = {};
before(async () => {
  env = await setup(3);
  apps.gate = await env.startApp();
  apps.dbOnly = await env.startApp({ REDIS_GATE: 'false', CACHE_ENABLED: 'false' });
});
after(() => env.close());

for (const [name, key] of [['Redis 선차감', 'gate'], ['DB만', 'dbOnly']]) {
  test(`오픈 전에는 403 NOT_OPEN, 열리면 바로 신청된다 (${name})`, async () => {
    const opensAt = Date.now() + 1500;
    const ev = await env.createEvent(5, 1500);
    const early = await Promise.all(Array.from({ length: 20 }, (_, i) => apps[key].register(ev, sid(i))));
    assert.deepEqual(tally(early), { NOT_OPEN: 20 });
    assert.equal(early[0].status, 403);
    assert.deepEqual(await env.state(ev), { remaining: 5, taken: 0 });

    await sleep(opensAt - Date.now() + 200);
    const open = await Promise.all(Array.from({ length: 20 }, (_, i) => apps[key].register(ev, sid(i))));
    assert.deepEqual(tally(open), { OK: 5, SOLD_OUT: 15 });
  });
}

test('행사 목록에 오픈 시각이 들어 있다', async () => {
  const ev = await env.createEvent(5, 60_000);
  const { events } = await (await fetch(`${apps.dbOnly.base}/api/events`)).json();
  const opensAt = Date.parse(events.find((e) => e.id === ev).opensAt);
  assert.ok(Math.abs(opensAt - Date.now() - 60_000) < 5000);
});
