const DEFAULT_PATHS = {
  normal: 'Documents/contentcache/Optional/ios/optionalavatarres/gameassetbundles/avatar/assetindexer.dPZCmLmuumo4oaLW5H6oNbHz1EI~3D',
  max:    'Documents/contentcache/Compulsory/ios/gameassetbundles/avatar/assetindexer.JV5ox4JAgWmTes~2BQunuAmJqR5S8~3D',
  india:  'Documents/contentcache/Compulsory/ios/gameassetbundles/avatar/assetindexer.dPZCmLmuumo4oaLW5H6oNbHz1EI~3D'
};

let adminToken = sessionStorage.getItem('cryptoric_admin_token') || '';
let currentConfig = null;
let currentKeys = [];
let currentFilter = 'all';
let searchQuery = '';

const loginScreen = document.getElementById('login-screen');
const dashboard = document.getElementById('dashboard');
const loginForm = document.getElementById('login-form');
const loginError = document.getElementById('login-error');

function showToast(msg, type = 'ok') {
  const container = document.getElementById('toast-container');
  const el = document.createElement('div');
  el.className = `toast ${type}`;
  el.textContent = msg;
  container.appendChild(el);
  setTimeout(() => el.remove(), 3200);
}

function apiHeaders(extra = {}) {
  return { Authorization: `Bearer ${adminToken}`, ...extra };
}

function handleUnauthorized(res) {
  if (res.status === 401) {
    sessionStorage.removeItem('cryptoric_admin_token');
    adminToken = '';
    dashboard.classList.add('hidden');
    loginScreen.classList.remove('hidden');
    return true;
  }
  return false;
}

loginForm.addEventListener('submit', async (e) => {
  e.preventDefault();
  loginError.textContent = '';
  const pw = document.getElementById('admin-password').value;
  const res = await fetch('/api/admin/login', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ password: pw })
  });
  const data = await res.json().catch(() => ({}));
  if (res.ok && data.token) {
    adminToken = data.token;
    sessionStorage.setItem('cryptoric_admin_token', adminToken);
    loginScreen.classList.add('hidden');
    dashboard.classList.remove('hidden');
    document.getElementById('storage-badge').textContent = `STORAGE: ${(data.storage || 'local').toUpperCase()}`;
    await loadAll();
  } else {
    loginError.textContent = data.error || 'Incorrect admin password';
  }
});

document.getElementById('logout-btn').addEventListener('click', () => {
  sessionStorage.removeItem('cryptoric_admin_token');
  adminToken = '';
  dashboard.classList.add('hidden');
  loginScreen.classList.remove('hidden');
});

document.getElementById('refresh-btn').addEventListener('click', () => {
  loadAll().then(() => showToast('Refreshed'));
});

document.getElementById('up-mode').addEventListener('change', (e) => {
  document.getElementById('up-path').placeholder = DEFAULT_PATHS[e.target.value];
});
document.getElementById('up-path').placeholder = DEFAULT_PATHS.normal;

document.getElementById('patch-search').addEventListener('input', (e) => {
  searchQuery = e.target.value.trim().toLowerCase();
  renderPatches();
});

document.querySelectorAll('.pill').forEach((btn) => {
  btn.addEventListener('click', () => {
    document.querySelectorAll('.pill').forEach((b) => b.classList.remove('active'));
    btn.classList.add('active');
    currentFilter = btn.dataset.filter;
    renderPatches();
  });
});

async function loadAll() {
  const [cfgRes, keysRes, healthRes] = await Promise.all([
    fetch('/api/config'),
    fetch('/api/admin/keys', { headers: apiHeaders() }),
    fetch('/api/health')
  ]);
  if (handleUnauthorized(keysRes)) return;
  currentConfig = await cfgRes.json();
  if (keysRes.ok) {
    const kd = await keysRes.json();
    currentKeys = kd.keys || [];
  }
  if (healthRes.ok) {
    const hd = await healthRes.json();
    const st = (hd.storage || 'local').toUpperCase();
    document.getElementById('storage-badge').textContent = `STORAGE: ${st}`;
    document.getElementById('ephemeral-banner').classList.toggle('hidden', hd.storage !== 'tmp-ephemeral');
  }
  renderStats();
  renderGameModes();
  renderPatches();
  renderKeys();
}

