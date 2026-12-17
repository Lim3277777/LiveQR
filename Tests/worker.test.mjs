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
  async function request(path, method = 'GET', body, language) {
    const pending = [];
    const headers = cookie && path.startsWith('/api/') ? {cookie} : {};
    if (language) headers['Accept-Language'] = language;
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
    const redirect = await site.request('/old');
    assert.equal(redirect.headers.get('location'), 'https://example.org/original');
    assert.equal(redirect.headers.get('cache-control'), 'no-store');
    assert.equal(redirect.headers.get('referrer-policy'), 'no-referrer');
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
    assert.equal(page.headers.get('referrer-policy'), 'no-referrer');
    assert.match(page.headers.get('content-security-policy'), /img-src 'self' data:/);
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

test('a stale editor cannot overwrite or delete a newer QR image, even in one millisecond', async t => {
  const site = service();
  try {
    assert.equal((await (await site.login()).json()).supportsConditionalWrites, true);
    const create = {path:'fixed', name:'First', isWechat:true, target:'https://example.org/a', qrCodeData:'fixture-a'};
    const original = await (await site.request('/api/mapping','POST',create)).json();
    t.mock.method(Date, 'now', () => Date.parse(original.updatedAt));
    const change = fields => site.request('/api/mapping','PUT',{originalPath:create.path, expectedUpdatedAt:original.updatedAt, ...fields});
    const renamed = await (await change({name:'Second'})).json();
    assert.notEqual(renamed.updatedAt, original.updatedAt);
    assert.equal((await change({name:'Stale'})).status,409);
    const replacement = {...create,target:'https://example.org/b',qrCodeData:'fixture-b'};
    assert.equal((await change(replacement)).status,409);
    const updated = await (await change({...replacement,expectedUpdatedAt:renamed.updatedAt})).json();
    assert.notEqual(updated.updatedAt,renamed.updatedAt);
    const remove = expectedUpdatedAt => site.request('/api/mapping','DELETE',{path:create.path,expectedUpdatedAt});
    assert.equal((await remove(renamed.updatedAt)).status,409);
    assert.match(await (await site.request('/fixed')).text(), /src="fixture-b"/);
    assert.equal((await remove(updated.updatedAt)).status,200);
    assert.equal((await remove(updated.updatedAt)).status,409);
    assert.equal((await site.request('/fixed')).status,404);
  } finally { site.sqlite.close(); }
});

test('batch deletion counts only matching records and preserves newer data', async () => {
  const site = service();
  try {
    await site.login();
    const create = async path => (await site.request('/api/mapping','POST',{path,target:'https://example.org/'})).json();
    const [a,b] = await Promise.all([create('one'), create('two')]);
    await site.request('/api/mapping','PUT',{originalPath:b.path,name:'Edited'});
    const remove = body => site.request('/api/mappings/bulk-delete','POST',body);
    const paths = [a.path,b.path,'missing',a.path];
    const expectedVersions = { one:a.updatedAt, two:b.updatedAt };
    assert.equal((await remove({paths,expectedVersions})).status,400);
    assert.equal((await site.request('/one')).status,302);
    const result = await (await remove({paths,expectedVersions:{...expectedVersions,missing:a.updatedAt}})).json();
    assert.equal(result.deletedCount,1);
    assert.deepEqual(result.deletedPaths, ['one']);
    assert.deepEqual(result.failures.map(item => item.path), ['two','missing']);
    assert.equal((await site.request('/two')).status,302);
    assert.equal((await site.request('/one')).status,404);
    const legacy = await (await remove({paths})).json();
    assert.deepEqual(legacy.deletedPaths,['two']);
    assert.equal(legacy.deletedCount,1);
  } finally { site.sqlite.close(); }
});

test('public pages localize default text and preserve the QR image and author text', async () => {
  const site = service();
  try {
    await site.login();
    const item = {path:'scan', target:'https://example.org/qr', isWechat:true, qrCodeData:'test-image'};
    assert.equal((await site.request('/api/mapping','POST',item)).status, 201);
    for (const lang of ['zh','en','ja','ko','fr','es','de']) {
      const res = await site.request('/scan', 'GET', undefined, 'xx, ' + lang + '-XX;q=0.9, en;q=0.5');
      assert.equal(res.headers.get('vary'), 'Accept-Language');
      const html = await res.text();
      assert.ok(html.includes('<html lang="' + lang + '">'));
      assert.match(html, /class="qr" src="test-image"/);
      assert.doesNotMatch(html, /wechat|微信群/i);
    }
    const update = fields => site.request('/api/mapping', 'PUT', {...item, originalPath:item.path, ...fields});
    assert.equal((await update({announcementHtml:'<p>Custom note</p>'})).status, 200);
    assert.match(await (await site.request('/scan', 'GET', undefined, 'fr')).text(), /Custom note/);
    assert.equal((await update({expiry:'2020-01-01'})).status, 200);
    const expired = await site.request('/scan','GET',undefined,'ja;q=0, de-DE');
    assert.equal(expired.status, 404);
    assert.match(await expired.text(), /Link abgelaufen/);
  } finally { site.sqlite.close(); }
});

test('fixed paths survive a rejected edit, a replacement, then a verified deletion', async () => {
  const site = service();
  try {
    await site.login();
    const item = {path:'example',target:'https://example.org/first',isWechat:true,qrCodeData:'image-a'};
    for (const target of ['https://example.org/a b','https://user:pass@example.org/','https://example.org:99999','file:///a','plain text']) {
      assert.equal((await site.request('/api/mapping','POST',{...item,target})).status,400);
    }
    const created = await (await site.request('/api/mapping','POST',item)).json();
    const update = changes => site.request('/api/mapping','PUT',{
      ...item,originalPath:item.path,expectedUpdatedAt:created.updatedAt,...changes
    });
    assert.equal((await update({path:'renamed'})).status,400);
    const saved = await (await update({target:'https://example.org/second',qrCodeData:'image-b'})).json();
    const html = await (await site.request('/example')).text();
    assert.match(html,/src="image-b"/);
    assert.doesNotMatch(html,/image-a/);
    const remove = await site.request('/api/mapping','DELETE',{path:item.path,expectedUpdatedAt:saved.updatedAt});
    assert.equal(remove.status,200);
    assert.equal((await site.request('/example')).status,404);
  } finally { site.sqlite.close(); }
});
