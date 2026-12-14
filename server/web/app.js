'use strict';

const textEncoder = new TextEncoder();
const textDecoder = new TextDecoder();

const PBKDF2_ITERATIONS = 210000;
const KEY_SIZE = 32;
const SALT_SIZE = 16;
const NONCE_SIZE = 12;
const TAG_SIZE = 16;
const CUSTOM = 'Custom';
const WEB_VERSION = '1.1.0';
const MAX_IMPORT_BYTES = 10 * 1024 * 1024;

const COMMON_PLATFORMS = [
  'OpenAI',
  'Anthropic',
  'Google (Gemini)',
  'Azure OpenAI',
  'AWS',
  'Mistral',
  'Groq',
  'Cohere',
  'Hugging Face',
  'DeepSeek',
  'Moonshot (Kimi)',
  'Zhipu (智谱)',
  'Qwen (通义)',
  'SiliconFlow',
  'Together AI',
  'OpenRouter',
  'Replicate',
  'GitHub',
  'GitLab',
  'ElevenLabs',
  'Stripe',
  'Cloudflare',
  'Vercel',
  'Notion'
];

const PLATFORM_SLUGS = {
  'OpenAI': 'openai',
  'Anthropic': 'anthropic',
  'Google (Gemini)': 'google',
  'Azure OpenAI': 'azure',
  'AWS': 'aws',
  'Mistral': 'mistral',
  'Groq': 'groq',
  'Cohere': 'cohere',
  'Hugging Face': 'huggingface',
  'DeepSeek': 'deepseek',
  'Moonshot (Kimi)': 'moonshot',
  'Zhipu (智谱)': 'zhipu',
  'Qwen (通义)': 'qwen',
  'SiliconFlow': 'siliconflow',
  'Together AI': 'together',
  'OpenRouter': 'openrouter',
  'Replicate': 'replicate',
  'GitHub': 'github',
  'GitLab': 'gitlab',
  'ElevenLabs': 'elevenlabs',
  'Stripe': 'stripe',
  'Cloudflare': 'cloudflare',
  'Vercel': 'vercel',
  'Notion': 'notion'
};

const AVAILABLE_ICONS = new Set([
  'anthropic', 'aws', 'azure', 'bark', 'cloudflare', 'comfygallery', 'deepseek',
  'discord', 'github', 'gitlab', 'google', 'huggingface', 'mistral', 'moonshot',
  'notion', 'openai', 'openrouter', 'qwen', 'stripe', 'vercel'
]);

const BRAND_SLUGS = new Set([
  'openai', 'anthropic', 'google', 'azure', 'aws', 'mistral', 'groq', 'cohere',
  'huggingface', 'deepseek', 'moonshot', 'zhipu', 'qwen', 'siliconflow',
  'together', 'openrouter', 'replicate', 'github', 'gitlab', 'elevenlabs',
  'stripe', 'cloudflare', 'vercel', 'notion', 'bark', 'comfygallery', 'discord'
]);

const RECENT_PLATFORMS_KEY = 'apiman.recentPlatforms';
const MAX_RECENT_PLATFORMS = 3;

const STORAGE = {
  vault: 'apiman.vault',
  token: 'apiman.token',
  remember: 'apiman.rememberToken'
};

let serverVersion = '';

const state = {
  token: '',
  vaultKey: null,
  kek: null,
  kekSalt: null,
  entries: [],
  items: [],
  undecryptable: 0,
  search: '',
  editingId: null,
  revealed: new Set()
};

const revealTimers = new Map();

const $ = (selector) => document.querySelector(selector);
const $$ = (selector) => Array.from(document.querySelectorAll(selector));

function toBase64(bytes) {
  let binary = '';
  for (let i = 0; i < bytes.length; i += 1) binary += String.fromCharCode(bytes[i]);
  return btoa(binary);
}

function fromBase64(value) {
  const binary = atob(value);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) bytes[i] = binary.charCodeAt(i);
  return bytes;
}

async function deriveKek(password, salt, iterations) {
  const material = await crypto.subtle.importKey(
    'raw',
    textEncoder.encode(password),
    'PBKDF2',
    false,
    ['deriveBits']
  );
  const bits = await crypto.subtle.deriveBits(
    { name: 'PBKDF2', salt, iterations, hash: 'SHA-256' },
    material,
    256
  );
  return new Uint8Array(bits);
}

async function aesKey(rawKey) {
  return crypto.subtle.importKey('raw', rawKey, 'AES-GCM', false, ['encrypt', 'decrypt']);
}

async function encryptBytes(plaintext, rawKey) {
  const nonce = crypto.getRandomValues(new Uint8Array(NONCE_SIZE));
  const key = await aesKey(rawKey);
  const sealed = new Uint8Array(await crypto.subtle.encrypt(
    { name: 'AES-GCM', iv: nonce, tagLength: TAG_SIZE * 8 },
    key,
    plaintext
  ));
  const combined = new Uint8Array(NONCE_SIZE + sealed.length);
  combined.set(nonce, 0);
  combined.set(sealed, NONCE_SIZE);
  return combined;
}

