// LiveQR changes: request-scoped database access, lazy migrations and in-place renaming.
const initializedDatabases = new WeakSet();

const RESERVED_PATHS = new Set([
  'login',
  'admin',
  '__total_count',
  'admin.html',
  'login.html',
  'daisyui@5.css',
  'tailwindcss@4.js',
  'qr-code-styling.js',
  'zxing.js',
  'robots.txt',
  'wechat.svg',
  'favicon.svg',
]);

const SESSION_COOKIE = 'token';
const SESSION_MAX_AGE = 60 * 60 * 24;
const EXPIRING_DAYS = 3;
const EXPIRED_RETENTION_DAYS = 30;
const DEFAULT_PAGE_SIZE = 10;
const MAX_PAGE_SIZE = 100;
// Default text follows the scanning device. Authored announcements remain unchanged.
const scanText = {
  zh: ['二维码', '长按或扫描下方二维码', '二维码失效请联系发布者更新', '链接已过期', '请联系发布者更新链接。'],
  en: ['QR Code', 'Scan or press and hold the QR code.', 'If the code expires, contact the publisher.', 'Link expired', 'Ask the publisher for an updated link.'],
  ja: ['QRコード', 'QRコードを読み取るか、長押ししてください。', '期限切れの場合は発行者にご連絡ください。', 'リンクの有効期限が切れました', '発行者に新しいリンクを依頼してください。'],
  ko: ['QR 코드', 'QR 코드를 스캔하거나 길게 누르세요.', '코드가 만료된 경우 게시자에게 문의하세요.', '링크가 만료되었습니다', '게시자에게 새 링크를 요청하세요.'],
  es: ['Código QR', 'Escanea o mantén pulsado el código QR.', 'Si el código caduca, contacta con quien lo publicó.', 'Enlace caducado', 'Solicita un enlace actualizado.'],
  fr: ['Code QR', 'Scannez le code QR ou appuyez longuement dessus.', 'Si le code expire, contactez la personne qui l’a publié.', 'Lien expiré', 'Demandez un nouveau lien.'],
  de: ['QR-Code', 'QR-Code scannen oder gedrückt halten.', 'Bei abgelaufenem Code den Herausgeber kontaktieren.', 'Link abgelaufen', 'Einen aktuellen Link beim Herausgeber anfordern.'],
};

function scanLanguage(header) {
  let best = 'en', weight = 0;
  for (const range of (header || '').toLowerCase().split(',')) {
    const [tag, ...params] = range.trim().split(';');
    const language = tag.trim().split('-')[0];
    const quality = params.find(item => item.trim().startsWith('q='));
    const q = quality ? Number(quality.trim().slice(2)) : 1;
    if (q > weight && q <= 1 && Object.hasOwn(scanText, language)) {
      best = language;
      weight = q;
    }
  }
  return best;
}

const RICH_TEXT_TAG_MAP = {
  a: 'a',
  b: 'strong',
  br: 'br',
  div: 'div',
  em: 'em',
  i: 'em',
  li: 'li',
  ol: 'ol',
  p: 'p',
  span: 'span',
  strong: 'strong',
  u: 'u',
  ul: 'ul',
};

const SORT_FIELD_MAP = {
  created_at: 'created_at',
  updated_at: 'updated_at',
  expiry: 'expiry',
  visit_count: 'visit_count',
  path: 'path',
  name: 'name',
};

class AppError extends Error {
  constructor(message, status = 400, code = 'BAD_REQUEST') {
    super(message);
    this.status = status;
    this.code = code;
  }
}

function escapeHtml(value) {
  return String(value || '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}

function json(data, status = 200, headers = {}) {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      'Content-Type': 'application/json;charset=UTF-8',
      'Cache-Control': 'no-store',
      ...headers,
    },
  });
}

function errorResponse(error) {
  const status = error instanceof AppError ? error.status : 500;
  const code = error instanceof AppError ? error.code : 'INTERNAL_ERROR';
  const message = error instanceof AppError ? error.message : '服务暂时不可用，请稍后重试。';
  return json({ error: message, code }, status);
}

function authConfigured(env) {
  return typeof env.PASSWORD === 'string' && env.PASSWORD.trim().length > 0;
}

async function sessionKey(env) {
  const material = env.SESSION_SECRET || env.PASSWORD;
  return crypto.subtle.importKey('raw', new TextEncoder().encode(material),
    {name:'HMAC', hash:'SHA-256'}, false, ['sign','verify']);
}

async function createSessionToken(env) {
  const expires = Math.floor(Date.now() / 1000) + SESSION_MAX_AGE;
  const payload = `v2.${expires}.${crypto.randomUUID()}`;
  const signature = await crypto.subtle.sign('HMAC', await sessionKey(env), new TextEncoder().encode(payload));
  const encoded = Array.from(new Uint8Array(signature), b => b.toString(16).padStart(2, '0')).join('');
  return payload + '.' + encoded;
}

function getCookieValue(cookieHeader, name) {
  if (!cookieHeader) {
    return '';
  }
  const parts = cookieHeader.split(';');
  for (const part of parts) {
    const [key, ...rest] = part.trim().split('=');
    if (key === name) {
      return rest.join('=');
    }
  }
  return '';
}

