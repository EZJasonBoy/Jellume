import {
  el,
  t,
  hint,
  localize,
  btn,
  icon,
  run,
  toast,
  progress,
  problem,
  confirmAction,
  stack,
} from './ui.mjs';

const main = document.querySelector('main');
const footer = document.querySelector('footer');
const nav = document.querySelector('nav');
const peer = document.querySelector('#peer');
let views;
let tab = 0;
let expiry,
  expiresAt,
  ended = false;
let channel, heartbeat, ping;
let busy = 0,
  interacted = false;

function finish(message) {
  if (ended) return;
  ended = true;
  channel?.close();
  clearTimeout(expiry);
  clearInterval(heartbeat);
  for (const dialog of document.querySelectorAll('dialog')) dialog.close();
  peer.replaceChildren();
  main.replaceChildren(
    el('div', 'startup', icon('tv', 54), el('h2', '', t(message)), hint('请重新扫描电视上的二维码')),
  );
  footer.hidden = nav.hidden = true;
  footer.replaceChildren();
  document.querySelector('#toast').hidden = true;
  ui.state = ui.draft = null;
}

// Learn when the TV leaves the page without extending the idle timeout or
// allowing a background poll to overtake a command on another HTTP connection.
function checkConnection() {
  if (ended || busy || ping || document.hidden) return;
  if (interacted) renew();
  ping = channel
    .request('ping', { interacted })
    .catch(() => finish('远程配置已结束'))
    .finally(() => (ping = null));
  interacted = false;
}

function renew() {
  clearTimeout(expiry);
  expiresAt = Date.now() + 600000;
  expiry = setTimeout(() => finish('远程配置已结束'), 600000);
}

async function call(action, data = {}, loading, cancellable = false) {
  if (ended) throw new DOMException('', 'AbortError');
  // The backup dialog clears its password fields as soon as this returns.
  // Capture the payload before waiting for a pending connection check.
  const payload = { revision: ui.state?.revision, ...data };
  busy++;
  let cancelled = false;
  const stop =
    loading &&
    progress(
      loading,
      cancellable
        ? async () => {
            cancelled = true;
            await channel.request('cancel');
          }
        : null,
    );
  try {
    if (ping) await ping;
    if (ended || cancelled) throw new DOMException('', 'AbortError');
    renew();
    interacted = false;
    const response = await channel.request(action, payload);
    if (cancelled || ended) throw new DOMException('', 'AbortError');
    if (response.error) throw problem(response.error);
    return response;
  } catch (error) {
    if (error.userMessage || error.name === 'AbortError') throw error;
    finish('连接已失效，请重新扫码');
    throw new DOMException('', 'AbortError');
  } finally {
    busy--;
    stop?.();
  }
}

function accept(state) {
  if (ended) return;
  ui.state = state;
  ui.draft = JSON.parse(JSON.stringify(state));
  const label = state.device.name || state.device.platform;
  peer.replaceChildren(el('span', { title: label }, label));
  render();
}