async function decryptBytes(combined, rawKey) {
  if (combined.length < NONCE_SIZE + TAG_SIZE) return null;
  try {
    const key = await aesKey(rawKey);
    const nonce = combined.slice(0, NONCE_SIZE);
    const sealed = combined.slice(NONCE_SIZE);
    const plaintext = await crypto.subtle.decrypt(
      { name: 'AES-GCM', iv: nonce, tagLength: TAG_SIZE * 8 },
      key,
      sealed
    );
    return new Uint8Array(plaintext);
  } catch {
    return null;
  }
}

async function encryptString(value, rawKey) {
  return toBase64(await encryptBytes(textEncoder.encode(value), rawKey));
}

async function decryptString(value, rawKey) {
  let combined;
  try {
    combined = fromBase64(value);
  } catch {
    return null;
  }
  const plaintext = await decryptBytes(combined, rawKey);
  return plaintext === null ? null : textDecoder.decode(plaintext);
}

function readVaultRecord() {
  try {
    const raw = localStorage.getItem(STORAGE.vault);
    return raw ? JSON.parse(raw) : null;
  } catch {
    return null;
  }
}

async function persistVault(vaultKey, kek, salt) {
  const wrapped = await encryptBytes(vaultKey, kek);
  localStorage.setItem(STORAGE.vault, JSON.stringify({
    v: 1,
    algo: 'PBKDF2-HMAC-SHA256',
    iterations: PBKDF2_ITERATIONS,
    salt: toBase64(salt),
    wrapped: toBase64(wrapped)
  }));
}

function loadToken() {
  const remembered = localStorage.getItem(STORAGE.remember) !== '0';
  return (remembered ? localStorage.getItem(STORAGE.token) : sessionStorage.getItem(STORAGE.token)) || '';
}

function persistToken(token, remember) {
  localStorage.setItem(STORAGE.remember, remember ? '1' : '0');
  localStorage.removeItem(STORAGE.token);
  sessionStorage.removeItem(STORAGE.token);
  if (token) (remember ? localStorage : sessionStorage).setItem(STORAGE.token, token);
}

function requireToken() {
  const token = $('#token').value.trim();
  if (!token) throw new Error('请填写 API Token');
  state.token = token;
  persistToken(token, $('#remember-token').checked);
}

function cryptoAvailable() {
  return Boolean(window.isSecureContext && globalThis.crypto && globalThis.crypto.subtle);
}

function ensureCrypto() {
  if (!cryptoAvailable()) {
    throw new Error('浏览器加密仅在 HTTPS 或 localhost 下可用，请通过 HTTPS 访问');
  }
}

function setAuthStatus(message, isError) {
  const element = $('#auth-status');
  element.textContent = message || '';
  element.classList.toggle('error', Boolean(isError));
}

function setDialogError(id, message) {
  $('#' + id).textContent = message || '';
}

let toastTimer = 0;
function toast(message, isError = false) {
  const element = $('#toast');
  element.textContent = message;
  element.classList.toggle('error', Boolean(isError));
  element.classList.add('show');
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => element.classList.remove('show'), 2800);
}

async function api(method, path, body) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 15000);
  try {
    const headers = { Authorization: 'Bearer ' + state.token };
    const init = { method, headers, signal: controller.signal };
    if (body !== undefined) {
      headers['Content-Type'] = 'application/json';
      init.body = JSON.stringify(body);
    }
    const response = await fetch(path, init);
    if (response.status === 204) return null;
    const text = await response.text();
    let data = null;
    if (text) {
      try {
        data = JSON.parse(text);
      } catch {
        data = null;
      }
    }
    if (!response.ok) {
      if (response.status === 401) throw new Error('鉴权失败，请检查 API Token');
      const detail = data && data.error ? data.error : 'HTTP ' + response.status;
      const error = new Error(detail);
      error.status = response.status;
      throw error;
    }
    return data;
  } catch (error) {
    if (error.name === 'AbortError') throw new Error('请求超时，请检查网络或服务器');
    if (error instanceof TypeError) throw new Error('无法连接服务器，请确认服务已启动且地址正确');
    throw error;
  } finally {
    clearTimeout(timer);
  }
}

function updateVersionLabels() {
  const text = 'Web v' + WEB_VERSION + (serverVersion ? ' · Server v' + serverVersion : '');
  const authVersion = $('#auth-version');
  const appVersion = $('#version-info');
  if (authVersion) authVersion.textContent = text;
  if (appVersion) appVersion.textContent = text;
}

async function loadServerVersion() {
  try {
    const response = await fetch('api/health', { headers: { Accept: 'application/json' } });
    if (!response.ok) return;
    const data = await response.json();
    if (data && typeof data.version === 'string') {
      serverVersion = data.version;
      updateVersionLabels();
    }
  } catch {
    // Version display is informational; connectivity errors are reported by
    // the normal test-connection and API paths.
  }
}