async function verifyAuthCookie(request, env) {
  if (!authConfigured(env)) return false;
  const token = getCookieValue(request.headers.get('Cookie') || '', SESSION_COOKIE);
  const parts = /^(v2\.(\d{10,11})\.[0-9a-f-]{36})\.([0-9a-f]{64})$/.exec(token);
  if (!parts) return false;
  const now = Math.floor(Date.now() / 1000);
  const expires = Number(parts[2]);
  if (expires <= now || expires > now + SESSION_MAX_AGE) return false;
  const signature = Uint8Array.from(parts[3].match(/../g), pair => parseInt(pair, 16));
  return crypto.subtle.verify('HMAC', await sessionKey(env), signature, new TextEncoder().encode(parts[1]));
}

function authCookie(url, token, age) {
  const local = url.protocol === 'http:' && ['localhost','127.0.0.1','[::1]'].includes(url.hostname);
  return {'Set-Cookie': `${SESSION_COOKIE}=${token}; Path=/; HttpOnly; SameSite=Strict; Max-Age=${age}${local ? '' : '; Secure'}`};
}

function getChinaDate(dayOffset = 0) {
  const now = new Date(Date.now() + 8 * 60 * 60 * 1000);
  now.setUTCHours(0, 0, 0, 0);
  now.setUTCDate(now.getUTCDate() + dayOffset);
  return now.toISOString().slice(0, 10);
}

function normalizePath(value) {
  return String(value || '').trim().replace(/^\/+/, '');
}

function normalizeExpiry(value) {
  if (!value) {
    return null;
  }
  const text = String(value).trim();
  const dateText = text.slice(0, 10);
  if (!/^\d{4}-\d{2}-\d{2}$/.test(dateText)) {
    throw new AppError('有效日期格式不正确');
  }
  const parsed = new Date(`${dateText}T00:00:00.000Z`);
  if (Number.isNaN(parsed.getTime()) || parsed.toISOString().slice(0, 10) !== dateText) {
    throw new AppError('有效日期格式不正确');
  }
  return dateText;
}

function normalizeBoolean(value, defaultValue = false) {
  if (typeof value === 'boolean') {
    return value;
  }
  if (value === undefined || value === null || value === '') {
    return defaultValue;
  }
  if (typeof value === 'number') {
    return value === 1;
  }
  if (typeof value === 'string') {
    return ['1', 'true', 'yes', 'on'].includes(value.toLowerCase());
  }
  return defaultValue;
}

function assertValidTarget(target) {
  let parsed;
  try {
    parsed = new URL(target);
  } catch {
    throw new AppError('目标 URL 不合法');
  }
  if (parsed.username || parsed.password || !/^https?:\/\/[^/]/i.test(target) || /[\s\\]/.test(target) || parsed.port === '0') {
    throw new AppError('请使用不含账号和密码的 HTTP 或 HTTPS 网页链接');
  }
}

function sanitizeLinkHref(value) {
  const href = String(value || '').trim();
  if (!href) {
    return '';
  }
  if (/^(#|\/(?!\/)|\.\.?(\/|$))/i.test(href)) {
    return href;
  }
  try {
    const parsed = new URL(href);
    if (['http:', 'https:', 'mailto:', 'tel:'].includes(parsed.protocol)) {
      return href;
    }
  } catch {
  }
  return '';
}

function sanitizeRichText(value, fallback = '') {
  const source = String(value || '').trim();
  if (!source) {
    return fallback;
  }

  const tokens = source.matchAll(/<\/?([A-Za-z0-9]+)([^>]*)>/g);
  const stack = [];
  let lastIndex = 0;
  let output = '';

  for (const match of tokens) {
    output += escapeHtml(source.slice(lastIndex, match.index));
    lastIndex = match.index + match[0].length;

    const rawTag = String(match[1] || '').toLowerCase();
    const tag = Object.hasOwn(RICH_TEXT_TAG_MAP, rawTag) && RICH_TEXT_TAG_MAP[rawTag];
    if (!tag) {
      continue;
    }

    const isClosing = match[0][1] === '/';
    if (isClosing) {
      if (tag === 'br') {
        continue;
      }
      if (stack[stack.length - 1] === tag) {
        stack.pop();
        output += `</${tag}>`;
      }
      continue;
    }

    if (tag === 'br') {
      output += '<br>';
      continue;
    }

    if (tag === 'a') {
      const attrs = match[2] || '';
      const hrefMatch = attrs.match(/\bhref\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))/i);
      const safeHref = sanitizeLinkHref(hrefMatch ? (hrefMatch[1] || hrefMatch[2] || hrefMatch[3] || '') : '');
      if (!safeHref) {
        continue;
      }
      const isExternal = !/^(#|\/|\.\.?(\/|$))/i.test(safeHref) && !/^mailto:|^tel:/i.test(safeHref);
      output += `<a href="${escapeHtml(safeHref)}"${isExternal ? ' target="_blank" rel="noopener noreferrer"' : ''}>`;
      stack.push('a');
      continue;
    }

    output += `<${tag}>`;
    stack.push(tag);
  }

  output += escapeHtml(source.slice(lastIndex));

  while (stack.length > 0) {
    output += `</${stack.pop()}>`;
  }

  const normalized = output
    .replace(/(?:&nbsp;|\u00A0)/g, ' ')
    .replace(/<div><\/div>/gi, '')
    .trim();

  return normalized || fallback;
}