function describe(field, value) {
  if (typeof value === 'boolean') return t(value ? '已开启' : '已关闭');
  if (field.key === 'accentColor') return '#' + value.toString(16).slice(2).toUpperCase();
  if (field.labels) return t(field.labels[field.options.indexOf(value)]);
  if (field.scale) return Number((value * field.scale).toFixed(1)) + (field.unit || '');
  return value || '—';
}
function diff() {
  const { state, draft } = ui;
  const changes = [];
  const settings = {};
  for (const fields of Object.values(state.fields)) {
    for (const field of fields) {
      const { key, title } = field;
      if (draft.settings[key] !== state.settings[key]) {
        settings[key] = draft.settings[key];
        changes.push(
          t(title) +
            ' · ' +
            describe(field, state.settings[key]) +
            ' → ' +
            describe(field, draft.settings[key]),
        );
      }
    }
  }
  const servers = draft.servers.map((s) => s.ref);
  const origin = (s) => s.original ?? s.ref;
  const before = new Set(state.servers.map((s) => s.ref));
  const retained = draft.servers.map(origin).filter((ref) => before.has(ref));
  for (const s of state.servers) {
    if (!retained.includes(s.ref)) changes.push(t('删除服务器 · {0}', s.name));
  }
  for (const s of draft.servers) {
    if (!before.has(origin(s))) changes.push(t('添加服务器 · {0}', s.name));
    else if (origin(s) !== s.ref) changes.push(t('编辑服务器 · {0}', s.name));
  }
  if ([...before].filter((ref) => retained.includes(ref)).some((ref, i) => ref !== retained[i])) {
    changes.push(t('调整服务器顺序'));
  }
  const active = draft.servers.find((s) => s.ref === draft.active);
  if (active && origin(active) !== state.active) changes.push(t('当前服务器'));
  const data = { settings, servers, active: draft.active };
  const proxy = draft.proxy;
  if (proxy && (proxy.type !== state.proxy.type || proxy.url !== state.proxy.url ||
      proxy.enabled !== state.proxy.enabled || proxy.blocked !== state.proxy.blocked)) {
    data.proxy = { type: proxy.type, url: proxy.url, enabled: proxy.enabled };
    changes.push(
      [t('网络代理'), proxy.url || proxy.type.toUpperCase(), t(proxy.enabled ? '已开启' : '已关闭')].join(' · '),
    );
  }
  const servicesEdited = JSON.stringify(draft.services) !== JSON.stringify(state.services);
  if (servicesEdited || state.target !== draft.target) {
    if (servicesEdited)
      changes.push(t('AI 配置') + ' · ' + (draft.services.map((s) => s.name).join(', ') || '—'));
    if (state.target !== draft.target)
      changes.push(t('默认目标语言') + ' · ' + state.target + ' → ' + draft.target);
    data.services = draft.services;
    data.target = draft.target;
  }
  return { changes, data };
}
function changed() {
  const n = diff().changes.length;
  footer.hidden = !n;
  if (footer.dataset.count === String(n)) return;
  footer.dataset.count = String(n);
  footer.replaceChildren(
    btn(
      '放弃修改',
      async () => {
        if (await confirmAction('放弃修改', hint('未保存的更改将丢失。'), '放弃修改', true)) {
          accept(await call('read', {}, '正在读取电视配置…'));
        }
      },
      'quiet',
    ),
    btn('保存并同步到电视', save, 'primary'),
  );
  footer.querySelector('.primary').append(el('span', '', ' · ' + n));
}
async function save() {
  if (!validInputs()) return;
  const { data, changes } = diff();
  const active = ui.draft.servers.find((s) => s.ref === data.active);
  const summary = stack(
    hint('以下更改将应用到当前电视。'),
    el(
      'div',
      'info-line',
      changes.map((text) => el('div', '', text)),
    ),
    active && hint('当前服务器 · {0}', active.name + ' / ' + active.username),
    'tvSkia' in data.settings && hint('切换 Skia 后，请强行停止应用再重新打开。'),
  );
  if (!(await confirmAction('确认更改', summary, '保存并同步到电视'))) return;
  const before = ui.state.servers;
  const deleted = before.length > data.servers.length || before.some((s) => !data.servers.includes(s.ref));
  accept(await call('save', data, deleted || data.proxy ? '正在保存，如有提示请在电视上确认' : '正在保存…'));
  toast('已同步到电视');
}
function validInputs() {
  const invalid = main.querySelector('input:invalid');
  if (!invalid) return true;
  const group = invalid.closest('details');
  if (group) {
    const search = main.querySelector('input[type=search]');
    search.value = '';
    search.dispatchEvent(new Event('input'));
    group.open = true;
  }
  invalid.reportValidity();
  return false;
}
function render() {
  if (ended) return;
  nav.hidden = false;
  for (const [index, button] of [...nav.children].entries()) {
    button.setAttribute('aria-pressed', String(tab === index));
  }
  main.replaceChildren(views[tab](ui));
  changed();
}
const ui = {
  state: null,
  draft: null,
  call,
  accept,
  changed,
  render,
  requireSaved() {
    if (diff().changes.length) throw problem('请先保存或放弃当前修改');
  },
  async end() {
    if (!(await confirmAction('结束远程配置', hint('连接将断开，未保存的更改会丢失。'), '断开连接', true)))
      return;
    try {
      await call('end');
    } finally {
      finish('远程配置已结束');
    }
  },
};

async function boot() {
  let fragment = location.hash.slice(1);
  history.replaceState(null, '', location.pathname);
  // Load the small modules in order. A burst of parallel connections can
  // fail on constrained LANs, and a failed static import prevents any UI.
  try {
    await localize();
    const { Channel } = await import('./channel.mjs');
    const { servers } = await import('./servers.mjs');
    const { preferences } = await import('./preferences.mjs');
    const { more } = await import('./services.mjs');
    if (ended) return;
    views = [servers, preferences, more];
    channel = new Channel();
  } catch {
    throw problem('加载失败');
  }
  await channel.pair(fragment, (code) => {
    fragment = '';
    main.replaceChildren(
      el(
        'div',
        'startup',
        icon('tv', 52),
        el('h1', '', t('在电视上确认连接')),
        el('div', 'pair-number', el('span', '', code.slice(0, 3)), el('span', '', code.slice(3))),
        hint('请核对电视上的配对码，一致时选择「允许」。'),
        hint('网页通过 HTTP 加载。请仅在可信的局域网中输入密码和密钥。'),
      ),
    );
  });
  for (const [index, name] of ['服务器', '设置', '更多'].entries()) {
    nav.append(
      btn(name, () => {
        if (tab === index || !validInputs()) return;
        tab = index;
        render();
        window.scrollTo(0, 0);
      }),
    );
  }
  accept(await call('read', {}, '正在读取电视配置…'));
  heartbeat = setInterval(checkConnection, 10000);
}
for (const type of ['pointerdown', 'keydown', 'input', 'scroll']) {
  document.addEventListener(
    type,
    () => {
      interacted = true;
    },
    { passive: true },
  );
}
window.addEventListener('pagehide', () => {
  if (ui.state && !ended) channel.request('end').catch(() => {});
  finish('远程配置已结束');
});
document.addEventListener('visibilitychange', () => {
  if (!document.hidden && expiresAt) {
    if (Date.now() > expiresAt) finish('远程配置已结束');
    else checkConnection();
  }
});
run(async () => {
  try {
    await boot();
  } catch (error) {
    finish(
      error.userMessage ||
        (error.message === '电视已拒绝本次连接' ? error.message : '连接已失效，请重新扫码'),
    );
  }
});