async function testConnection() {
  setAuthStatus('正在测试连接…', false);
  try {
    const response = await fetch('api/health', { headers: { Accept: 'application/json' } });
    if (!response.ok) throw new Error('HTTP ' + response.status);
    const data = await response.json();
    if (data && typeof data.version === 'string') {
      serverVersion = data.version;
      updateVersionLabels();
    }
    setAuthStatus('连接成功', false);
  } catch (error) {
    setAuthStatus('连接失败：' + error.message, true);
  }
}

function refreshAuthPanels() {
  const hasVault = readVaultRecord() !== null;
  $('#unlock-group').hidden = !hasVault;
  $('#setup-group').hidden = hasVault;
}

function showAuth() {
  $('#app-view').hidden = true;
  $('#auth-view').hidden = false;
  refreshAuthPanels();
}

function showApp() {
  $('#auth-view').hidden = true;
  $('#app-view').hidden = false;
}

async function handleUnlock(event) {
  event.preventDefault();
  setAuthStatus('解锁中…', false);
  try {
    ensureCrypto();
    requireToken();
    const record = readVaultRecord();
    if (!record) throw new Error('本机还没有保险箱记录');
    const password = $('#unlock-password').value;
    if (!password) throw new Error('请输入主密码');
    if (!Number.isInteger(record.iterations) || record.iterations < 1) {
      throw new Error('本机保险箱记录已损坏');
    }
    const salt = fromBase64(record.salt);
    const kek = await deriveKek(password, salt, record.iterations);
    const vaultKey = await decryptBytes(fromBase64(record.wrapped), kek);
    if (!vaultKey || vaultKey.length !== KEY_SIZE) throw new Error('主密码错误');
    state.vaultKey = vaultKey;
    state.kek = kek;
    state.kekSalt = salt;
    setAuthStatus('', false);
    await enterApp();
  } catch (error) {
    setAuthStatus(error.message, true);
  }
}

async function handleCreate(event) {
  event.preventDefault();
  setAuthStatus('正在创建保险箱…', false);
  try {
    ensureCrypto();
    requireToken();
    const password = $('#setup-password').value;
    const confirmation = $('#setup-confirm').value;
    if (password.length < 8) throw new Error('主密码至少 8 位');
    if (password !== confirmation) throw new Error('两次输入的主密码不一致');
    const salt = crypto.getRandomValues(new Uint8Array(SALT_SIZE));
    const kek = await deriveKek(password, salt, PBKDF2_ITERATIONS);
    const vaultKey = crypto.getRandomValues(new Uint8Array(KEY_SIZE));
    await persistVault(vaultKey, kek, salt);
    state.vaultKey = vaultKey;
    state.kek = kek;
    state.kekSalt = salt;
    let warning = '';
    try {
      await putVaultMetaFromKek(vaultKey, kek, salt);
    } catch (error) {
      warning = '跨平台同步上传失败：' + error.message;
    }
    setAuthStatus('', false);
    await enterApp();
    if (warning) toast(warning, true);
  } catch (error) {
    setAuthStatus(error.message, true);
  }
}

async function handleSyncFromServer(event) {
  event.preventDefault();
  setAuthStatus('正在从服务器同步…', false);
  try {
    ensureCrypto();
    requireToken();
    const password = $('#sync-password').value;
    if (password.length < 8) throw new Error('密码至少 8 位');
    const meta = await getVaultMeta();
    if (!meta) {
      throw new Error('服务器尚未启用跨平台同步，请先在已解锁的 macOS 客户端启用');
    }
    const unlocked = await unwrapVaultMeta(meta, password);
    const localSalt = crypto.getRandomValues(new Uint8Array(SALT_SIZE));
    const localKek = await deriveKek(password, localSalt, PBKDF2_ITERATIONS);
    await persistVault(unlocked.vaultKey, localKek, localSalt);
    state.vaultKey = unlocked.vaultKey;
    state.kek = localKek;
    state.kekSalt = localSalt;
    setAuthStatus('', false);
    await enterApp();
    toast('已从服务器同步并解锁');
  } catch (error) {
    setAuthStatus(error.message, true);
  }
}

async function handleRestore(event) {
  event.preventDefault();
  setAuthStatus('正在恢复…', false);
  try {
    ensureCrypto();
    requireToken();
    const file = $('#restore-file').files[0];
    if (!file) throw new Error('请选择备份文件');
    if (file.size > MAX_IMPORT_BYTES) throw new Error('备份文件过大');
    const backupPassword = $('#restore-password').value;
    const masterPassword = $('#restore-master').value;
    const confirmation = $('#restore-master-confirm').value;
    if (masterPassword.length < 8) throw new Error('本机主密码至少 8 位');
    if (masterPassword !== confirmation) throw new Error('两次输入的本机主密码不一致');
    const backup = JSON.parse(await file.text());
    const vaultKey = await unwrapBackup(backup, backupPassword);
    const salt = crypto.getRandomValues(new Uint8Array(SALT_SIZE));
    const kek = await deriveKek(masterPassword, salt, PBKDF2_ITERATIONS);
    await persistVault(vaultKey, kek, salt);
    state.vaultKey = vaultKey;
    state.kek = kek;
    state.kekSalt = salt;
    let message = '';
    try {
      await putVaultMetaFromKek(vaultKey, kek, salt);
    } catch (error) {
      message = '本地密钥已恢复，但同步上传失败：' + error.message;
    }
    try {
      const imported = await uploadMissingEntries(backup.entries);
      const uploadMessage = imported > 0 ? '已恢复并上传 ' + imported + ' 个条目' : '已恢复本机密钥';
      message = message ? message + '；' + uploadMessage : uploadMessage;
    } catch (error) {
      message = message ? message + '；上传条目失败：' + error.message : '本地密钥已恢复，但上传条目失败：' + error.message;
    }
    setAuthStatus('', false);
    await enterApp();
    if (message) toast(message);
  } catch (error) {
    setAuthStatus(error.message, true);
  }
}