function normalizeMappingPayload(payload, options = {}) {
  if (!payload || typeof payload !== 'object' || Array.isArray(payload)) {
    throw new AppError('记录格式不正确');
  }
  const path = normalizePath(payload.path);
  const target = String(payload.target || '').trim();
  const name = String(payload.name || '').trim();
  const expiry = normalizeExpiry(payload.expiry);
  const enabled = normalizeBoolean(payload.enabled, true);
  const isWechat = normalizeBoolean(payload.isWechat, false);
  const qrCodeData = payload.qrCodeData ? String(payload.qrCodeData).trim() : '';
  const announcementHtml = sanitizeRichText(payload.announcementHtml || payload.announcement_html || '', '');
  const hintHtml = sanitizeRichText(payload.hintHtml || payload.hint_html || '', '');

  if (!path) {
    throw new AppError('短链名不能为空');
  }
  if (!/^[A-Za-z0-9_-]+$/.test(path)) {
    throw new AppError('短链名只能包含字母、数字、下划线和横线');
  }
  if (RESERVED_PATHS.has(path)) {
    throw new AppError('该短链名已被系统保留，请使用其他名称');
  }
  if (!target) {
    throw new AppError('目标 URL 不能为空');
  }

  assertValidTarget(target);

  if (isWechat && !qrCodeData) {
    throw new AppError('请提供原始二维码图片');
  }

  const normalized = {
    path,
    target,
    name: name || null,
    expiry,
    enabled,
    isWechat,
    qrCodeData: isWechat ? qrCodeData : null,
    announcementHtml: announcementHtml || null,
    hintHtml: hintHtml || null,
  };

  if (options.includeMeta) {
    normalized.visitCount = Number(payload.visitCount || payload.visit_count || 0) || 0;
    normalized.lastVisitedAt = payload.lastVisitedAt || payload.last_visited_at || null;
    normalized.createdAt = payload.createdAt || payload.created_at || null;
    normalized.updatedAt = payload.updatedAt || payload.updated_at || null;
  }

  return normalized;
}

function isExpiredDate(expiry) {
  if (!expiry) {
    return false;
  }
  return expiry.slice(0, 10) < getChinaDate();
}

function isExpiringDate(expiry) {
  if (!expiry) {
    return false;
  }
  const dateText = expiry.slice(0, 10);
  const today = getChinaDate();
  return dateText >= today && dateText <= getChinaDate(EXPIRING_DAYS);
}

function getMappingStatus(mapping) {
  if (!mapping.enabled) {
    return 'disabled';
  }
  if (mapping.expiry && isExpiredDate(mapping.expiry)) {
    return 'expired';
  }
  if (mapping.expiry && isExpiringDate(mapping.expiry)) {
    return 'expiring';
  }
  return 'active';
}

function serializeMapping(row) {
  const mapping = {
    path: row.path,
    target: row.target,
    name: row.name || '',
    expiry: row.expiry ? String(row.expiry).slice(0, 10) : '',
    enabled: row.enabled === 1 || row.enabled === true,
    isWechat: row.isWechat === 1 || row.isWechat === true,
    qrCodeData: row.qrCodeData || '',
    announcementHtml: row.announcementHtml || row.announcement_html || '',
    hintHtml: row.hintHtml || row.hint_html || '',
    visitCount: Number(row.visit_count || row.visitCount || 0) || 0,
    lastVisitedAt: row.last_visited_at || row.lastVisitedAt || '',
    createdAt: row.created_at || row.createdAt || '',
    updatedAt: row.updated_at || row.updatedAt || '',
  };
  mapping.status = getMappingStatus(mapping);
  return mapping;
}

function parseListParams(searchParams) {
  const page = Math.max(Number(searchParams.get('page') || DEFAULT_PAGE_SIZE / DEFAULT_PAGE_SIZE) || 1, 1);
  const pageSize = Math.min(
    Math.max(Number(searchParams.get('pageSize') || DEFAULT_PAGE_SIZE) || DEFAULT_PAGE_SIZE, 1),
    MAX_PAGE_SIZE
  );
  const query = String(searchParams.get('query') || '').trim().toLowerCase();
  const status = String(searchParams.get('status') || 'all').trim();
  const type = String(searchParams.get('type') || 'all').trim();
  const sortBy = Object.hasOwn(SORT_FIELD_MAP, searchParams.get('sortBy')) ? searchParams.get('sortBy') : 'created_at';
  const sortOrder = String(searchParams.get('sortOrder') || 'desc').toLowerCase() === 'asc' ? 'asc' : 'desc';
  return { page, pageSize, query, status, type, sortBy, sortOrder };
}

function buildFilterQuery(filters) {
  const where = [`path NOT IN (${Array.from(RESERVED_PATHS).map(() => '?').join(',')})`];
  const bindings = Array.from(RESERVED_PATHS);
  const today = getChinaDate();
  const expiringLimit = getChinaDate(EXPIRING_DAYS);

  if (filters.query) {
    const keyword = `%${filters.query}%`;
    where.push(`(
      lower(path) LIKE ?
      OR lower(COALESCE(name, '')) LIKE ?
      OR lower(target) LIKE ?
    )`);
    bindings.push(keyword, keyword, keyword);
  }

  if (filters.type === 'wechat') {
    where.push('isWechat = 1');
  } else if (filters.type === 'normal') {
    where.push('isWechat = 0');
  }

  if (filters.status === 'active') {
    where.push('(enabled = 1 AND (expiry IS NULL OR substr(expiry, 1, 10) > ?))');
    bindings.push(expiringLimit);
  } else if (filters.status === 'expiring') {
    where.push('(enabled = 1 AND expiry IS NOT NULL AND substr(expiry, 1, 10) >= ? AND substr(expiry, 1, 10) <= ?)');
    bindings.push(today, expiringLimit);
  } else if (filters.status === 'expired') {
    where.push('(expiry IS NOT NULL AND substr(expiry, 1, 10) < ?)');
    bindings.push(today);
  } else if (filters.status === 'disabled') {
    where.push('(enabled = 0)');
  }

  return { where: where.join(' AND '), bindings };
}

