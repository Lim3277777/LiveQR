import test from 'node:test';
import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import worker from '../Resources/Web/index.js';

function service(oldSchema = false) {
  const sqlite = new DatabaseSync(':memory:');
  if (oldSchema) {
    sqlite.exec(`CREATE TABLE mappings(path TEXT PRIMARY KEY, name TEXT, target TEXT, expiry TEXT,
      enabled INTEGER DEFAULT 1, created_at TEXT DEFAULT CURRENT_TIMESTAMP);
      INSERT INTO mappings(path, target) VALUES ('old', 'https://example.org/original')`);
  }
  const statements = [];
  function prepare(sql, values = []) {
    const q = sqlite.prepare(sql);
    function execute(method) {
      statements.push(sql.trim());
      return q[method](...values);
    }
    return {
      bind: (...values) => prepare(sql, values),
      run: async () => ({meta:execute('run')}),
      first: async () => execute('get') ?? null,
      all: async () => ({results:execute('all')}),
    };
  }
  const env = {DB:{prepare}, PASSWORD:'fixture-password', ASSETS:{fetch:async () => new Response('', {status:404})}};
  let cookie;
  async function request(path, method = 'GET', body) {
    const pending = [];
    const headers = cookie && path.startsWith('/api/') ? {cookie} : {};
    const res = await worker.fetch(new Request(new URL(path, 'https://example.org'), {
      method, headers, body:JSON.stringify(body),
    }), env, {waitUntil:p => pending.push(p)});
    await Promise.all(pending);
    if (path === '/api/login') cookie = res.headers.get('set-cookie').split(';')[0];
    return res;
  }
  return {request, statements, sqlite, login:() => request('/api/login', 'POST', {password:env.PASSWORD})};
}

test('migration preserves an existing link and a normal visit runs only two statements', async () => {
  const site = service(true);
  try {
    assert.equal((await site.request('/old')).headers.get('location'), 'https://example.org/original');
    site.statements.length = 0;
    assert.equal((await site.request('/old')).status, 302);
    assert.deepEqual(site.statements.map(s=>s.split(/\s/)[0]), ['SELECT','UPDATE']);
    site.statements.length = 0;
    await site.request('/login');
    assert.equal(site.statements.length, 0);
  } finally { site.sqlite.close(); }
});

test('dates, rename, image replacement, and the original printed URL', async () => {
  const site = service();
  try {
    assert.equal((await (await site.login()).json()).supportsRename, true);
    const group = {path:'poster', name:'Test', target:'https://example.org/a', isWechat:true, qrCodeData:'image-A'};
    const create = changes => site.request('/api/mapping','POST',{...group,...changes});
    const change = fields => site.request('/api/mapping','PUT',{originalPath:group.path,...fields});
    for (const expiry of ['2025-02-29','2025-02-30','2028-04-31']) assert.equal((await create({expiry})).status,400);
    assert.equal((await create({expiry:'2096-02-29'})).status,201);
    const renamed = await (await change({name:'New name'})).json();
    assert.deepEqual([renamed.name,renamed.target,renamed.qrCodeData,renamed.expiry],['New name',group.target,'image-A','2096-02-29']);
    const {qrCodeData, ...fields} = group;
    assert.equal((await change({...fields,name:'Metadata'})).status,200);
    assert.equal((await change({...fields,target:'https://example.org/b'})).status,400);
    assert.match(await (await site.request('/poster')).text(), /src="image-A"/);
    assert.equal((await change({...group,target:'https://example.org/b',qrCodeData:'image-B'})).status,200);
    const page = await site.request('/poster');
    assert.equal(page.status,200);
    assert.match(await page.text(), /src="image-B"/);
  } finally { site.sqlite.close(); }
});

test('admin sessions require configuration and expire on the server', async t => {
  const env = { PASSWORD: 'test-only-password' };
  function request(path, method, settings, body, cookie) {
    const req = new Request('https://example.org/api/' + path,
      { method, headers:cookie ? {cookie} : {}, body:body && JSON.stringify(body) });
    return worker.fetch(req, settings, {});
  }
  const login = (settings, password) => request('login','POST',settings,{password});
  const session = (settings, cookie) => request('session','GET',settings,null,cookie);
  const unconfigured = await login({}, '');
  assert.equal(unconfigured.status, 503);
  assert.equal(unconfigured.headers.get('set-cookie'), null);
  assert.equal((await login(env, 'incorrect')).status, 401);
  const first = await login(env, env.PASSWORD);
  const header = first.headers.get('set-cookie');
  assert.match(header, /; Secure/);
  assert.match(header, /; HttpOnly/);
  assert.match(header, /SameSite=Strict/);
  const cookie = header.split(';')[0];
  assert.notEqual((await login(env, env.PASSWORD)).headers.get('set-cookie'), header);
  assert.equal((await session(env,cookie)).status, 200);
  assert.equal((await session({},cookie)).status, 401);
  const now = Date.now();
  t.mock.method(Date, 'now', () => now + 24*60*60*1000);
  assert.equal((await session(env,cookie)).status, 401);
});