async function enterApp() {
  showApp();
  await ensureServerSync();
  await reloadEntries();
}

async function reloadEntries() {
  try {
    const entries = await api('GET', 'api/keys');
    state.entries = Array.isArray(entries) ? entries : [];
    await recomputeItems();
    renderList();
  } catch (error) {
    toast(error.message, true);
  }
}

async function recomputeItems() {
  const items = [];
  let undecryptable = 0;
  for (const entry of state.entries) {
    const plaintext = await decryptString(entry.cipher, state.vaultKey);
    if (plaintext === null) undecryptable += 1;
    items.push(Object.assign({}, entry, { plaintext }));
  }
  state.items = items;
  state.undecryptable = undecryptable;
}

function isoSeconds(value) {
  const date = value ? new Date(value) : new Date();
  if (Number.isNaN(date.getTime())) {
    return new Date().toISOString().replace(/\.\d{3}Z$/, 'Z');
  }
  return date.toISOString().replace(/\.\d{3}Z$/, 'Z');
}

async function buildBackup(password) {
  const salt = crypto.getRandomValues(new Uint8Array(SALT_SIZE));
  const kek = await deriveKek(password, salt, PBKDF2_ITERATIONS);
  const wrapped = await encryptBytes(state.vaultKey, kek);
  const document = {
    app: 'APIMan',
    version: 1,
    exportedAt: isoSeconds(),
    kdf: {
      algo: 'PBKDF2-HMAC-SHA256',
      iterations: PBKDF2_ITERATIONS,
      salt: toBase64(salt)
    },
    wrappedVaultKey: toBase64(wrapped),
    entries: state.entries.map((entry) => ({
      id: entry.id,
      platform: entry.platform,
      label: entry.label || '',
      note: entry.note || '',
      cipher: entry.cipher,
      kind: entry.kind || 'secret',
      createdAt: isoSeconds(entry.createdAt),
      updatedAt: isoSeconds(entry.updatedAt)
    }))
  };
  return JSON.stringify(document, null, 2);
}

async function unwrapBackup(backup, password) {
  if (!backup || typeof backup !== 'object') throw new Error('备份文件格式不正确');
  if (backup.version !== 1) throw new Error('不支持的备份版本');
  if (!backup.kdf || backup.kdf.algo !== 'PBKDF2-HMAC-SHA256') {
    throw new Error('不支持的 KDF 算法');
  }
  const iterations = backup.kdf.iterations;
  if (!Number.isInteger(iterations) || iterations < 1 || iterations > 5000000) {
    throw new Error('备份文件的 KDF 参数不正确');
  }
  if (!backup.kdf.salt || !backup.wrappedVaultKey) throw new Error('备份文件缺少必要字段');
  if (!Array.isArray(backup.entries)) throw new Error('备份文件缺少条目列表');
  const salt = fromBase64(backup.kdf.salt);
  const kek = await deriveKek(password, salt, iterations);
  const vaultKey = await decryptBytes(fromBase64(backup.wrappedVaultKey), kek);
  if (!vaultKey || vaultKey.length !== KEY_SIZE) throw new Error('备份文件损坏，或密码不正确');
  return vaultKey;
}

async function getVaultMeta() {
  try {
    return await api('GET', 'api/vault');
  } catch (error) {
    if (error.status === 404) return null;
    throw error;
  }
}

async function putVaultMetaFromKek(vaultKey, kek, salt) {
  const wrapped = await encryptBytes(vaultKey, kek);
  await api('PUT', 'api/vault', {
    kdf: {
      algo: 'PBKDF2-HMAC-SHA256',
      iterations: PBKDF2_ITERATIONS,
      salt: toBase64(salt)
    },
    wrappedKey: toBase64(wrapped)
  });
}

async function unwrapVaultMeta(meta, password) {
  if (!meta || !meta.kdf || meta.kdf.algo !== 'PBKDF2-HMAC-SHA256') {
    throw new Error('服务器同步数据格式不正确');
  }
  const iterations = meta.kdf.iterations;
  if (!Number.isInteger(iterations) || iterations < 1 || iterations > 5000000) {
    throw new Error('服务器同步数据的 KDF 参数不正确');
  }
  if (!meta.kdf.salt || !meta.wrappedKey) throw new Error('服务器同步数据缺少字段');
  const salt = fromBase64(meta.kdf.salt);
  const kek = await deriveKek(password, salt, iterations);
  const vaultKey = await decryptBytes(fromBase64(meta.wrappedKey), kek);
  if (!vaultKey || vaultKey.length !== KEY_SIZE) {
    throw new Error('密码不正确，或服务器同步数据已损坏');
  }
  return { vaultKey, kek, salt };
}