async function initDatabase(db) {
  if (initializedDatabases.has(db)) return;
  await db.prepare(`
    CREATE TABLE IF NOT EXISTS mappings (
      path TEXT PRIMARY KEY,
      target TEXT NOT NULL,
      name TEXT,
      expiry TEXT,
      enabled INTEGER DEFAULT 1,
      isWechat INTEGER DEFAULT 0,
      qrCodeData TEXT,
      announcementHtml TEXT,
      hintHtml TEXT,
      visit_count INTEGER DEFAULT 0,
      last_visited_at TEXT,
      created_at TEXT DEFAULT CURRENT_TIMESTAMP,
      updated_at TEXT DEFAULT CURRENT_TIMESTAMP
    )
  `).run();

  const tableInfo = await db.prepare('PRAGMA table_info(mappings)').all();
  const columns = new Set((tableInfo.results || []).map((column) => column.name));

  const additions = {
    isWechat: 'INTEGER DEFAULT 0', qrCodeData: 'TEXT', announcementHtml: 'TEXT',
    hintHtml: 'TEXT', visit_count: 'INTEGER DEFAULT 0', last_visited_at: 'TEXT', updated_at: 'TEXT',
  };
  for (const [name, definition] of Object.entries(additions)) {
    if (columns.has(name)) continue;
    try {
      await db.prepare(`ALTER TABLE mappings ADD COLUMN ${name} ${definition}`).run();
    } catch (error) {
      // Another isolate may have migrated the same old database concurrently.
      const latest = await db.prepare('PRAGMA table_info(mappings)').all();
      if (!latest.results.some(column => column.name === name)) throw error;
    }
  }

  await db.prepare(`
    UPDATE mappings
    SET updated_at = COALESCE(NULLIF(updated_at, ''), created_at, CURRENT_TIMESTAMP)
    WHERE updated_at IS NULL OR updated_at = ''
  `).run();

  await db.prepare('CREATE INDEX IF NOT EXISTS idx_mappings_expiry ON mappings(expiry)').run();
  await db.prepare('CREATE INDEX IF NOT EXISTS idx_mappings_created_at ON mappings(created_at)').run();
  await db.prepare('CREATE INDEX IF NOT EXISTS idx_mappings_updated_at ON mappings(updated_at)').run();
  await db.prepare('CREATE INDEX IF NOT EXISTS idx_mappings_enabled_expiry ON mappings(enabled, expiry)').run();
  await db.prepare('CREATE INDEX IF NOT EXISTS idx_mappings_visit_count ON mappings(visit_count)').run();
  await db.prepare('CREATE INDEX IF NOT EXISTS idx_mappings_is_wechat ON mappings(isWechat)').run();
  initializedDatabases.add(db);
}

async function getMappingByPath(db, path) {
  const mapping = await db.prepare(`
    SELECT path, target, name, expiry, enabled, isWechat, qrCodeData, announcementHtml, hintHtml, visit_count, last_visited_at, created_at, updated_at
    FROM mappings
    WHERE path = ?
  `).bind(path).first();
  return mapping ? serializeMapping(mapping) : null;
}

async function ensurePathAvailable(db, path, originalPath = '') {
  const existing = await db.prepare('SELECT path FROM mappings WHERE path = ?').bind(path).first();
  if (existing && existing.path !== originalPath) {
    throw new AppError('短链名已存在', 409, 'PATH_CONFLICT');
  }
}

async function createMapping(db, payload, options = {}) {
  const mapping = normalizeMappingPayload(payload, { includeMeta: options.includeMeta });
  await ensurePathAvailable(db, mapping.path);

  if (options.includeMeta) {
    await db.prepare(`
      INSERT INTO mappings (
        path, target, name, expiry, enabled, isWechat, qrCodeData, announcementHtml, hintHtml,
        visit_count, last_visited_at, created_at, updated_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    `).bind(
      mapping.path,
      mapping.target,
      mapping.name,
      mapping.expiry,
      mapping.enabled ? 1 : 0,
      mapping.isWechat ? 1 : 0,
      mapping.qrCodeData,
      mapping.announcementHtml,
      mapping.hintHtml,
      mapping.visitCount,
      mapping.lastVisitedAt,
      mapping.createdAt || new Date().toISOString(),
      mapping.updatedAt || mapping.createdAt || new Date().toISOString()
    ).run();
  } else {
    await db.prepare(`
      INSERT INTO mappings (path, target, name, expiry, enabled, isWechat, qrCodeData, announcementHtml, hintHtml, updated_at)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    `).bind(
      mapping.path,
      mapping.target,
      mapping.name,
      mapping.expiry,
      mapping.enabled ? 1 : 0,
      mapping.isWechat ? 1 : 0,
      mapping.qrCodeData,
      mapping.announcementHtml,
      mapping.hintHtml,
      new Date().toISOString()
    ).run();
  }

  return getMappingByPath(db, mapping.path);
}

function staleMapping() {
  return new AppError('记录已变化，请刷新后重试', 409, 'STALE_MAPPING');
}

function expectedVersion(payload) {
  if (!Object.hasOwn(payload, 'expectedUpdatedAt')) return null;
  const version = payload.expectedUpdatedAt;
  if (typeof version !== 'string' || !version) throw new AppError('记录版本无效');
  return version;
}

