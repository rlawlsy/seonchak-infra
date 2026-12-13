// 선착(Seonchak) — 학생회 행사 선착순 신청 API
// 의존성: pg(PostgreSQL), redis(ElastiCache). 설정은 모두 환경 변수로 받는다.
'use strict';
const http = require('http');
const os = require('os');
const crypto = require('crypto');
const { Pool } = require('pg');
const { createClient } = require('redis');

const PORT = Number(process.env.PORT || 8080);
const CACHE_ENABLED = process.env.CACHE_ENABLED !== 'false'; // 목록 캐시(전/후 비교용 스위치)
const REDIS_GATE = process.env.REDIS_GATE !== 'false';       // 좌석 선차감(전/후 비교용 스위치)
const CACHE_TTL_SEC = Number(process.env.CACHE_TTL_SEC || 2);
const ADMIN_TOKEN = process.env.ADMIN_TOKEN || '';
const INSTANCE = process.env.INSTANCE_ID || os.hostname();

const pool = new Pool({
  host: process.env.DB_HOST,
  port: Number(process.env.DB_PORT || 5432),
  user: process.env.DB_USER,
  password: process.env.DB_PASSWORD,
  database: process.env.DB_NAME || 'seonchak',
  ssl: process.env.DB_SSL === 'false' ? false : { rejectUnauthorized: false },
  max: Number(process.env.DB_POOL || 20),
  connectionTimeoutMillis: 3000,
  idleTimeoutMillis: 10000,
  statement_timeout: 5000,
});
pool.on('error', (e) => log('pg_pool_error', { msg: e.message }));

let redis = null;
let redisReady = false;
if (process.env.REDIS_URL) {
  redis = createClient({
    url: process.env.REDIS_URL,
    socket: { connectTimeout: 2000, reconnectStrategy: (n) => Math.min(n * 200, 2000) },
  });
  redis.on('ready', () => { redisReady = true; log('redis_ready'); });
  redis.on('end', () => { redisReady = false; });
  redis.on('error', (e) => { redisReady = false; log('redis_error', { msg: e.message }); });
  redis.connect().catch((e) => log('redis_connect_fail', { msg: e.message }));
}

const stats = { cacheHit: 0, cacheMiss: 0 };

function log(event, extra = {}) {
  process.stdout.write(JSON.stringify({ t: new Date().toISOString(), event, instance: INSTANCE, ...extra }) + '\n');
}

function send(res, code, body, headers = {}) {
  const isStr = typeof body === 'string';
  res.writeHead(code, {
    'content-type': isStr ? 'text/html; charset=utf-8' : 'application/json',
    'x-instance': INSTANCE,
    'cache-control': 'no-store',
    ...headers,
  });
  res.end(isStr ? body : JSON.stringify(body));
}

function readBody(req) {
  return new Promise((resolve, reject) => {
    let data = '';
    req.on('data', (c) => { data += c; if (data.length > 10_000) { reject(new Error('too_large')); req.destroy(); } });
    req.on('end', () => { try { resolve(data ? JSON.parse(data) : {}); } catch { reject(new Error('bad_json')); } });
  });
}

async function migrate() {
  const c = await pool.connect();
  try {
    await c.query('SELECT pg_advisory_lock(42)');
    await c.query(`CREATE TABLE IF NOT EXISTS events (
      id SERIAL PRIMARY KEY, title TEXT NOT NULL, capacity INT NOT NULL,
      remaining INT NOT NULL CHECK (remaining >= 0), opens_at TIMESTAMPTZ NOT NULL DEFAULT now())`);
    await c.query(`CREATE TABLE IF NOT EXISTS registrations (
      id BIGSERIAL PRIMARY KEY, event_id INT NOT NULL REFERENCES events(id),
      student_id TEXT NOT NULL, created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
      UNIQUE (event_id, student_id))`);
    const { rows } = await c.query('SELECT count(*)::int AS n FROM events');
    if (rows[0].n === 0) {
      await c.query(`INSERT INTO events (title, capacity, remaining) VALUES
        ('체육대회 풋살 리그', 300, 300), ('가을 축제 부스 운영', 120, 120),
        ('농촌봉사활동', 80, 80), ('졸업생 멘토링 데이', 500, 500)`);
    }
  } finally {
    await c.query('SELECT pg_advisory_unlock(42)').catch(() => {});
    c.release();
  }
}

async function listEvents() {
  if (CACHE_ENABLED && redisReady) {
    try {
      const hit = await redis.get('cache:events');
      if (hit) { stats.cacheHit++; return { events: JSON.parse(hit), cache: 'HIT' }; }
    } catch (e) { log('cache_get_fail', { msg: e.message }); }
  }
  stats.cacheMiss++;
  const { rows } = await pool.query('SELECT id, title, capacity, remaining FROM events ORDER BY id');
  if (CACHE_ENABLED && redisReady) {
    redis.set('cache:events', JSON.stringify(rows), { EX: CACHE_TTL_SEC }).catch(() => {});
  }
  return { events: rows, cache: 'MISS' };
}

// 좌석 선차감: Redis DECR로 매진을 DB 앞에서 걸러 낸다. 키가 없으면 DB 값으로 채운다.
async function gateTake(eventId) {
  const key = `seats:${eventId}`;
  if (!(await redis.exists(key))) {
    const { rows } = await pool.query('SELECT remaining FROM events WHERE id=$1', [eventId]);
    if (!rows.length) return 'NOT_FOUND';
    await redis.set(key, rows[0].remaining, { NX: true });
  }
  const left = await redis.decr(key);
  if (left < 0) { await redis.incr(key); return 'SOLD_OUT'; }
  return 'OK';
}