async function ensureServerSync() {
  if (!state.vaultKey || !state.kek || !state.kekSalt) return;
  try {
    const meta = await getVaultMeta();
    if (meta) return;
    await putVaultMetaFromKek(state.vaultKey, state.kek, state.kekSalt);
    toast('已启用跨平台同步');
  } catch (error) {
    toast('无法启用跨平台同步：' + error.message, true);
  }
}

async function uploadMissingEntries(entries) {
  const existing = await api('GET', 'api/keys');
  const ids = new Set((Array.isArray(existing) ? existing : []).map((entry) => entry.id));
  let imported = 0;
  for (const entry of entries) {
    if (!entry || !entry.id || ids.has(entry.id)) continue;
    await api('POST', 'api/keys', {
      id: entry.id,
      platform: entry.platform,
      label: entry.label || '',
      note: entry.note || '',
      cipher: entry.cipher,
      kind: entry.kind || 'secret'
    });
    imported += 1;
  }
  return imported;
}

function maskKey(plaintext) {
  if (plaintext === null) return '无法解密';
  if (!plaintext) return '（空）';
  if (plaintext.length <= 8) return '••••••••';
  return plaintext.slice(0, 4) + '…' + plaintext.slice(-4);
}

const TONE_CLASSES = [
  'tone-0', 'tone-1', 'tone-2', 'tone-3',
  'tone-4', 'tone-5', 'tone-6', 'tone-7'
];

function brandClass(platform) {
  const slug = platformSlug(platform);
  if (BRAND_SLUGS.has(slug)) return 'brand-' + slug;
  let hash = 0;
  for (const character of platform) hash = (hash * 31 + character.codePointAt(0)) & 0xffff;
  return TONE_CLASSES[hash % TONE_CLASSES.length];
}

function avatarClass(platform) {
  return brandClass(platform);
}

function platformAvatar(platform, size) {
  const node = document.createElement('span');
  node.className = 'avatar ' + (size >= 28 ? 'avatar-md' : 'avatar-sm') + ' ' + avatarClass(platform);
  node.textContent = (platform.trim()[0] || '?').toUpperCase();
  node.setAttribute('aria-hidden', 'true');
  return node;
}

function platformSlug(platform) {
  const trimmed = platform.trim();
  if (PLATFORM_SLUGS[trimmed]) return PLATFORM_SLUGS[trimmed];
  return trimmed.toLowerCase().replace(/[^a-z0-9]/g, '');
}

function platformLogo(platform) {
  const slug = platformSlug(platform);
  if (AVAILABLE_ICONS.has(slug)) {
    const image = document.createElement('img');
    image.className = 'provider-logo';
    image.src = 'icons/' + slug + '.png';
    image.alt = '';
    image.loading = 'lazy';
    return image;
  }
  return platformAvatar(platform, 32);
}

function noteClass(platform) {
  return brandClass(platform);
}

function filteredItems() {
  // Provider management credentials are intentionally excluded from the
  // normal key list. They are managed from the macOS provider tab and must
  // never be copied through the routine key workflow.
  const visible = state.items.filter((item) => item.kind !== 'issuer');
  const query = state.search.trim().toLowerCase();
  if (!query) return visible;
  return visible.filter((item) => {
    const haystack = [item.platform, item.label || '', item.note || ''].join('\n').toLowerCase();
    return haystack.includes(query);
  });
}

function groupedItems(items) {
  const groups = new Map();
  for (const item of items) {
    if (!groups.has(item.platform)) groups.set(item.platform, []);
    groups.get(item.platform).push(item);
  }
  return Array.from(groups.entries())
    .sort((a, b) => a[0].localeCompare(b[0], 'zh-Hans-CN', { sensitivity: 'base' }))
    .map(([platform, list]) => ({
      platform,
      items: list.slice().sort((a, b) => (a.label || a.id).localeCompare(b.label || b.id))
    }));
}

function loadRecentPlatforms() {
  try {
    const parsed = JSON.parse(localStorage.getItem(RECENT_PLATFORMS_KEY) || '[]');
    if (!Array.isArray(parsed)) return [];
    return Array.from(new Set(parsed
      .filter((platform) => typeof platform === 'string')
      .map((platform) => platform.trim())
      .filter(Boolean)))
      .slice(0, MAX_RECENT_PLATFORMS);
  } catch {
    return [];
  }
}

function rememberPlatform(platform) {
  const name = platform.trim();
  if (!name) return;
  const recent = [name, ...loadRecentPlatforms().filter((item) => item !== name)]
    .slice(0, MAX_RECENT_PLATFORMS);
  try {
    localStorage.setItem(RECENT_PLATFORMS_KEY, JSON.stringify(recent));
  } catch {
    // 最近使用记录只是便利功能，存储不可用时不影响添加 key。
  }
}