function renderStats() {
  const all = [...(currentConfig.patches || []), ...(currentConfig.remotePatches || [])];
  const safeCount = all.filter((p) => !p.locked && p.safety === 'safe').length;
  const riskCount = all.filter((p) => p.locked || p.safety !== 'safe').length;
  document.getElementById('stat-total').textContent = all.length;
  document.getElementById('stat-safe').textContent = safeCount;
  document.getElementById('stat-risk').textContent = riskCount;
  document.getElementById('stat-keys').textContent = currentKeys.length;
}

function renderGameModes() {
  const grid = document.getElementById('game-modes-grid');
  grid.innerHTML = '';
  const labels = { normal: 'FF NORMAL', india: 'FF INDIA', max: 'FF MAX' };

  Object.entries(currentConfig.gameModes).forEach(([mode, info]) => {
    const card = document.createElement('div');
    card.className = 'mode-card';
    card.innerHTML = `
      <div class="mode-top">
        <span class="mode-title">${labels[mode] || mode.toUpperCase()}</span>
        <span class="badge ${info.locked ? 'locked' : 'safe'}">${info.locked ? 'LOCKED' : 'UNLOCKED'}</span>
      </div>
      <input type="text" value="${escapeHtml(info.notice || '')}" placeholder="Section notice..." data-mode-notice="${mode}" />
      <div class="patch-actions">
        <button class="btn small ${info.locked ? 'primary' : 'danger-outline'}" data-toggle-mode="${mode}">
          ${info.locked ? 'Unlock Section' : 'Lock Section'}
        </button>
        <button class="btn small ghost" data-save-mode="${mode}">Save Notice</button>
      </div>
    `;
    grid.appendChild(card);
  });

  grid.querySelectorAll('[data-toggle-mode]').forEach((btn) => {
    btn.addEventListener('click', async () => {
      const mode = btn.dataset.toggleMode;
      const locked = !currentConfig.gameModes[mode].locked;
      btn.disabled = true;
      const res = await fetch(`/api/admin/game-mode/${mode}`, {
        method: 'PUT',
        headers: apiHeaders({ 'Content-Type': 'application/json' }),
        body: JSON.stringify({ locked })
      });
      btn.disabled = false;
      if (handleUnauthorized(res)) return;
      const data = await res.json();
      if (data.gameMode) currentConfig.gameModes[mode] = data.gameMode;
      showToast(`${mode.toUpperCase()} ${locked ? 'locked' : 'unlocked'}`);
      renderStats();
      renderGameModes();
    });
  });

  grid.querySelectorAll('[data-save-mode]').forEach((btn) => {
    btn.addEventListener('click', async () => {
      const mode = btn.dataset.saveMode;
      const notice = grid.querySelector(`[data-mode-notice="${mode}"]`).value;
      btn.disabled = true;
      const res = await fetch(`/api/admin/game-mode/${mode}`, {
        method: 'PUT',
        headers: apiHeaders({ 'Content-Type': 'application/json' }),
        body: JSON.stringify({ notice })
      });
      btn.disabled = false;
      if (handleUnauthorized(res)) return;
      const data = await res.json();
      if (data.gameMode) currentConfig.gameModes[mode] = data.gameMode;
      showToast('Section notice saved');
      renderGameModes();
    });
  });
}