async function updateMapping(db, payload) {
  const originalPath = normalizePath(payload.originalPath);
  if (!originalPath) {
    throw new AppError('原短链名不能为空');
  }

  const expected = expectedVersion(payload);
  const current = await getMappingByPath(db, originalPath);
  if (expected !== null && expected !== current?.updatedAt) throw staleMapping();
  if (!current) throw new AppError('找不到此二维码或短链接', 404, 'NOT_FOUND');
  // Two saves in the same millisecond still need distinct versions.
  const timestamp = new Date(Date.now());
  const nextVersion = new Date(Date.parse(current.updatedAt) + 1);
  const now = (nextVersion > timestamp ? nextVersion : timestamp).toISOString();
  if (Object.hasOwn(payload, 'name') && Object.keys(payload).every(key => ['originalPath', 'name', 'expectedUpdatedAt'].includes(key))) {
    const row = await db.prepare('UPDATE mappings SET name = ?, updated_at = ? WHERE path = ? AND updated_at = ? RETURNING *')
      .bind(String(payload.name || '').trim() || null, now, originalPath, current.updatedAt).first();
    if (!row) throw staleMapping();
    return serializeMapping(row);
  }

  const retainImage = !Object.hasOwn(payload, 'qrCodeData') && normalizeBoolean(payload.isWechat, false);
  if (retainImage && current.target !== String(payload.target || '').trim()) {
    throw new AppError('更换链接时请选择对应的新二维码');
  }
  const mapping = normalizeMappingPayload(retainImage ? {...payload, qrCodeData:current.qrCodeData} : payload);
  if (current.isWechat && mapping.path !== originalPath) {
    throw new AppError('为保留已分享的固定二维码，不能修改原链接路径');
  }
  if (mapping.path !== originalPath) await ensurePathAvailable(db, mapping.path, originalPath);

  const row = await db.prepare(`
    UPDATE mappings
    SET path = ?, target = ?, name = ?, expiry = ?, enabled = ?, isWechat = ?, qrCodeData = CASE WHEN ? THEN qrCodeData ELSE ? END, announcementHtml = ?, hintHtml = ?, updated_at = ?
    WHERE path = ? AND updated_at = ? AND (? = 0 OR (target = ? AND isWechat = 1)) RETURNING *
  `).bind(
    mapping.path,
    mapping.target,
    mapping.name,
    mapping.expiry,
    mapping.enabled ? 1 : 0,
    mapping.isWechat ? 1 : 0,
    retainImage ? 1 : 0,
    retainImage ? null : mapping.qrCodeData,
    mapping.announcementHtml,
    mapping.hintHtml,
    now,
    originalPath, current.updatedAt, retainImage ? 1 : 0, mapping.target
  ).first();

  if (!row) throw staleMapping();
  return serializeMapping(row);
}

async function deleteMapping(db, payload) {
  const normalizedPath = normalizePath(payload.path);
  if (!normalizedPath) {
    throw new AppError('短链名不能为空');
  }
  if (RESERVED_PATHS.has(normalizedPath)) {
    throw new AppError('系统保留的短链名无法删除');
  }
  const expected = expectedVersion(payload);
  const row = await db.prepare('DELETE FROM mappings WHERE path = ? AND (? IS NULL OR updated_at = ?) RETURNING *')
    .bind(normalizedPath, expected, expected).first();
  if (!row && expected !== null) throw staleMapping();
  if (!row) throw new AppError('找不到此二维码或短链接', 404, 'NOT_FOUND');
  return serializeMapping(row);
}

async function bulkDeleteMappings(db, paths, expectedVersions) {
  if (!Array.isArray(paths) || paths.length === 0) {
    throw new AppError('请选择至少一个短链');
  }
  const normalized = [...new Set(paths.map((item) => normalizePath(item)).filter(Boolean))];
  const failures = [];
  const removable = [];

  for (const path of normalized) {
    if (RESERVED_PATHS.has(path)) {
      failures.push({ path, error: '系统保留的短链无法删除' });
      continue;
    }
    if (expectedVersions !== undefined && (!expectedVersions || !Object.hasOwn(expectedVersions, path)
        || typeof expectedVersions[path] !== 'string' || !expectedVersions[path])) {
      throw new AppError('请刷新列表再确认删除');
    }
    removable.push(path);
  }

  const deletedPaths = [];
  if (removable.length > 0) {
    // One JSON parameter also handles a full page of 100 conditional deletions.
    const versions = Object.fromEntries(removable.map(path => [path, expectedVersions?.[path] ?? null]));
    const result = await db.prepare(`
      DELETE FROM mappings
      WHERE path IN (SELECT key FROM json_each(?1))
        AND EXISTS (SELECT 1 FROM json_each(?1) WHERE key = mappings.path
                    AND (value IS NULL OR value = mappings.updated_at))
      RETURNING path
    `).bind(JSON.stringify(versions)).all();
    const deleted = new Set(result.results.map(row => row.path));
    for (const path of removable) {
      if (deleted.has(path)) deletedPaths.push(path);
      else failures.push({ path, error: '记录已变更或不存在' });
    }
  }

  return {
    deletedCount: deletedPaths.length,
    deletedPaths,
    failures,
  };
}

