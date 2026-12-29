const express = require('express');
const cors = require('cors');
const multer = require('multer');
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

const app = express();
const PORT = process.env.PORT || 3000;
const ADMIN_PASSWORD = process.env.ADMIN_PASSWORD || 'virkvirk@0053';
const SESSION_SECRET = process.env.SESSION_SECRET || crypto.createHash('sha256').update(`session:${ADMIN_PASSWORD}:cryptoric-v3`).digest('hex');
const APP_CLIENT_SECRET = 'cryptoric-ios-v3-client-hmac-2026';

// CryptoricAuth v2 Config — matches LicenseManager.swift
const CRYPTORIC_AUTH = {
  apiBaseURL: 'https://cryptoricauthv2.alwaysdata.net/api/v1',
  appID: '6ad364c6f6a9424dff7e5ca2',
  identifier: 'f28812223d36ea4d',
  secret: 'c263bb77d1dd8b48864e59d51151eb947444df915b73e1b3af82cc95552a5b66',
  appVersion: '2.4.9'
};

// Optional Vercel KV / Upstash Redis REST persistence (recommended on Vercel)
const KV_URL = process.env.KV_REST_API_URL || process.env.UPSTASH_REDIS_REST_URL || '';
const KV_TOKEN = process.env.KV_REST_API_TOKEN || process.env.UPSTASH_REDIS_REST_TOKEN || '';
const USE_KV = Boolean(KV_URL && KV_TOKEN);

// Local / Vercel /tmp fallback storage
const IS_VERCEL = Boolean(process.env.VERCEL);
const BASE_STORAGE = IS_VERCEL ? '/tmp/cryptoric-panel' : __dirname;
const DATA_DIR = path.join(BASE_STORAGE, 'data');
const UPLOADS_DIR = path.join(BASE_STORAGE, 'uploads');
const DB_PATH = path.join(DATA_DIR, 'config.json');

fs.mkdirSync(DATA_DIR, { recursive: true });
fs.mkdirSync(UPLOADS_DIR, { recursive: true });

// MARK: - Rate Limiter (Brute-force & Spam Protection)
const rateBuckets = new Map();
function checkRateLimit(ip, bucket, maxAttempts, windowMs) {
  const key = `${bucket}:${ip}`;
  const now = Date.now();
  const entry = rateBuckets.get(key);
  if (!entry || now > entry.resetAt) {
    rateBuckets.set(key, { count: 1, resetAt: now + windowMs });
    return true;
  }
  if (entry.count >= maxAttempts) {
    return false;
  }
  entry.count += 1;
  return true;
}

function getClientIP(req) {
  const fwd = req.headers['x-forwarded-for'];
  if (typeof fwd === 'string' && fwd.length > 0) {
    return fwd.split(',')[0].trim();
  }
  return req.socket?.remoteAddress || 'unknown';
}

// MARK: - State & Persistence
function defaultState() {
  return {
    updatedAt: new Date().toISOString(),
    gameModes: {
      normal: { locked: false, notice: '' },
      india:  { locked: true,  notice: 'Coming Soon' },
      max:    { locked: false, notice: '' }
    },
    patches: {
      'normal:head':  { id: 'normal:head',  gameMode: 'normal', title: 'Aim Head',          locked: false, safety: 'safe', notice: '' },
      'normal:heada': { id: 'normal:heada', gameMode: 'normal', title: 'Aim Head + Antena', locked: false, safety: 'safe', notice: '' },
      'normal:neck':  { id: 'normal:neck',  gameMode: 'normal', title: 'Aim Neck',          locked: false, safety: 'safe', notice: '' },
      'normal:necka': { id: 'normal:necka', gameMode: 'normal', title: 'Aim Neck + Antena', locked: false, safety: 'safe', notice: '' },
      'normal:drag':  { id: 'normal:drag',  gameMode: 'normal', title: 'Aim Drag',          locked: false, safety: 'safe', notice: '' },
      'normal:draga': { id: 'normal:draga', gameMode: 'normal', title: 'Aim Drag + Antena', locked: false, safety: 'safe', notice: '' },
      'normal:body':  { id: 'normal:body',  gameMode: 'normal', title: 'Aim Body',          locked: false, safety: 'safe', notice: '' },
      'normal:bodya': { id: 'normal:bodya', gameMode: 'normal', title: 'Aim Body + Antena', locked: false, safety: 'safe', notice: '' },
      'max:aimDrag':      { id: 'max:aimDrag',      gameMode: 'max', title: 'Aim Drag',       locked: false, safety: 'safe', notice: '' },
      'max:dragAntenna':  { id: 'max:dragAntenna',  gameMode: 'max', title: 'Drag + Antena',  locked: false, safety: 'safe', notice: '' },
      'max:neckAntenna':  { id: 'max:neckAntenna',  gameMode: 'max', title: 'Neck + Antena',  locked: false, safety: 'safe', notice: '' },
      'max:bodyAntenna':  { id: 'max:bodyAntenna',  gameMode: 'max', title: 'Body + Antena',  locked: false, safety: 'safe', notice: '' },
      'max:magicAntenna': { id: 'max:magicAntenna', gameMode: 'max', title: 'Magic + Antena', locked: false, safety: 'safe', notice: '' }
    },
    remotePatches: [],
    trackedKeys: {}
  };
}