function renderPatches() {
  const list = document.getElementById('patches-list');
  list.innerHTML = '';

  const builtIn = (currentConfig.patches || []).map((p) => ({ ...p, isRemote: false }));
  const remote = (currentConfig.remotePatches || []).map((p) => ({ ...p, isRemote: true }));
  const all = [...builtIn, ...remote].filter((p) => {
    if (currentFilter === 'remote' && !p.isRemote) return false;
    if (currentFilter !== 'all' && currentFilter !== 'remote' && p.gameMode !== currentFilter) return false;
    if (searchQuery && !p.title.toLowerCase().includes(searchQuery) && !p.gameMode.toLowerCase().includes(searchQuery)) return false;
    return true;
  });

  all.forEach((p) => {
    const row = document.createElement('div');
    row.className = 'patch-row';
    const endpoint = p.isRemote ? `/api/admin/remote-patch/${p.id}` : `/api/admin/patch/${encodeURIComponent(p.id)}`;

    row.innerHTML = `
      <div class="patch-meta">
        <div class="patch-name">
          <span>${escapeHtml(p.title)}</span>
          <span class="badge ${p.safety}">${p.safety === 'banned' ? 'BAN / PATCHED' : p.safety.toUpperCase()}</span>
          ${p.isRemote ? '<span class="badge remote">REMOTE</span>' : ''}
          ${p.locked ? '<span class="badge locked">LOCKED</span>' : ''}
        </div>
        <span class="muted small">${p.gameMode.toUpperCase()} ${p.isRemote ? `• ${escapeHtml(p.targetFilename)}` : ''}</span>
      </div>
      <select data-safety>
        <option value="safe" ${p.safety === 'safe' ? 'selected' : ''}>SAFE</option>
        <option value="risky" ${p.safety === 'risky' ? 'selected' : ''}>RISKY</option>
        <option value="banned" ${p.safety === 'banned' ? 'selected' : ''}>BAN / PATCHED</option>
      </select>
      <input type="text" value="${escapeHtml(p.notice || '')}" placeholder="Safety note..." data-notice />
      <div class="patch-actions">
        <button class="btn small ${p.locked ? 'primary' : 'danger-outline'}" data-lock>
          ${p.locked ? 'Unlock' : 'Lock'}
        </button>
        <button class="btn small ghost" data-save>Save</button>
        ${p.isRemote ? '<button class="btn small danger-outline" data-delete>Delete</button>' : ''}
      </div>
    `;

    function applyLocalPatchUpdate(updated) {
      if (p.isRemote) {
        const idx = currentConfig.remotePatches.findIndex((x) => x.id === p.id);
        if (idx !== -1) currentConfig.remotePatches[idx] = { ...currentConfig.remotePatches[idx], ...updated };
      } else {
        const idx = currentConfig.patches.findIndex((x) => x.id === p.id);
        if (idx !== -1) currentConfig.patches[idx] = { ...currentConfig.patches[idx], ...updated };
      }
      renderStats();
      renderPatches();
    }

    row.querySelector('[data-lock]').addEventListener('click', async () => {
      const nextLocked = !p.locked;
      applyLocalPatchUpdate({ locked: nextLocked });
      const res = await fetch(endpoint, {
        method: 'PUT',
        headers: apiHeaders({ 'Content-Type': 'application/json' }),
        body: JSON.stringify({ locked: nextLocked })
      });
      if (handleUnauthorized(res)) return;
      if (!res.ok) {
        applyLocalPatchUpdate({ locked: p.locked });
        showToast('Failed to update lock', 'error');
        return;
      }
      showToast(`${p.title} ${nextLocked ? 'locked' : 'unlocked'}`);
    });

    row.querySelector('[data-safety]').addEventListener('change', async (e) => {
      const safety = e.target.value;
      const prevSafety = p.safety;
      applyLocalPatchUpdate({ safety });
      const res = await fetch(endpoint, {
        method: 'PUT',
        headers: apiHeaders({ 'Content-Type': 'application/json' }),
        body: JSON.stringify({ safety })
      });
      if (handleUnauthorized(res)) return;
      if (!res.ok) {
        applyLocalPatchUpdate({ safety: prevSafety });
        showToast('Failed to update safety', 'error');
        return;
      }
      showToast(`${p.title}: ${safety.toUpperCase()}`);
    });

    row.querySelector('[data-save]').addEventListener('click', async () => {
      const safety = row.querySelector('[data-safety]').value;
      const notice = row.querySelector('[data-notice]').value;
      applyLocalPatchUpdate({ safety, notice });
      const res = await fetch(endpoint, {
        method: 'PUT',
        headers: apiHeaders({ 'Content-Type': 'application/json' }),
        body: JSON.stringify({ safety, notice })
      });
      if (handleUnauthorized(res)) return;
      if (!res.ok) {
        showToast('Failed to save', 'error');
        return;
      }
      showToast(`Saved ${p.title}`);
    });

    if (p.isRemote) {
      row.querySelector('[data-delete]').addEventListener('click', async (e) => {
        e.target.disabled = true;
        const res = await fetch(endpoint, { method: 'DELETE', headers: apiHeaders() });
        if (handleUnauthorized(res)) return;
        currentConfig.remotePatches = currentConfig.remotePatches.filter((x) => x.id !== p.id);
        showToast(`Deleted ${p.title}`);
        renderStats();
        renderPatches();
      });
    }

    list.appendChild(row);
  });
}