async function listMappings(db, filters) {
  const { where, bindings } = buildFilterQuery(filters);
  const sortBy = SORT_FIELD_MAP[filters.sortBy] || SORT_FIELD_MAP.created_at;
  const sortOrder = filters.sortOrder === 'asc' ? 'ASC' : 'DESC';
  const offset = (filters.page - 1) * filters.pageSize;

  const totalResult = await db.prepare(`SELECT COUNT(*) AS total FROM mappings WHERE ${where}`).bind(...bindings).first();
  const rows = await db.prepare(`
    SELECT path, target, name, expiry, enabled, isWechat, qrCodeData, announcementHtml, hintHtml, visit_count, last_visited_at, created_at, updated_at
    FROM mappings
    WHERE ${where}
    ORDER BY ${sortBy} ${sortOrder}, created_at DESC, path ASC
    LIMIT ? OFFSET ?
  `).bind(...bindings, filters.pageSize, offset).all();

  const items = (rows.results || []).map(serializeMapping);
  const totalItems = Number(totalResult?.total || 0);
  const totalPages = totalItems === 0 ? 0 : Math.ceil(totalItems / filters.pageSize);

  return {
    items,
    pagination: {
      page: filters.page,
      pageSize: filters.pageSize,
      totalItems,
      totalPages,
    },
    summary: {
      query: filters.query,
      status: filters.status,
      type: filters.type,
      sortBy: filters.sortBy,
      sortOrder: filters.sortOrder,
      selectedCount: items.length,
    },
  };
}

async function getExpiringMappings(db) {
  const expiring = await listMappings(db, {
    page: 1,
    pageSize: MAX_PAGE_SIZE,
    query: '',
    status: 'expiring',
    type: 'all',
    sortBy: 'expiry',
    sortOrder: 'asc',
  });
  const expired = await listMappings(db, {
    page: 1,
    pageSize: MAX_PAGE_SIZE,
    query: '',
    status: 'expired',
    type: 'all',
    sortBy: 'expiry',
    sortOrder: 'asc',
  });
  return {
    expiring: expiring.items,
    expired: expired.items,
  };
}

async function getDashboard(db) {
  const today = getChinaDate();
  const expiringLimit = getChinaDate(EXPIRING_DAYS);
  const bindings = Array.from(RESERVED_PATHS);
  const reservedPlaceholders = bindings.map(() => '?').join(',');

  const stats = await db.prepare(`
    SELECT
      COUNT(*) AS total,
      SUM(CASE WHEN enabled = 1 THEN 1 ELSE 0 END) AS active_total,
      SUM(CASE WHEN enabled = 0 THEN 1 ELSE 0 END) AS disabled_total,
      SUM(CASE WHEN expiry IS NOT NULL AND substr(expiry, 1, 10) < ? THEN 1 ELSE 0 END) AS expired_total,
      SUM(CASE WHEN enabled = 1 AND expiry IS NOT NULL AND substr(expiry, 1, 10) >= ? AND substr(expiry, 1, 10) <= ? THEN 1 ELSE 0 END) AS expiring_total,
      SUM(CASE WHEN isWechat = 1 THEN 1 ELSE 0 END) AS wechat_total,
      SUM(COALESCE(visit_count, 0)) AS visit_total
    FROM mappings
    WHERE path NOT IN (${reservedPlaceholders})
  `).bind(today, today, expiringLimit, ...bindings).first();

  const topVisited = await db.prepare(`
    SELECT path, target, name, expiry, enabled, isWechat, qrCodeData, announcementHtml, hintHtml, visit_count, last_visited_at, created_at, updated_at
    FROM mappings
    WHERE path NOT IN (${reservedPlaceholders})
    ORDER BY visit_count DESC, updated_at DESC
    LIMIT 5
  `).bind(...bindings).all();

  return {
    total: Number(stats?.total || 0),
    active: Number(stats?.active_total || 0),
    disabled: Number(stats?.disabled_total || 0),
    expiring: Number(stats?.expiring_total || 0),
    expired: Number(stats?.expired_total || 0),
    wechat: Number(stats?.wechat_total || 0),
    visits: Number(stats?.visit_total || 0),
    topVisited: (topVisited.results || []).map(serializeMapping),
  };
}

async function exportMappings(db) {
  const bindings = Array.from(RESERVED_PATHS);
  const placeholders = bindings.map(() => '?').join(',');
  const rows = await db.prepare(`
    SELECT path, target, name, expiry, enabled, isWechat, qrCodeData, announcementHtml, hintHtml, visit_count, last_visited_at, created_at, updated_at
    FROM mappings
    WHERE path NOT IN (${placeholders})
    ORDER BY created_at DESC
  `).bind(...bindings).all();
  return (rows.results || []).map(serializeMapping);
}

async function importMappings(db, items) {
  if (!Array.isArray(items) || items.length === 0) {
    throw new AppError('导入数据不能为空');
  }

  const failures = [];
  let successCount = 0;

  for (const item of items) {
    try {
      await createMapping(db, item, { includeMeta: true });
      successCount += 1;
    } catch (error) {
      failures.push({
        path: normalizePath(item?.path),
        error: error instanceof AppError ? error.message : '导入失败',
      });
    }
  }

  return {
    successCount,
    failureCount: failures.length,
    failures,
  };
}

async function cleanupExpiredMappings(db) {
  const cutoff = getChinaDate(-EXPIRED_RETENTION_DAYS);
  const result = await db.prepare(`
    DELETE FROM mappings
    WHERE expiry IS NOT NULL AND substr(expiry, 1, 10) < ?
  `).bind(cutoff).run();
  return Number(result.meta?.changes || 0);
}