function textButton(label, className, onClick) {
  const button = document.createElement('button');
  button.type = 'button';
  button.className = className;
  button.textContent = label;
  button.addEventListener('click', onClick);
  return button;
}

function noteEntry(item) {
  const entry = document.createElement('div');
  entry.className = 'note-entry';

  const top = document.createElement('div');
  top.className = 'entry-top';
  const label = document.createElement('span');
  label.className = 'entry-label';
  label.textContent = item.label || '默认 key';
  top.append(label);
  if (item.note) {
    const note = document.createElement('span');
    note.className = 'entry-note';
    note.textContent = item.note;
    top.append(note);
  }
  entry.append(top);

  const value = document.createElement('code');
  value.className = 'entry-value';
  const revealed = state.revealed.has(item.id);
  value.textContent = revealed ? (item.plaintext === null ? '无法解密' : item.plaintext) : maskKey(item.plaintext);
  entry.append(value);

  const actions = document.createElement('div');
  actions.className = 'entry-actions';
  actions.append(textButton(revealed ? '隐藏' : '显示', 'ghost small', () => toggleReveal(item.id)));
  actions.append(textButton('复制', 'ghost small', () => copyKey(item)));
  actions.append(textButton('编辑', 'ghost small', () => openKeyDialog(item)));
  actions.append(textButton('删除', 'danger small', () => deleteItem(item)));
  entry.append(actions);

  return entry;
}

function providerNote(group) {
  const note = document.createElement('section');
  note.className = 'provider-note ' + noteClass(group.platform);

  const head = document.createElement('header');
  head.className = 'note-head';
  head.append(platformLogo(group.platform));

  const title = document.createElement('div');
  title.className = 'note-title';
  const name = document.createElement('h2');
  name.textContent = group.platform;
  const count = document.createElement('span');
  count.textContent = group.items.length + ' 个 key';
  title.append(name, count);
  head.append(title);

  const add = textButton('+ 添加', 'ghost small note-add', () => openKeyDialog(null, group.platform));
  add.setAttribute('aria-label', '为 ' + group.platform + ' 添加 API Key');
  head.append(add);
  note.append(head);

  const entries = document.createElement('div');
  entries.className = 'note-entries';
  for (const item of group.items) entries.append(noteEntry(item));
  note.append(entries);

  return note;
}

function emptyState() {
  const wrapper = document.createElement('div');
  wrapper.className = 'empty';
  const title = document.createElement('strong');
  title.textContent = state.items.length === 0 ? '还没有 key' : '没有匹配的 key';
  const hint = document.createElement('p');
  hint.textContent = state.items.length === 0
    ? '点右上角「添加 key」保存第一个，或从备份恢复。'
    : '换个关键词试试。';
  wrapper.append(title, hint);
  return wrapper;
}

function renderList() {
  const list = $('#key-list');
  list.replaceChildren();

  const warning = $('#warning');
  warning.hidden = state.undecryptable === 0;
  $('#warning-count').textContent = String(state.undecryptable);

  const items = filteredItems();
  if (items.length === 0) {
    list.append(emptyState());
  } else {
    const grid = document.createElement('div');
    grid.className = 'provider-grid';
    for (const group of groupedItems(items)) grid.append(providerNote(group));
    list.append(grid);
  }

  const count = state.items.filter((item) => item.kind !== 'issuer').length;
  $('#key-count').textContent = count === 1 ? '1 个 key' : count + ' 个 key';
}

function toggleReveal(id) {
  if (state.revealed.has(id)) {
    state.revealed.delete(id);
    clearTimeout(revealTimers.get(id));
    revealTimers.delete(id);
    renderList();
    return;
  }
  state.revealed.add(id);
  renderList();
  clearTimeout(revealTimers.get(id));
  revealTimers.set(id, setTimeout(() => {
    state.revealed.delete(id);
    revealTimers.delete(id);
    renderList();
  }, 15000));
}

async function copyKey(item) {
  if (item.plaintext === null) {
    toast('该条目无法解密', true);
    return;
  }
  try {
    await navigator.clipboard.writeText(item.plaintext);
  } catch {
    const textarea = document.createElement('textarea');
    textarea.value = item.plaintext;
    textarea.className = 'clipboard-helper';
    document.body.append(textarea);
    textarea.select();
    document.execCommand('copy');
    textarea.remove();
  }
  toast('已复制到剪贴板');
}

async function deleteItem(item) {
  const name = item.label ? item.platform + '（' + item.label + '）' : item.platform;
  if (!confirm('删除 ' + name + ' 的 key？删除后无法恢复。')) return;
  try {
    await api('DELETE', 'api/keys/' + encodeURIComponent(item.id));
    state.entries = state.entries.filter((entry) => entry.id !== item.id);
    state.revealed.delete(item.id);
    await recomputeItems();
    renderList();
    toast('已删除');
  } catch (error) {
    toast(error.message, true);
  }
}

