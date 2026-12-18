// 테스트 도구: 진짜 PostgreSQL·Redis에 붙은 앱을 별도 프로세스로 띄우고 HTTP로만 시험한다.
// 테스트 파일마다 DB와 Redis 번호를 따로 쓰므로 파일끼리 동시에 돌아도 섞이지 않는다.
'use strict';
const net = require('net');
const path = require('path');
const { spawn } = require('child_process');
const { Pool } = require('pg');
const { createClient } = require('redis');

const PG = {
  host: process.env.TEST_DB_HOST || '127.0.0.1',
  port: Number(process.env.TEST_DB_PORT || 15432),
  user: process.env.TEST_DB_USER || 'postgres',
  password: process.env.TEST_DB_PASSWORD || 'test',
};
const REDIS = {
  host: process.env.TEST_REDIS_HOST || '127.0.0.1',
  port: Number(process.env.TEST_REDIS_PORT || 16379),
};
const SERVER = process.env.TEST_SERVER_JS || path.join(__dirname, '..', '..', 'server.js');

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// 앱과 DB(또는 Redis) 사이에 두는 중계기. cut()으로 장애를, restore()로 복구를 흉내 낸다.
async function startProxy(target) {
  let down = false;
  const socks = new Set();
  const srv = net.createServer((a) => {
    if (down) return a.destroy();
    const b = net.connect(target.port, target.host);
    for (const s of [a, b]) {
      socks.add(s);
      s.on('error', () => {});
      s.on('close', () => { socks.delete(s); a.destroy(); b.destroy(); });
    }
    a.pipe(b).pipe(a);
  });
  await new Promise((r) => srv.listen(0, '127.0.0.1', r));
  return {
    port: srv.address().port,
    cut() { down = true; for (const s of socks) s.destroy(); },
    restore() { down = false; },
    close() { for (const s of socks) s.destroy(); srv.close(); },
  };
}

async function freePort() {
  const s = net.createServer();
  await new Promise((r) => s.listen(0, '127.0.0.1', r));
  const { port } = s.address();
  await new Promise((r) => s.close(r));
  return port;
}

// 테스트 파일 하나가 쓰는 환경. fileNo는 파일마다 다른 번호를 준다.
async function setup(fileNo) {
  const redisDb = fileNo + Number(process.env.TEST_SLOT || 0); // 두 벌을 동시에 돌릴 때 번호를 민다
  const dbName = `seonchak_test_${redisDb}`;
  const admin = new Pool({ ...PG, database: 'postgres', max: 1 });
  await admin.query(`DROP DATABASE IF EXISTS ${dbName} WITH (FORCE)`);
  await admin.query(`CREATE DATABASE ${dbName}`);
  const db = new Pool({ ...PG, database: dbName, max: 2 });
  db.on('error', () => {});
  const redis = createClient({ url: `redis://${REDIS.host}:${REDIS.port}/${redisDb}` });
  redis.on('error', () => {});
  await redis.connect();
  await redis.flushDb();

  const dbProxy = await startProxy(PG);
  const redisProxy = await startProxy(REDIS);
  const children = [];

  async function startApp(env = {}) {
    const port = await freePort();
    const child = spawn(process.execPath, [SERVER], {
      env: {
        ...process.env, PORT: String(port), INSTANCE_ID: `app-${children.length + 1}`,
        DB_HOST: '127.0.0.1', DB_PORT: String(dbProxy.port), DB_USER: PG.user, DB_PASSWORD: PG.password,
        DB_NAME: dbName, DB_SSL: 'false', REDIS_URL: `redis://127.0.0.1:${redisProxy.port}/${redisDb}`,
        // 정확성을 보는 테스트라, 시험 PC의 DB가 잠깐 느려도 연결 대기에서 끊기지 않게 한다.
        // 앱 6개가 동시에 뜨므로 DB 최대 연결 수(기본 100)를 넘지 않게 앱마다 8개만 연다.
        ADMIN_TOKEN: 'test-token', DB_CONNECT_TIMEOUT_MS: '15000', DB_POOL: '8', ...env,
      },
      stdio: ['ignore', process.env.TEST_APP_LOG ? 'inherit' : 'ignore', 'inherit'],
    });
    children.push(child);
    const base = `http://127.0.0.1:${port}`;
    const ready = async () => {
      try {
        const r = await fetch(`${base}/readyz`);
        const body = await r.json();
        return r.status === 200 && (env.REDIS_URL === '' || body.redis === 'ok');
      } catch { return false; }
    };
    await until(ready, 15_000, '앱이 뜨지 않음');
    return { base, ready, register: (eventId, studentId) => register(base, eventId, studentId) };
  }

  // 행사를 하나 만든다. opensInMs가 양수면 그만큼 뒤에 열린다.
  async function createEvent(capacity, opensInMs = -1000) {
    const { rows } = await db.query(
      `INSERT INTO events (title, capacity, remaining, opens_at)
       VALUES ('시험 행사', $1, $1, now() + $2 * interval '1 millisecond') RETURNING id`, [capacity, opensInMs]);
    return rows[0].id;
  }

  // DB에 실제로 남은 상태
  async function state(eventId) {
    const { rows } = await db.query(
      `SELECT remaining, (SELECT count(*)::int FROM registrations WHERE event_id = e.id) AS taken
       FROM events e WHERE id = $1`, [eventId]);
    return rows[0];
  }

  async function close() {
    await Promise.all(children.map((c) => new Promise((r) => {
      if (c.exitCode !== null) return r();
      c.once('exit', r);
      c.kill('SIGKILL');
    })));
    dbProxy.close();
    redisProxy.close();
    await db.end();
    await redis.flushDb();
    await redis.quit();
    await admin.query(`DROP DATABASE IF EXISTS ${dbName} WITH (FORCE)`);
    await admin.end();
  }

  return { startApp, createEvent, state, close, db, redis, dbProxy, redisProxy };
}

async function register(base, eventId, studentId) {
  const r = await fetch(`${base}/api/events/${eventId}/register`, {
    method: 'POST', headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ studentId }), signal: AbortSignal.timeout(20_000),
  });
  return { status: r.status, body: await r.json() };
}

async function until(fn, ms, msg) {
  const end = Date.now() + ms;
  while (Date.now() < end) { if (await fn()) return; await sleep(50); }
  throw new Error(msg);
}

const sid = (n) => String(20_000_000 + n);

// 결과별 개수: { OK: 50, SOLD_OUT: 250 }
function tally(results) {
  const t = {};
  for (const r of results) { const k = r.body.result || `HTTP ${r.status}`; t[k] = (t[k] || 0) + 1; }
  return t;
}

module.exports = { setup, sleep, until, sid, tally };