async function trackVisit(db, path) {
  await db.prepare(`
    UPDATE mappings
    SET visit_count = COALESCE(visit_count, 0) + 1,
        last_visited_at = ?
    WHERE path = ?
  `).bind(new Date().toISOString(), path).run();
}

async function readRequestJson(request) {
  let body;
  try {
    body = await request.json();
  } catch {
    throw new AppError('请求数据格式不正确');
  }
  if (!body || typeof body !== 'object') throw new AppError('请求数据格式不正确');
  return body;
}

async function serveAsset(request, env, url, path) {
  if (!env.ASSETS || typeof env.ASSETS.fetch !== 'function') {
    return new Response('Not Found', { status: 404 });
  }
  let targetUrl = new URL(request.url);
  if (path === 'admin') {
    targetUrl = new URL('/admin.html', url.origin);
  } else if (path === 'login') {
    targetUrl = new URL('/login.html', url.origin);
  }
  return env.ASSETS.fetch(new Request(targetUrl.toString(), request));
}

function shouldServeAssetFirst(path) {
  return !path || path === 'admin' || path === 'login' || path.includes('.') || RESERVED_PATHS.has(path);
}

function createExpiredHtml(mapping, lang) {
  const [, , , expired, advice] = scanText[lang];
  const title = escapeHtml(mapping.name ? mapping.name + ' · ' + expired : expired);
  const expiry = escapeHtml(mapping.expiry || '');
  return `<!DOCTYPE html>
<html lang="${lang}">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>${title}</title>
  <style>
    :root { color-scheme: light dark; }
    *, *::before, *::after { box-sizing: border-box; }
    body { margin: 0; min-height: 100vh; display: flex; align-items: center; justify-content: center; padding: 24px; background: #f5f5f5; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; }
    .card { width: min(100%, 360px); padding: 28px 24px; text-align: center; background: #fff; border-radius: 18px; box-shadow: 0 12px 32px rgba(15, 23, 42, 0.08); }
    h1 { overflow-wrap: anywhere; margin: 0 0 12px; font-size: 24px; color: #242424; }
    p { margin: 8px 0; color: #6b7280; line-height: 1.6; }
    @media (prefers-color-scheme: dark) {
      body { background: #181818; }
      .card { background: #242424; box-shadow: none; }
      h1 { color: #f8fafc; }
      p { color: #c9c9c9; }
    }
  </style>
</head>
<body>
  <div class="card">
    <h1>${title}</h1>
    <p>${expiry}</p>
    <p>${advice}</p>
  </div>
</body>
</html>`;
}

function createQRHtml(mapping, lang) {
  const [label, instruction, hint] = scanText[lang];
  const title = escapeHtml(mapping.name || label);
  const announcementHtml = sanitizeRichText(mapping.announcementHtml || mapping.announcement_html || '', '<p>' + instruction + '</p>');
  const hintHtml = sanitizeRichText(mapping.hintHtml || mapping.hint_html || '', '<p>' + hint + '</p>');
  return `<!DOCTYPE html>
<html lang="${lang}">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>${title}</title>
  <style>
    :root { color-scheme: light dark; }
    *, *::before, *::after { box-sizing: border-box; }
    body { margin: 0; min-height: 100vh; display: flex; align-items: center; justify-content: center; padding: 24px; background: #f5f5f5; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; }
    .card { width: min(100%, 420px); padding: 28px 24px; text-align: center; background: #fff; border-radius: 18px; box-shadow: 0 12px 32px rgba(15, 23, 42, 0.08); }
    .icon { width: 40px; height: 40px; margin-bottom: 12px; }
    h1 { overflow-wrap: anywhere; margin: 0 0 8px; font-size: 24px; color: #242424; }
    .rich-text { color: #6b7280; line-height: 1.7; }
    .rich-text :where(p, div, ul, ol) { margin: 10px 0 0; }
    .rich-text :where(p, div, ul, ol):first-child { margin-top: 0; }
    .rich-text :where(ul, ol) { padding-left: 1.4em; text-align: left; }
    .rich-text :where(li + li) { margin-top: 0.35em; }
    .rich-text a { color: #2563eb; text-decoration: underline; }
    img.qr { width: 100%; max-width: 260px; margin: 18px auto 0; border-radius: 16px; display: block; background: #fff; }
    @media (prefers-color-scheme: dark) {
      body { background: #181818; }
      .card { background: #242424; box-shadow: none; }
      h1 { color: #f8fafc; }
      .rich-text { color: #c9c9c9; }
      .rich-text a { color: #93c5fd; }
    }
  </style>
</head>
<body>
  <div class="card">
    <img class="icon" src="/favicon.svg" alt="">
    <h1>${title}</h1>
    <div class="rich-text">${announcementHtml}</div>
    <img class="qr" src="${escapeHtml(mapping.qrCodeData || '')}" alt="${label}">
    <div class="rich-text">${hintHtml}</div>
  </div>
</body>
</html>`;
}