async function register(eventId, studentId) {
  let gated = false;
  if (REDIS_GATE && redisReady) {
    try {
      const g = await gateTake(eventId);
      if (g !== 'OK') return g;
      gated = true;
    } catch (e) { log('gate_fail', { msg: e.message }); }
  }
  const c = await pool.connect();
  try {
    await c.query('BEGIN');
    const up = await c.query(
      'UPDATE events SET remaining = remaining - 1 WHERE id=$1 AND remaining > 0 RETURNING remaining', [eventId]);
    if (!up.rowCount) { await c.query('ROLLBACK'); if (gated) await redis.incr(`seats:${eventId}`).catch(() => {}); return 'SOLD_OUT'; }
    await c.query('INSERT INTO registrations (event_id, student_id) VALUES ($1,$2)', [eventId, studentId]);
    await c.query('COMMIT');
    return 'OK';
  } catch (e) {
    await c.query('ROLLBACK').catch(() => {});
    if (gated) await redis.incr(`seats:${eventId}`).catch(() => {});
    if (e.code === '23505') return 'DUPLICATE';
    throw e;
  } finally { c.release(); }
}

function safeEqual(a, b) {
  const x = Buffer.from(String(a)); const y = Buffer.from(String(b));
  return x.length === y.length && crypto.timingSafeEqual(x, y);
}

async function adminReset(seats) {
  await pool.query('TRUNCATE registrations');
  await pool.query('UPDATE events SET remaining = $1, capacity = $1', [seats]);
  if (redis && redisReady) {
    const keys = await redis.keys('seats:*');
    if (keys.length) await redis.del(keys);
    await redis.del('cache:events');
  }
  stats.cacheHit = 0; stats.cacheMiss = 0;
}

const PAGE = `<!doctype html><html lang="ko"><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>선착 — 학생회 행사 신청</title>
<style>body{font-family:system-ui,sans-serif;max-width:640px;margin:2rem auto;padding:0 1rem}
li{margin:.6rem 0}button{margin-left:.5rem}</style>
<h1>선착</h1><p>학생회 행사 선착순 신청</p>
<label>학번 <input id="sid" value="20260001"></label><ul id="list"></ul><p id="msg"></p>
<script>
async function load(){const r=await fetch('/api/events');const j=await r.json();
document.getElementById('list').innerHTML=j.events.map(e=>'<li>'+e.title+' — 남은 자리 '+e.remaining+'/'+e.capacity+
'<button onclick="reg('+e.id+')">신청</button></li>').join('');}
async function reg(id){const r=await fetch('/api/events/'+id+'/register',{method:'POST',headers:{'content-type':'application/json'},
body:JSON.stringify({studentId:document.getElementById('sid').value})});const j=await r.json();
document.getElementById('msg').textContent=j.result||j.error;load();}
load();
</script></html>`;

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url, 'http://x');
  const started = Date.now();
  try {
    if (req.method === 'GET' && url.pathname === '/healthz') return send(res, 200, { ok: true, instance: INSTANCE });
    if (req.method === 'GET' && url.pathname === '/readyz') {
      await pool.query('SELECT 1');
      return send(res, 200, { db: 'ok', redis: redisReady ? 'ok' : 'down', instance: INSTANCE });
    }
    if (req.method === 'GET' && url.pathname === '/') return send(res, 200, PAGE);
    if (req.method === 'GET' && url.pathname === '/api/events') {
      const r = await listEvents();
      return send(res, 200, { events: r.events }, { 'x-cache': r.cache });
    }
    if (req.method === 'GET' && url.pathname === '/api/stats') {
      const total = stats.cacheHit + stats.cacheMiss;
      return send(res, 200, { ...stats, hitRatio: total ? +(stats.cacheHit / total).toFixed(4) : 0,
        cacheEnabled: CACHE_ENABLED, redisGate: REDIS_GATE, instance: INSTANCE });
    }
    const m = url.pathname.match(/^\/api\/events\/(\d+)\/register$/);
    if (req.method === 'POST' && m) {
      const body = await readBody(req);
      const sid = String(body.studentId || '');
      if (!/^\d{8}$/.test(sid)) return send(res, 400, { error: 'studentId는 숫자 8자리' });
      const result = await register(Number(m[1]), sid);
      const code = { OK: 201, SOLD_OUT: 409, DUPLICATE: 409, NOT_FOUND: 404 }[result];
      return send(res, code, { result });
    }
    if (req.method === 'POST' && url.pathname === '/admin/reset') {
      if (!ADMIN_TOKEN || !safeEqual(req.headers['x-admin-token'] || '', ADMIN_TOKEN)) return send(res, 401, { error: 'unauthorized' });
      const body = await readBody(req);
      await adminReset(Number(body.seats || 300));
      return send(res, 200, { reset: true });
    }
    return send(res, 404, { error: 'not_found' });
  } catch (e) {
    log('request_error', { path: url.pathname, msg: e.message });
    return send(res, 503, { error: 'unavailable' });
  } finally {
    if (Date.now() - started > 1000) log('slow_request', { path: url.pathname, ms: Date.now() - started });
  }
});
server.keepAliveTimeout = 65_000; // ALB idle timeout(60s)보다 길게
server.headersTimeout = 66_000;

async function start() {
  for (let i = 1; ; i++) {
    try { await migrate(); break; } catch (e) {
      log('migrate_retry', { attempt: i, msg: e.message });
      await new Promise((r) => setTimeout(r, 3000));
    }
  }
  server.listen(PORT, () => log('listening', { port: PORT, cache: CACHE_ENABLED, gate: REDIS_GATE }));
}

process.on('SIGTERM', () => { log('sigterm'); server.close(() => process.exit(0)); setTimeout(() => process.exit(0), 10_000); });
if (require.main === module) start();
module.exports = { server };