async function kvCommand(cmd, ...args) {
  const res = await fetch(KV_URL, {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${KV_TOKEN}`,
      'Content-Type': 'application/json'
    },
    body: JSON.stringify([cmd.toUpperCase(), ...args])
  });
  if (!res.ok) throw new Error(`KV ${cmd} failed: ${res.status}`);
  return res.json();
}

async function kvSetJSON(key, value) {
  await kvCommand('SET', key, JSON.stringify(value));
}

async function kvGetJSON(key) {
  const data = await kvCommand('GET', key);
  if (!data || data.result == null) return null;
  let parsed = data.result;
  if (typeof parsed === 'string') {
    parsed = JSON.parse(parsed);
  }
  // Recover gracefully if an older double-encoded string was stored
  if (typeof parsed === 'string' && (parsed.startsWith('{') || parsed.startsWith('['))) {
    parsed = JSON.parse(parsed);
  }
  return parsed;
}

async function loadState() {
  const def = defaultState();
  try {
    let parsed = null;
    if (USE_KV) {
      parsed = await kvGetJSON('cryptoric:config');
    } else if (fs.existsSync(DB_PATH)) {
      parsed = JSON.parse(fs.readFileSync(DB_PATH, 'utf8'));
    }
    if (parsed) {
      return {
        updatedAt: parsed.updatedAt || def.updatedAt,
        gameModes: { ...def.gameModes, ...(parsed.gameModes || {}) },
        patches: { ...def.patches, ...(parsed.patches || {}) },
        remotePatches: Array.isArray(parsed.remotePatches) ? parsed.remotePatches : [],
        trackedKeys: parsed.trackedKeys || {}
      };
    }
  } catch (err) {
    console.error('loadState error:', err.message);
  }
  await saveState(def);
  return def;
}

async function saveState(state) {
  state.updatedAt = new Date().toISOString();
  if (USE_KV) {
    await kvSetJSON('cryptoric:config', state);
  } else {
    fs.writeFileSync(DB_PATH, JSON.stringify(state, null, 2), 'utf8');
  }
}

async function savePatchBytes(id, buffer) {
  if (USE_KV) {
    await kvSetJSON(`cryptoric:file:${id}`, buffer.toString('base64'));
  } else {
    fs.writeFileSync(path.join(UPLOADS_DIR, `${id}.bin`), buffer);
  }
}

async function loadPatchBytes(id, storedFilename) {
  if (USE_KV) {
    const b64 = await kvGetJSON(`cryptoric:file:${id}`);
    return b64 ? Buffer.from(b64, 'base64') : null;
  }
  const fp = path.join(UPLOADS_DIR, storedFilename);
  return fs.existsSync(fp) ? fs.readFileSync(fp) : null;
}

async function deletePatchBytes(id, storedFilename) {
  if (USE_KV) {
    await kvCommand('del', `cryptoric:file:${id}`).catch(() => {});
  } else {
    const fp = path.join(UPLOADS_DIR, storedFilename);
    if (fs.existsSync(fp)) fs.unlinkSync(fp);
  }
}

// MARK: - Auth & Security Helpers
function safeEqualString(a, b) {
  const ha = crypto.createHash('sha256').update(String(a)).digest();
  const hb = crypto.createHash('sha256').update(String(b)).digest();
  return crypto.timingSafeEqual(ha, hb);
}

function issueAdminToken() {
  const payload = Buffer.from(JSON.stringify({
    sub: 'admin',
    iat: Date.now(),
    exp: Date.now() + 12 * 60 * 60 * 1000
  })).toString('base64url');
  const sig = crypto.createHmac('sha256', SESSION_SECRET).update(payload).digest('base64url');
  return `${payload}.${sig}`;
}

function verifyAdminToken(token) {
  if (!token || typeof token !== 'string') return false;
  const parts = token.split('.');
  if (parts.length !== 2) return false;
  const [payload, sig] = parts;
  const expected = crypto.createHmac('sha256', SESSION_SECRET).update(payload).digest('base64url');
  if (!safeEqualString(sig, expected)) return false;
  try {
    const data = JSON.parse(Buffer.from(payload, 'base64url').toString('utf8'));
    return data.sub === 'admin' && typeof data.exp === 'number' && Date.now() < data.exp;
  } catch {
    return false;
  }
}

function requireAdmin(req, res, next) {
  const authHeader = req.headers.authorization || '';
  const bearer = authHeader.startsWith('Bearer ') ? authHeader.slice(7).trim() : '';
  if (bearer && verifyAdminToken(bearer)) {
    return next();
  }
  const legacyPw = req.headers['x-admin-password'];
  if (typeof legacyPw === 'string' && safeEqualString(legacyPw, ADMIN_PASSWORD)) {
    return next();
  }
  return res.status(401).json({ error: 'Unauthorized' });
}

function sanitizeRelativePath(raw) {
  if (!raw || typeof raw !== 'string') return null;
  const trimmed = raw.trim().replace(/\\/g, '/');
  if (!trimmed || trimmed.startsWith('/') || trimmed.includes('..') || /[\x00-\x1f]/.test(trimmed)) {
    return null;
  }
  return trimmed;
}

function parseExpiration(expStr) {
  if (!expStr) return null;
  const clean = String(expStr).trim();
  if (!clean || clean === '0' || clean.toLowerCase() === 'false' || clean.toLowerCase() === 'lifetime') {
    return null;
  }
  const num = Number(clean);
  if (!Number.isNaN(num) && num > 0) {
    const ms = num > 1e12 ? num : num * 1000;
    return new Date(ms).toISOString();
  }
  const parsed = Date.parse(clean.replace(' ', 'T') + (clean.includes('T') || clean.includes('Z') ? '' : 'Z'));
  if (!Number.isNaN(parsed)) {
    return new Date(parsed).toISOString();
  }
  return null;
}

const upload = multer({
  storage: multer.memoryStorage(),
  limits: { fileSize: 10 * 1024 * 1024 }
});

// Security headers
app.use((req, res, next) => {
  res.setHeader('X-Content-Type-Options', 'nosniff');
  res.setHeader('X-Frame-Options', 'DENY');
  res.setHeader('Referrer-Policy', 'no-referrer');
  res.setHeader('X-XSS-Protection', '0');
  res.setHeader(
    'Content-Security-Policy',
    "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; connect-src 'self'; img-src 'self' data:;"
  );
  next();
});

app.use('/api', (req, res, next) => {
  res.setHeader('Cache-Control', 'no-store, no-cache, must-revalidate, proxy-revalidate');
  res.setHeader('Pragma', 'no-cache');
  res.setHeader('Expires', '0');
  next();
});

app.use(cors());
app.use(express.json({ limit: '1mb' }));
app.use(express.static(path.join(__dirname, 'public')));

// MARK: - Public API (Consumed by iOS IPA)

app.get('/api/health', (req, res) => {
  res.json({ ok: true, storage: USE_KV ? 'vercel-kv' : (IS_VERCEL ? 'tmp-ephemeral' : 'local-json') });
});

app.get('/api/config', async (req, res) => {
  const state = await loadState();
  const proto = req.headers['x-forwarded-proto'] || req.protocol || 'https';
  const baseUrl = `${proto}://${req.get('host')}`;
  res.json({
    updatedAt: state.updatedAt,
    gameModes: state.gameModes,
    patches: Object.values(state.patches),
    remotePatches: state.remotePatches.map((rp) => ({
      ...rp,
      downloadUrl: `${baseUrl}/api/files/${rp.id}`
    }))
  });
});

app.get('/api/files/:id', async (req, res) => {
  const state = await loadState();
  const patch = state.remotePatches.find((p) => p.id === req.params.id);
  if (!patch) {
    return res.status(404).json({ error: 'Patch file not found' });
  }
  const bytes = await loadPatchBytes(patch.id, patch.storedFilename);
  if (!bytes) {
    return res.status(404).json({ error: 'Stored file missing' });
  }
  res.setHeader('Content-Type', 'application/octet-stream');
  res.setHeader('Content-Disposition', `attachment; filename="${patch.targetFilename}"`);
  res.send(bytes);
});

app.post('/api/key/heartbeat', async (req, res) => {
  const ip = getClientIP(req);
  if (!checkRateLimit(ip, 'heartbeat', 30, 60 * 1000)) {
    return res.status(429).json({ error: 'Too many requests' });
  }

  // Verify client HMAC signature to block fake heartbeat spam
  const ts = String(req.headers['x-cryptoric-ts'] || '');
  const sig = String(req.headers['x-cryptoric-sig'] || '');
  const { key, expiresAt, hwid, iosVersion, device } = req.body || {};
  if (!key || typeof key !== 'string' || key.length > 128) {
    return res.status(400).json({ error: 'Invalid key' });
  }
  const trimmed = key.trim();
  const expectedSig = crypto
    .createHmac('sha256', APP_CLIENT_SECRET)
    .update(`${trimmed}:${ts}`)
    .digest('hex');

  if (!ts || !sig || !safeEqualString(sig.toLowerCase(), expectedSig.toLowerCase())) {
    return res.status(403).json({ error: 'Invalid client signature' });
  }

  const state = await loadState();
  state.trackedKeys[trimmed] = {
    key: trimmed,
    expiresAt: expiresAt || state.trackedKeys[trimmed]?.expiresAt || null,
    hwid: String(hwid || state.trackedKeys[trimmed]?.hwid || '').slice(0, 80),
    iosVersion: String(iosVersion || state.trackedKeys[trimmed]?.iosVersion || '').slice(0, 32),
    device: String(device || state.trackedKeys[trimmed]?.device || '').slice(0, 64),
    status: 'active',
    lastSeen: new Date().toISOString()
  };
  await saveState(state);
  res.json({ ok: true });
});

// MARK: - Admin API

app.post('/api/admin/login', (req, res) => {
  const ip = getClientIP(req);
  if (!checkRateLimit(ip, 'login', 8, 15 * 60 * 1000)) {
    return res.status(429).json({ error: 'Too many login attempts. Wait 15 minutes.' });
  }
  const { password } = req.body || {};
  if (typeof password === 'string' && safeEqualString(password, ADMIN_PASSWORD)) {
    return res.json({ ok: true, token: issueAdminToken(), storage: USE_KV ? 'vercel-kv' : (IS_VERCEL ? 'tmp-ephemeral' : 'local-json') });
  }
  res.status(401).json({ error: 'Invalid password' });
});

app.put('/api/admin/game-mode/:mode', requireAdmin, async (req, res) => {
  const mode = req.params.mode;
  const state = await loadState();
  if (!state.gameModes[mode]) {
    return res.status(404).json({ error: 'Unknown game mode' });
  }
  const { locked, notice } = req.body || {};
  if (typeof locked === 'boolean') state.gameModes[mode].locked = locked;
  if (typeof notice === 'string') state.gameModes[mode].notice = notice.slice(0, 120);
  await saveState(state);
  res.json({ ok: true, gameMode: state.gameModes[mode] });
});

app.put('/api/admin/patch/:id', requireAdmin, async (req, res) => {
  const id = req.params.id;
  const state = await loadState();
  const patch = state.patches[id];
  if (!patch) {
    return res.status(404).json({ error: 'Patch not found' });
  }
  const { locked, safety, notice } = req.body || {};
  if (typeof locked === 'boolean') patch.locked = locked;
  if (['safe', 'risky', 'banned'].includes(safety)) patch.safety = safety;
  if (typeof notice === 'string') patch.notice = notice.slice(0, 120);
  await saveState(state);
  res.json({ ok: true, patch });
});

app.post('/api/admin/remote-patch', requireAdmin, upload.single('file'), async (req, res) => {
  if (!req.file || !req.file.buffer) {
    return res.status(400).json({ error: 'No file uploaded' });
  }
  const {
    gameMode = 'normal',
    title,
    targetRelativePath,
    safety = 'safe',
    hasAntenna = 'false',
    iconName = 'bolt.fill',
    notice = ''
  } = req.body || {};

  if (!title || typeof title !== 'string' || !title.trim() || !['normal', 'max', 'india'].includes(gameMode)) {
    return res.status(400).json({ error: 'Invalid title or gameMode' });
  }

  const defaultPaths = {
    normal: 'Documents/contentcache/Optional/ios/optionalavatarres/gameassetbundles/avatar/assetindexer.dPZCmLmuumo4oaLW5H6oNbHz1EI~3D',
    max:    'Documents/contentcache/Compulsory/ios/gameassetbundles/avatar/assetindexer.JV5ox4JAgWmTes~2BQunuAmJqR5S8~3D',
    india:  'Documents/contentcache/Compulsory/ios/gameassetbundles/avatar/assetindexer.dPZCmLmuumo4oaLW5H6oNbHz1EI~3D'
  };

  const resolvedPath = targetRelativePath && targetRelativePath.trim()
    ? sanitizeRelativePath(targetRelativePath)
    : defaultPaths[gameMode];

  if (!resolvedPath) {
    return res.status(400).json({ error: 'Invalid targetRelativePath' });
  }

  const targetFilename = path.basename(resolvedPath);
  const id = crypto.randomUUID();
  const storedFilename = `${id}.bin`;

  await savePatchBytes(id, req.file.buffer);

  const state = await loadState();
  const entry = {
    id,
    gameMode,
    title: title.trim().slice(0, 60),
    targetRelativePath: resolvedPath,
    targetFilename,
    storedFilename,
    originalFilename: String(req.file.originalname || 'patch.bin').slice(0, 120),
    byteCount: req.file.size,
    locked: false,
    safety: ['safe', 'risky', 'banned'].includes(safety) ? safety : 'safe',
    hasAntenna: hasAntenna === 'true' || hasAntenna === true,
    iconName: String(iconName || 'bolt.fill').slice(0, 48),
    notice: String(notice || '').slice(0, 120),
    createdAt: new Date().toISOString()
  };

  state.remotePatches.push(entry);
  await saveState(state);
  res.json({ ok: true, remotePatch: entry });
});

app.put('/api/admin/remote-patch/:id', requireAdmin, async (req, res) => {
  const state = await loadState();
  const patch = state.remotePatches.find((p) => p.id === req.params.id);
  if (!patch) {
    return res.status(404).json({ error: 'Remote patch not found' });
  }
  const { locked, safety, notice, title } = req.body || {};
  if (typeof locked === 'boolean') patch.locked = locked;
  if (['safe', 'risky', 'banned'].includes(safety)) patch.safety = safety;
  if (typeof notice === 'string') patch.notice = notice.slice(0, 120);
  if (typeof title === 'string' && title.trim()) patch.title = title.trim().slice(0, 60);
  await saveState(state);
  res.json({ ok: true, remotePatch: patch });
});

app.delete('/api/admin/remote-patch/:id', requireAdmin, async (req, res) => {
  const state = await loadState();
  const idx = state.remotePatches.findIndex((p) => p.id === req.params.id);
  if (idx === -1) {
    return res.status(404).json({ error: 'Remote patch not found' });
  }
  const [removed] = state.remotePatches.splice(idx, 1);
  await deletePatchBytes(removed.id, removed.storedFilename);
  await saveState(state);
  res.json({ ok: true });
});

app.get('/api/admin/keys', requireAdmin, async (req, res) => {
  const state = await loadState();
  const list = Object.values(state.trackedKeys).sort((a, b) =>
    (b.lastSeen || '').localeCompare(a.lastSeen || '')
  );
  res.json({ keys: list });
});

app.post('/api/admin/keys/verify', requireAdmin, async (req, res) => {
  const { key, hwid = 'ADMIN-PANEL-CHECK' } = req.body || {};
  if (!key || typeof key !== 'string' || !key.trim()) {
    return res.status(400).json({ error: 'Key is required' });
  }
  const trimmed = key.trim();
  try {
    const form = new URLSearchParams({
      action: 'verify',
      identifier: CRYPTORIC_AUTH.identifier,
      secret: CRYPTORIC_AUTH.secret,
      key: trimmed,
      hwid,
      device: 'Admin Panel',
      platform: 'Web Panel',
      client_version: CRYPTORIC_AUTH.appVersion
    });

    const resp = await fetch(CRYPTORIC_AUTH.apiBaseURL, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/x-www-form-urlencoded',
        'User-Agent': 'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)'
      },
      body: form.toString()
    });
    const raw = await resp.text();
    const first = raw.indexOf('{');
    const last = raw.lastIndexOf('}');
    const json = first !== -1 && last !== -1 ? JSON.parse(raw.slice(first, last + 1)) : {};

    const rawSuccess = json.success ?? json.ok ?? json.valid;
    const success = rawSuccess === true || rawSuccess === 1 || rawSuccess === 'true' || rawSuccess === '1';

    // Release the temporary session created by this admin check
    const sessionToken = json.session_token ?? json.data?.session_token ?? null;
    if (success && sessionToken) {
      const disconnectForm = new URLSearchParams({
        action: 'disconnect',
        identifier: CRYPTORIC_AUTH.identifier,
        secret: CRYPTORIC_AUTH.secret,
        session_token: String(sessionToken)
      });
      fetch(CRYPTORIC_AUTH.apiBaseURL, {
        method: 'POST',
        headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
        body: disconnectForm.toString()
      }).catch(() => {});
    }

    let expiresRaw =
      json.expires ??
      json.expiry ??
      json.expires_at ??
      json.expires_timestamp ??
      json.data?.expires_timestamp ??
      json.data?.expires_at ??
      json.license?.expires_at ??
      json.info?.subscriptions?.[0]?.expiry ??
      null;
    if (expiresRaw === false) expiresRaw = null;
    const expiresAt = parseExpiration(expiresRaw);

    const state = await loadState();
    state.trackedKeys[trimmed] = {
      key: trimmed,
      expiresAt,
      hwid: hwid !== 'ADMIN-PANEL-CHECK' ? hwid : (state.trackedKeys[trimmed]?.hwid || 'Checked via Panel'),
      iosVersion: state.trackedKeys[trimmed]?.iosVersion || '',
      device: state.trackedKeys[trimmed]?.device || '',
      status: success ? 'active' : 'invalid',
      message: json.message || (success ? 'Valid' : 'Invalid / Expired'),
      lastSeen: new Date().toISOString()
    };
    await saveState(state);

    res.json({ ok: true, keyInfo: state.trackedKeys[trimmed] });
  } catch (err) {
    res.status(502).json({ error: `CryptoricAuth check failed: ${err.message}` });
  }
});

app.delete('/api/admin/keys/:key', requireAdmin, async (req, res) => {
  const state = await loadState();
  delete state.trackedKeys[req.params.key];
  await saveState(state);
  res.json({ ok: true });
});

if (require.main === module) {
  app.listen(PORT, () => {
    console.log(`Cryptoric Control Panel running on http://localhost:${PORT}`);
  });
}

module.exports = app;