async function deleteUndecryptable() {
  const doomed = state.items.filter((item) => item.plaintext === null);
  if (doomed.length === 0) return;
  if (!confirm('删除 ' + doomed.length + ' 个无法解密的条目？删除后无法恢复。')) return;
  let deleted = 0;
  for (const item of doomed) {
    try {
      await api('DELETE', 'api/keys/' + encodeURIComponent(item.id));
      deleted += 1;
    } catch (error) {
      toast(error.message, true);
    }
  }
  await reloadEntries();
  toast('已删除 ' + deleted + ' 个条目');
}

function openKeyDialog(item, presetPlatform) {
  state.editingId = item ? item.id : null;
  $('#key-dialog-title').textContent = item ? '编辑 Key' : '添加 API Key';

  const recent = item ? [] : loadRecentPlatforms();
  const preset = !item && typeof presetPlatform === 'string' ? presetPlatform.trim() : '';
  const platforms = Array.from(new Set([
    ...COMMON_PLATFORMS,
    ...state.entries.map((entry) => entry.platform),
    ...recent,
    ...(preset ? [preset] : [])
  ])).sort((a, b) => a.localeCompare(b, 'en', { sensitivity: 'base' }));

  const select = $('#key-platform');
  select.replaceChildren();
  if (recent.length > 0) {
    const recentGroup = document.createElement('optgroup');
    recentGroup.label = '最近使用';
    for (const platform of recent) {
      const option = document.createElement('option');
      option.value = platform;
      option.textContent = platform;
      recentGroup.append(option);
    }
    select.append(recentGroup);

    const divider = document.createElement('option');
    divider.disabled = true;
    divider.value = '';
    divider.textContent = '────────────────';
    select.append(divider);
  }

  const allGroup = document.createElement('optgroup');
  allGroup.label = '全部平台（按首字母排序）';
  for (const platform of platforms) {
    const option = document.createElement('option');
    option.value = platform;
    option.textContent = platform;
    allGroup.append(option);
  }
  select.append(allGroup);

  const customOption = document.createElement('option');
  customOption.value = CUSTOM;
  customOption.textContent = '自定义名称…';
  select.append(customOption);

  const selected = item ? item.platform : (preset || recent[0] || 'OpenAI');
  const known = platforms.includes(selected);
  select.value = item ? (known ? item.platform : CUSTOM) : selected;
  $('#key-custom-platform').value = item && !known ? item.platform : '';
  $('#key-custom-wrap').hidden = select.value !== CUSTOM;
  $('#key-value').value = item && item.plaintext !== null ? item.plaintext : '';
  $('#key-value').type = 'password';
  $('#key-reveal').textContent = '显示';
  $('#key-label').value = item ? item.label : '';
  $('#key-note').value = item ? item.note : '';
  setDialogError('key-error', '');
  $('#key-submit').disabled = false;

  $('#key-dialog').showModal();
  setTimeout(() => (item ? $('#key-value') : $('#key-platform')).focus(), 0);
}

function selectedPlatform() {
  const select = $('#key-platform');
  if (select.value === CUSTOM) return $('#key-custom-platform').value.trim();
  return select.value;
}

async function saveKey(event) {
  event.preventDefault();
  const platform = selectedPlatform();
  const value = $('#key-value').value;
  const label = $('#key-label').value.trim();
  const note = $('#key-note').value;
  const editingId = state.editingId;

  setDialogError('key-error', '');
  if (!platform) {
    setDialogError('key-error', '请填写平台名称');
    return;
  }
  if (!value) {
    setDialogError('key-error', '请填写 API Key');
    return;
  }

  const submit = $('#key-submit');
  submit.disabled = true;
  try {
    ensureCrypto();
    const cipher = await encryptString(value, state.vaultKey);
    const payload = { platform, label, note, cipher };
    if (editingId) {
      await api('PUT', 'api/keys/' + encodeURIComponent(editingId), payload);
    } else {
      await api('POST', 'api/keys', payload);
    }
    if (!editingId) rememberPlatform(platform);
    $('#key-dialog').close();
    await reloadEntries();
    toast(editingId ? '已保存' : '已添加');
  } catch (error) {
    setDialogError('key-error', error.message);
  } finally {
    submit.disabled = false;
  }
}

function fileNameStamp() {
  const date = new Date();
  const pad = (value) => String(value).padStart(2, '0');
  return date.getFullYear() + pad(date.getMonth() + 1) + pad(date.getDate()) +
    '-' + pad(date.getHours()) + pad(date.getMinutes()) + pad(date.getSeconds());
}

function openExportDialog() {
  $('#export-password').value = '';
  $('#export-confirm').value = '';
  setDialogError('export-error', '');
  $('#export-dialog').showModal();
}

async function handleExport(event) {
  event.preventDefault();
  const password = $('#export-password').value;
  const confirmation = $('#export-confirm').value;
  setDialogError('export-error', '');
  if (password.length < 8) {
    setDialogError('export-error', '导出密码至少 8 位');
    return;
  }
  if (password !== confirmation) {
    setDialogError('export-error', '两次输入的密码不一致');
    return;
  }
  try {
    ensureCrypto();
    const json = await buildBackup(password);
    const blob = new Blob([json], { type: 'application/json' });
    const url = URL.createObjectURL(blob);
    const link = document.createElement('a');
    link.href = url;
    link.download = 'APIMan-vault-' + fileNameStamp() + '.json';
    document.body.append(link);
    link.click();
    link.remove();
    URL.revokeObjectURL(url);
    $('#export-dialog').close();
    toast('备份已导出');
  } catch (error) {
    setDialogError('export-error', error.message);
  }
}

