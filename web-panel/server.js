const express = require('express');
const cors = require('cors');
const multer = require('multer');
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

const app = express();
const PORT = process.env.PORT || 3000;
const ADMIN_PASSWORD = process.env.ADMIN_PASSWORD || 'arman@cryptoric';

// CryptoricAuth (KeyAuth) Config — matches LicenseManager.swift
const CRYPTORIC_AUTH = {
  apiBaseURL: 'https://cryptoricauth.alwaysdata.net/api.php',
  ownerID: '47',
  appName: 'ios external',
  appSecret: 'd31644ba37ed77b7793504f77106f220e9c4b01440781988a202d10275a60105',
  appVersion: '1.0'
};

const DATA_DIR = path.join(__dirname, 'data');
const UPLOADS_DIR = path.join(__dirname, 'uploads');
const DB_PATH = path.join(DATA_DIR, 'config.json');

fs.mkdirSync(DATA_DIR, { recursive: true });
fs.mkdirSync(UPLOADS_DIR, { recursive: true });

function defaultState() {
  return {
    updatedAt: new Date().toISOString(),
    gameModes: {
      normal: { locked: false, notice: '' },
      india:  { locked: true,  notice: 'Coming Soon' },
      max:    { locked: false, notice: '' }
    },
    patches: {
      // FF Normal
      'normal:head':  { id: 'normal:head',  gameMode: 'normal', title: 'Aim Head',          locked: false, safety: 'safe', notice: '' },
      'normal:heada': { id: 'normal:heada', gameMode: 'normal', title: 'Aim Head + Antena', locked: false, safety: 'safe', notice: '' },
      'normal:neck':  { id: 'normal:neck',  gameMode: 'normal', title: 'Aim Neck',          locked: false, safety: 'safe', notice: '' },
      'normal:necka': { id: 'normal:necka', gameMode: 'normal', title: 'Aim Neck + Antena', locked: false, safety: 'safe', notice: '' },
      'normal:drag':  { id: 'normal:drag',  gameMode: 'normal', title: 'Aim Drag',          locked: false, safety: 'safe', notice: '' },
      'normal:draga': { id: 'normal:draga', gameMode: 'normal', title: 'Aim Drag + Antena', locked: false, safety: 'safe', notice: '' },
      'normal:body':  { id: 'normal:body',  gameMode: 'normal', title: 'Aim Body',          locked: false, safety: 'safe', notice: '' },
      'normal:bodya': { id: 'normal:bodya', gameMode: 'normal', title: 'Aim Body + Antena', locked: false, safety: 'safe', notice: '' },
      // FF MAX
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

function loadState() {
  try {
    if (fs.existsSync(DB_PATH)) {
      const parsed = JSON.parse(fs.readFileSync(DB_PATH, 'utf8'));
      const def = defaultState();
      return {
        updatedAt: parsed.updatedAt || def.updatedAt,
        gameModes: { ...def.gameModes, ...(parsed.gameModes || {}) },
        patches: { ...def.patches, ...(parsed.patches || {}) },
        remotePatches: Array.isArray(parsed.remotePatches) ? parsed.remotePatches : [],
        trackedKeys: parsed.trackedKeys || {}
      };
    }
  } catch (err) {
    console.error('Failed to load state, using default:', err);
  }
  const s = defaultState();
  saveState(s);
  return s;
}

function saveState(state) {
  state.updatedAt = new Date().toISOString();
  fs.writeFileSync(DB_PATH, JSON.stringify(state, null, 2), 'utf8');
}

const upload = multer({
  storage: multer.diskStorage({
    destination: (req, file, cb) => cb(null, UPLOADS_DIR),
    filename: (req, file, cb) => {
      const id = crypto.randomUUID();
      cb(null, `${id}.bin`);
    }
  }),
  limits: { fileSize: 25 * 1024 * 1024 }
});

app.use(cors());
app.use(express.json({ limit: '2mb' }));
app.use(express.static(path.join(__dirname, 'public')));

function requireAdmin(req, res, next) {
  const pw = req.headers['x-admin-password'] || req.query.password;
  if (pw !== ADMIN_PASSWORD) {
    return res.status(401).json({ error: 'Unauthorized: invalid admin password' });
  }
  next();
}

function parseExpiration(expStr) {
  if (!expStr) return null;
  const clean = String(expStr).trim();
  if (!clean || clean === '0' || clean.toLowerCase() === 'false' || clean.toLowerCase() === 'lifetime') {
    return null;
  }
  const num = Number(clean);
  if (!Number.isNaN(num) && num > 0) {
    return new Date(num * 1000).toISOString();
  }
  const parsed = Date.parse(clean.replace(' ', 'T') + (clean.includes('T') || clean.includes('Z') ? '' : 'Z'));
  if (!Number.isNaN(parsed)) {
    return new Date(parsed).toISOString();
  }
  return null;
}

// MARK: - Public API (Consumed by iOS IPA)

app.get('/api/config', (req, res) => {
  const state = loadState();
  const baseUrl = `${req.protocol}://${req.get('host')}`;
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

app.get('/api/files/:id', (req, res) => {
  const state = loadState();
  const patch = state.remotePatches.find((p) => p.id === req.params.id);
  if (!patch) {
    return res.status(404).json({ error: 'Patch file not found' });
  }
  const filePath = path.join(UPLOADS_DIR, patch.storedFilename);
  if (!fs.existsSync(filePath)) {
    return res.status(404).json({ error: 'Stored file missing on disk' });
  }
  res.setHeader('Content-Disposition', `attachment; filename="${patch.targetFilename}"`);
  res.sendFile(filePath);
});

app.post('/api/key/heartbeat', (req, res) => {
  const { key, expiresAt, hwid, iosVersion, device } = req.body || {};
  if (!key || typeof key !== 'string') {
    return res.status(400).json({ error: 'Missing key' });
  }
  const trimmed = key.trim();
  const state = loadState();
  state.trackedKeys[trimmed] = {
    key: trimmed,
    expiresAt: expiresAt || state.trackedKeys[trimmed]?.expiresAt || null,
    hwid: hwid || state.trackedKeys[trimmed]?.hwid || '',
    iosVersion: iosVersion || state.trackedKeys[trimmed]?.iosVersion || '',
    device: device || state.trackedKeys[trimmed]?.device || '',
    status: 'active',
    lastSeen: new Date().toISOString()
  };
  saveState(state);
  res.json({ ok: true });
});

// MARK: - Admin API

app.post('/api/admin/login', (req, res) => {
  const { password } = req.body || {};
  if (password === ADMIN_PASSWORD) {
    return res.json({ ok: true });
  }
  res.status(401).json({ error: 'Invalid password' });
});

app.put('/api/admin/game-mode/:mode', requireAdmin, (req, res) => {
  const mode = req.params.mode;
  const state = loadState();
  if (!state.gameModes[mode]) {
    return res.status(404).json({ error: 'Unknown game mode' });
  }
  const { locked, notice } = req.body || {};
  if (typeof locked === 'boolean') state.gameModes[mode].locked = locked;
  if (typeof notice === 'string') state.gameModes[mode].notice = notice;
  saveState(state);
  res.json({ ok: true, gameMode: state.gameModes[mode] });
});

app.put('/api/admin/patch/:id', requireAdmin, (req, res) => {
  const id = req.params.id;
  const state = loadState();
  const patch = state.patches[id];
  if (!patch) {
    return res.status(404).json({ error: 'Patch not found' });
  }
  const { locked, safety, notice } = req.body || {};
  if (typeof locked === 'boolean') patch.locked = locked;
  if (['safe', 'risky', 'banned'].includes(safety)) patch.safety = safety;
  if (typeof notice === 'string') patch.notice = notice;
  saveState(state);
  res.json({ ok: true, patch });
});

app.post('/api/admin/remote-patch', requireAdmin, upload.single('file'), (req, res) => {
  if (!req.file) {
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

  if (!title || !['normal', 'max', 'india'].includes(gameMode)) {
    fs.unlinkSync(req.file.path);
    return res.status(400).json({ error: 'Invalid title or gameMode' });
  }

  const defaultPaths = {
    normal: 'Documents/contentcache/Optional/ios/optionalavatarres/gameassetbundles/avatar/assetindexer.dPZCmLmuumo4oaLW5H6oNbHz1EI~3D',
    max:    'Documents/contentcache/Compulsory/ios/gameassetbundles/avatar/assetindexer.JV5ox4JAgWmTes~2BQunuAmJqR5S8~3D',
    india:  'Documents/contentcache/Compulsory/ios/gameassetbundles/avatar/assetindexer.dPZCmLmuumo4oaLW5H6oNbHz1EI~3D'
  };

  const resolvedPath = (targetRelativePath && targetRelativePath.trim()) || defaultPaths[gameMode];
  const targetFilename = path.basename(resolvedPath);
  const id = crypto.randomUUID();

  const state = loadState();
  const entry = {
    id,
    gameMode,
    title: title.trim(),
    targetRelativePath: resolvedPath,
    targetFilename,
    storedFilename: req.file.filename,
    originalFilename: req.file.originalname,
    byteCount: req.file.size,
    locked: false,
    safety: ['safe', 'risky', 'banned'].includes(safety) ? safety : 'safe',
    hasAntenna: hasAntenna === 'true' || hasAntenna === true,
    iconName: iconName || 'bolt.fill',
    notice: notice || '',
    createdAt: new Date().toISOString()
  };

  state.remotePatches.push(entry);
  saveState(state);
  res.json({ ok: true, remotePatch: entry });
});

app.put('/api/admin/remote-patch/:id', requireAdmin, (req, res) => {
  const state = loadState();
  const patch = state.remotePatches.find((p) => p.id === req.params.id);
  if (!patch) {
    return res.status(404).json({ error: 'Remote patch not found' });
  }
  const { locked, safety, notice, title } = req.body || {};
  if (typeof locked === 'boolean') patch.locked = locked;
  if (['safe', 'risky', 'banned'].includes(safety)) patch.safety = safety;
  if (typeof notice === 'string') patch.notice = notice;
  if (typeof title === 'string' && title.trim()) patch.title = title.trim();
  saveState(state);
  res.json({ ok: true, remotePatch: patch });
});

app.delete('/api/admin/remote-patch/:id', requireAdmin, (req, res) => {
  const state = loadState();
  const idx = state.remotePatches.findIndex((p) => p.id === req.params.id);
  if (idx === -1) {
    return res.status(404).json({ error: 'Remote patch not found' });
  }
  const [removed] = state.remotePatches.splice(idx, 1);
  const filePath = path.join(UPLOADS_DIR, removed.storedFilename);
  if (fs.existsSync(filePath)) {
    fs.unlinkSync(filePath);
  }
  saveState(state);
  res.json({ ok: true });
});

app.get('/api/admin/keys', requireAdmin, (req, res) => {
  const state = loadState();
  const list = Object.values(state.trackedKeys).sort((a, b) =>
    (b.lastSeen || '').localeCompare(a.lastSeen || '')
  );
  res.json({ keys: list });
});

app.post('/api/admin/keys/verify', requireAdmin, async (req, res) => {
  const { key, hwid = 'ADMIN-PANEL-CHECK' } = req.body || {};
  if (!key || !key.trim()) {
    return res.status(400).json({ error: 'Key is required' });
  }
  const trimmed = key.trim();
  try {
    const url = new URL(CRYPTORIC_AUTH.apiBaseURL);
    url.searchParams.set('action', 'verify');
    url.searchParams.set('key', trimmed);
    url.searchParams.set('hwid', hwid);
    url.searchParams.set('ownerid', CRYPTORIC_AUTH.ownerID);
    url.searchParams.set('name', CRYPTORIC_AUTH.appName);
    url.searchParams.set('secret', CRYPTORIC_AUTH.appSecret);
    url.searchParams.set('version', CRYPTORIC_AUTH.appVersion);

    const resp = await fetch(url.toString(), {
      headers: { 'User-Agent': 'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)' }
    });
    const raw = await resp.text();
    const first = raw.indexOf('{');
    const last = raw.lastIndexOf('}');
    const json = first !== -1 && last !== -1 ? JSON.parse(raw.slice(first, last + 1)) : {};

    const success = json.success === true || json.success === 1 || json.success === 'true' || json.success === '1';
    const expiresRaw = json.expires || json.expiry || json.info?.subscriptions?.[0]?.expiry || null;
    const expiresAt = parseExpiration(expiresRaw);

    const state = loadState();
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
    saveState(state);

    res.json({ ok: true, keyInfo: state.trackedKeys[trimmed], raw: json });
  } catch (err) {
    res.status(502).json({ error: `CryptoricAuth check failed: ${err.message}` });
  }
});

app.delete('/api/admin/keys/:key', requireAdmin, (req, res) => {
  const state = loadState();
  delete state.trackedKeys[req.params.key];
  saveState(state);
  res.json({ ok: true });
});

app.listen(PORT, () => {
  console.log(`Cryptoric Control Panel running on http://localhost:${PORT}`);
});