async function handleApi(request, env, ctx, url, path) {
  if (path === 'api/login') {
    if (request.method !== 'POST') {
      return json({ error: 'Method Not Allowed' }, 405);
    }
    try {
      const body = await readRequestJson(request);
      if (!authConfigured(env)) throw new AppError('服务尚未配置管理密码。', 503, 'AUTH_NOT_CONFIGURED');
      if (body?.password !== env.PASSWORD) {
        throw new AppError('密码错误，请重试', 401, 'UNAUTHORIZED');
      }
      return json({ success: true, supportsRename: true, supportsConditionalWrites: true }, 200, authCookie(url, await createSessionToken(env), SESSION_MAX_AGE));
    } catch (error) {
      return errorResponse(error);
    }
  }

  if (path === 'api/logout') {
    if (request.method !== 'POST') {
      return json({ error: 'Method Not Allowed' }, 405);
    }
    return json({ success: true }, 200, authCookie(url, '', 0));
  }

  if (path === 'api/session') {
    const authenticated = await verifyAuthCookie(request, env);
    if (!authenticated) {
      return json({ error: 'Unauthorized', authenticated: false }, 401);
    }
    return json({ authenticated: true });
  }

  if (!(await verifyAuthCookie(request, env))) {
    return json({ error: 'Unauthorized' }, 401);
  }

  const db = env.DB;
  try {
    await initDatabase(db);
    if (path === 'api/dashboard' && request.method === 'GET') {
      return json(await getDashboard(db));
    }

    if (path === 'api/expiring-mappings' && request.method === 'GET') {
      return json(await getExpiringMappings(db));
    }

    if (path === 'api/mappings' && request.method === 'GET') {
      return json(await listMappings(db, parseListParams(url.searchParams)));
    }

    if (path === 'api/mappings/export' && request.method === 'GET') {
      const exported = await exportMappings(db);
      const filename = `mappings-${getChinaDate().replace(/-/g, '')}.json`;
      return new Response(JSON.stringify({ items: exported }, null, 2), {
        headers: {
          'Content-Type': 'application/json;charset=UTF-8',
          'Content-Disposition': `attachment; filename="${filename}"`,
          'Cache-Control': 'no-store',
        },
      });
    }

    if (path === 'api/mappings/import' && request.method === 'POST') {
      const body = await readRequestJson(request);
      const items = Array.isArray(body) ? body : body.items;
      return json(await importMappings(db, items));
    }

    if (path === 'api/mappings/bulk-delete' && request.method === 'POST') {
      const body = await readRequestJson(request);
      return json(await bulkDeleteMappings(db, body.paths, body.expectedVersions));
    }

    if (path === 'api/mapping') {
      if (request.method === 'GET') {
        const mappingPath = normalizePath(url.searchParams.get('path'));
        if (!mappingPath) {
          throw new AppError('缺少 path 参数');
        }
        const mapping = await getMappingByPath(db, mappingPath);
        if (!mapping) {
          throw new AppError('找不到此二维码或短链接', 404, 'NOT_FOUND');
        }
        return json(mapping);
      }

      if (request.method === 'POST') {
        return json(await createMapping(db, await readRequestJson(request)), 201);
      }

      if (request.method === 'PUT') {
        return json(await updateMapping(db, await readRequestJson(request)));
      }

      if (request.method === 'DELETE') {
        const body = await readRequestJson(request);
        return json(await deleteMapping(db, body));
      }
    }

    return json({ error: 'Not Found' }, 404);
  } catch (error) {
    return errorResponse(error);
  }
}

const publicHeaders = {
  'Cache-Control': 'no-store',
  'Referrer-Policy': 'no-referrer',
  'X-Content-Type-Options': 'nosniff',
};
const publicHtmlHeaders = {
  ...publicHeaders,
  'Content-Type': 'text/html;charset=UTF-8',
  'Vary': 'Accept-Language',
  'Content-Security-Policy': "default-src 'none'; img-src 'self' data: https:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'",
};

async function handleMappingRequest(path, db, ctx, request) {
  const mapping = await getMappingByPath(db, path);
  if (!mapping) {
    return null;
  }

  if (!mapping.enabled) {
    return new Response('Not Found', { status: 404, headers: publicHeaders });
  }

  if (mapping.expiry && isExpiredDate(mapping.expiry)) {
    return new Response(createExpiredHtml(mapping, scanLanguage(request.headers.get('Accept-Language'))), {
      status: 404,
      headers: publicHtmlHeaders,
    });
  }

  ctx.waitUntil(trackVisit(db, path));

  if (mapping.isWechat && mapping.qrCodeData) {
    return new Response(createQRHtml(mapping, scanLanguage(request.headers.get('Accept-Language'))), {
      headers: publicHtmlHeaders,
    });
  }

  const destination = new URL(mapping.target);
  return new Response(null, { status: 302, headers: { ...publicHeaders, Location: destination.href } });
}

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    const path = normalizePath(url.pathname);

    if (!path) {
      return Response.redirect(`${url.origin}/admin`, 302);
    }

    if (path.startsWith('api/')) {
      return handleApi(request, env, ctx, url, path);
    }

    if (shouldServeAssetFirst(path)) {
      return serveAsset(request, env, url, path);
    }

    let mappingResponse;
    try {
      mappingResponse = await handleMappingRequest(path, env.DB, ctx, request);
    } catch (error) {
      if (!/no such (?:table|column)/i.test(error.message)) throw error;
      initializedDatabases.delete(env.DB);
      await initDatabase(env.DB);
      mappingResponse = await handleMappingRequest(path, env.DB, ctx, request);
    }
    if (mappingResponse) {
      return mappingResponse;
    }

    return serveAsset(request, env, url, path);
  },

  async scheduled(controller, env) {
    const db = env.DB;
    await initDatabase(db);
    const expiring = await getExpiringMappings(db);
    const cleanedCount = await cleanupExpiredMappings(db);
    console.log(JSON.stringify({
      expiringCount: expiring.expiring.length,
      expiredCount: expiring.expired.length,
      cleanedCount,
    }));
  },
};