function openImportDialog() {
  $('#import-file').value = '';
  $('#import-password').value = '';
  setDialogError('import-error', '');
  $('#import-dialog').showModal();
}

async function handleImport(event) {
  event.preventDefault();
  const file = $('#import-file').files[0];
  const password = $('#import-password').value;
  setDialogError('import-error', '');
  if (!file) {
    setDialogError('import-error', '请选择备份文件');
    return;
  }
  if (file.size > MAX_IMPORT_BYTES) {
    setDialogError('import-error', '备份文件过大');
    return;
  }
  if (!password) {
    setDialogError('import-error', '请输入备份密码');
    return;
  }
  if (!confirm('导入会用备份中的主密钥替换本机密钥，并上传备份中缺失的条目。继续？')) return;
  try {
    ensureCrypto();
    const backup = JSON.parse(await file.text());
    const vaultKey = await unwrapBackup(backup, password);
    await persistVault(vaultKey, state.kek, state.kekSalt);
    state.vaultKey = vaultKey;
    let syncWarning = '';
    try {
      await putVaultMetaFromKek(vaultKey, state.kek, state.kekSalt);
    } catch (error) {
      syncWarning = '；同步上传失败：' + error.message;
    }
    const imported = await uploadMissingEntries(backup.entries);
    $('#import-dialog').close();
    await reloadEntries();
    toast((imported > 0 ? '已导入 ' + imported + ' 个条目' : '服务器上已存在全部条目') + syncWarning);
  } catch (error) {
    setDialogError('import-error', error.message);
  }
}

function lockApp() {
  state.vaultKey = null;
  state.kek = null;
  state.kekSalt = null;
  state.entries = [];
  state.items = [];
  state.undecryptable = 0;
  state.search = '';
  state.editingId = null;
  state.revealed.clear();
  for (const timer of revealTimers.values()) clearTimeout(timer);
  revealTimers.clear();
  $('#search').value = '';
  $('#unlock-password').value = '';
  $('#sync-password').value = '';
  $('#key-dialog').close();
  $('#export-dialog').close();
  $('#import-dialog').close();
  showAuth();
  setAuthStatus('已锁定', false);
}

async function forgetVault() {
  if (!confirm('清除本机保存的主密钥？之后需要重新创建保险箱或从备份恢复。服务器上的条目不会被删除。')) return;
  localStorage.removeItem(STORAGE.vault);
  $('#unlock-password').value = '';
  refreshAuthPanels();
  setAuthStatus('已清除本机保险箱', false);
}

function wireEvents() {
  $('#unlock-form').addEventListener('submit', handleUnlock);
  $('#sync-form').addEventListener('submit', handleSyncFromServer);
  $('#create-form').addEventListener('submit', handleCreate);
  $('#restore-form').addEventListener('submit', handleRestore);
  $('#health-button').addEventListener('click', testConnection);
  $('#forget-vault-button').addEventListener('click', forgetVault);
  $('#lock-button').addEventListener('click', lockApp);
  $('#add-button').addEventListener('click', () => openKeyDialog(null));
  $('#refresh-button').addEventListener('click', () => reloadEntries());
  $('#export-button').addEventListener('click', openExportDialog);
  $('#import-button').addEventListener('click', openImportDialog);
  $('#delete-bad-button').addEventListener('click', deleteUndecryptable);
  $('#search').addEventListener('input', (event) => {
    state.search = event.target.value;
    renderList();
  });
  $('#key-form').addEventListener('submit', saveKey);
  $('#key-platform').addEventListener('change', (event) => {
    $('#key-custom-wrap').hidden = event.target.value !== CUSTOM;
  });
  $('#key-reveal').addEventListener('click', () => {
    const input = $('#key-value');
    const show = input.type === 'password';
    input.type = show ? 'text' : 'password';
    $('#key-reveal').textContent = show ? '隐藏' : '显示';
  });
  $('#export-form').addEventListener('submit', handleExport);
  $('#import-form').addEventListener('submit', handleImport);
  for (const element of $$('[data-close]')) {
    element.addEventListener('click', () => element.closest('dialog').close());
  }
}

document.addEventListener('DOMContentLoaded', () => {
  state.token = loadToken();
  $('#token').value = state.token;
  $('#remember-token').checked = localStorage.getItem(STORAGE.remember) !== '0';
  wireEvents();
  updateVersionLabels();
  loadServerVersion();
  showAuth();
  if (!cryptoAvailable()) {
    $('#insecure-note').hidden = false;
    for (const button of $$('#auth-view button[type=submit]')) button.disabled = true;
    setAuthStatus('浏览器加密不可用：请使用 HTTPS 或 localhost 访问', true);
  }
  if (readVaultRecord() !== null) setTimeout(() => $('#unlock-password').focus(), 0);
});