document.getElementById('upload-form').addEventListener('submit', async (e) => {
  e.preventDefault();
  const fd = new FormData();
  fd.append('gameMode', document.getElementById('up-mode').value);
  fd.append('title', document.getElementById('up-title').value);
  fd.append('safety', document.getElementById('up-safety').value);
  fd.append('notice', document.getElementById('up-notice').value);
  fd.append('targetRelativePath', document.getElementById('up-path').value);
  fd.append('hasAntenna', document.getElementById('up-antenna').checked ? 'true' : 'false');
  fd.append('file', document.getElementById('up-file').files[0]);

  const res = await fetch('/api/admin/remote-patch', {
    method: 'POST',
    headers: apiHeaders(),
    body: fd
  });
  if (handleUnauthorized(res)) return;

  if (res.ok) {
    showToast('Uploaded & pushed live!');
    e.target.reset();
    await loadAll();
  } else {
    const err = await res.json().catch(() => ({}));
    showToast(`Upload failed: ${err.error || res.status}`, 'error');
  }
});

document.getElementById('key-check-form').addEventListener('submit', async (e) => {
  e.preventDefault();
  const key = document.getElementById('check-key-input').value.trim();
  const res = await fetch('/api/admin/keys/verify', {
    method: 'POST',
    headers: apiHeaders({ 'Content-Type': 'application/json' }),
    body: JSON.stringify({ key })
  });
  if (handleUnauthorized(res)) return;
  const data = await res.json();
  if (res.ok) {
    showToast(`${key}: ${data.keyInfo.status.toUpperCase()}`);
    document.getElementById('check-key-input').value = '';
    await loadAll();
  } else {
    showToast(data.error || 'Verification failed', 'error');
  }
});

function formatRemaining(expiresAt) {
  if (!expiresAt) return { text: 'Lifetime / No Expiry', expired: false };
  const diff = Math.floor((new Date(expiresAt).getTime() - Date.now()) / 1000);
  if (diff <= 0) return { text: 'Expired', expired: true };
  const days = Math.floor(diff / 86400);
  const hours = Math.floor((diff % 86400) / 3600);
  const mins = Math.floor((diff % 3600) / 60);
  const secs = diff % 60;
  return { text: `${days}day ${hours}hr ${mins}min ${secs}sec left`, expired: false };
}

function renderKeys() {
  const tbody = document.getElementById('keys-tbody');
  tbody.innerHTML = '';
  currentKeys.forEach((k) => {
    const rem = formatRemaining(k.expiresAt);
    const tr = document.createElement('tr');
    tr.innerHTML = `
      <td><code>${escapeHtml(k.key)}</code></td>
      <td><span class="badge ${k.status === 'active' && !rem.expired ? 'safe' : 'banned'}">${rem.expired ? 'EXPIRED' : k.status.toUpperCase()}</span></td>
      <td><span class="countdown ${rem.expired ? 'expired' : ''}" data-exp="${k.expiresAt || ''}">${rem.text}</span></td>
      <td class="muted small">${k.expiresAt ? new Date(k.expiresAt).toLocaleString() : '—'}</td>
      <td class="muted small">${escapeHtml(k.device || '')} ${escapeHtml(k.hwid || '')}</td>
      <td class="muted small">${k.lastSeen ? new Date(k.lastSeen).toLocaleString() : '—'}</td>
      <td><button class="btn small danger-outline" data-del-key="${escapeHtml(k.key)}">Remove</button></td>
    `;
    tr.querySelector('[data-del-key]').addEventListener('click', async () => {
      const res = await fetch(`/api/admin/keys/${encodeURIComponent(k.key)}`, {
        method: 'DELETE',
        headers: apiHeaders()
      });
      if (handleUnauthorized(res)) return;
      showToast('Key removed');
      await loadAll();
    });
    tbody.appendChild(tr);
  });
}

setInterval(() => {
  document.querySelectorAll('.countdown').forEach((el) => {
    const exp = el.dataset.exp;
    if (!exp) return;
    const rem = formatRemaining(exp);
    el.textContent = rem.text;
    el.classList.toggle('expired', rem.expired);
  });
}, 1000);

function escapeHtml(str) {
  return String(str).replace(/[&<>"']/g, (m) => ({
    '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'
  }[m]));
}

if (adminToken) {
  loadAll().then(() => {
    if (adminToken) {
      loginScreen.classList.add('hidden');
      dashboard.classList.remove('hidden');
    }
  });
}
