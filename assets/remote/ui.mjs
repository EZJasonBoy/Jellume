// All device, media server and service text is inserted as text nodes.
let words = {};
export async function localize() {
  const response = await fetch('/strings.json', {
    cache: 'no-store',
    credentials: 'omit',
    redirect: 'error',
  });
  const { lang, text } = await response.json();
  words = text;
  document.documentElement.lang = lang;
  document.title = t('远程配置') + ' · Jellume';
}
export function t(key, ...args) {
  const message = Object.hasOwn(words, key) ? words[key] : key;
  return message.replace(/\{(\d+)\}/g, (whole, i) => args[i] ?? whole);
}

export function el(tag, props, ...children) {
  const element = document.createElement(tag);
  if (typeof props === 'string') element.className = props;
  else
    for (const [name, value] of Object.entries(props || {})) {
      if (name.startsWith('aria-') || name === 'role') element.setAttribute(name, value);
      else element[name] = value;
    }
  for (const node of children.flat()) {
    if (node !== null && node !== undefined && node !== false) element.append(node);
  }
  return element;
}

const paths = {
  plus: 'M12 5v14M5 12h14',
  close: 'M6 6l12 12M6 18L18 6',
  grip: 'M4 8h16M4 12h16M4 16h16',
  next: 'M9 5l7 7-7 7',
  more: 'M5 12h.2M12 12h.2M19 12h.2',
  refresh: 'M20 10a8 8 0 1 0-1 6M20 4v6h-6',
  search: 'M17 10a7 7 0 1 1-14 0 7 7 0 1 1 14 0ZM15 15l6 6',
  server:
    'M5 3h14q2 0 2 2v4q0 2-2 2H5q-2 0-2-2V5q0-2 2-2ZM5 13h14q2 0 2 2v4q0 2-2 2H5q-2 0-2-2v-4q0-2 2-2ZM7 7h.5M7 17h.5M13 7h4M13 17h4',
  edit: 'M3 21l1-6L17 2l5 5L9 20l-6 1M14 5l5 5',
  copy: 'M9 9h12v12H9zM15 5V3H3v12h2',
  check: 'M4 12l5 5 11-11',
  up: 'M12 20V4M4 12l8-8 8 8',
  down: 'M12 4v16M4 12l8 8 8-8',
  trash: 'M3 6h18M9 3h6M6 6l1 15h10l1-15M10 10v7M14 10v7',
  tv: 'M4 4h16q2 0 2 2v9q0 2-2 2H4q-2 0-2-2V6q0-2 2-2ZM8 21h8M12 17v4',
  general: 'M3 6h6M14 6h7M3 18h7M15 18h6M11.5 3a3 3 0 1 0 .1 0M12.5 15a3 3 0 1 0 .1 0',
  network: 'M12 2a10 10 0 1 1-.1 0M2 12h20M12 2C6 8 6 16 12 22C18 16 18 8 12 2Z',
  grid: 'M3 3h7v7H3zM14 3h7v7h-7zM3 14h7v7H3zM14 14h7v7h-7z',
  play: 'M12 2a10 10 0 1 1-.1 0M10 8l6 4-6 4z',
  audio: 'M3 9h4l5-5v16l-5-5H3zM16 9a5 5 0 0 1 0 6M19 6a9 9 0 0 1 0 12',
  subtitle: 'M2 5h20v14H2zM6 11h3M13 11h5M6 15h7M16 15h2',
  chat: 'M3 4h18v14h-5l-4 4-4-4H3zM7 9h10M7 13h6',
  ai: 'M10 3Q10 12 2 12Q10 12 10 21Q10 12 18 12Q10 12 10 3ZM19 2v6M16 5h6',
  cloud: 'M7 19h11a4.5 4.5 0 0 0 0-9A7 7 0 0 0 4 9a5 5 0 0 0 3 10Z',
  eye: 'M2 12Q12 -3 22 12Q12 27 2 12ZM15 12a3 3 0 1 1-6 0 3 3 0 1 1 6 0Z',
};
export function icon(name, size = 20) {
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  for (const [key, value] of Object.entries({
    width: size,
    height: size,
    viewBox: '0 0 24 24',
    fill: 'none',
    stroke: 'currentColor',
    'stroke-width': name === 'more' ? 4 : 1.9,
    'stroke-linecap': 'round',
    'stroke-linejoin': 'round',
    'aria-hidden': true,
  }))
    svg.setAttribute(key, value);
  const path = document.createElementNS(svg.namespaceURI, 'path');
  path.setAttribute('d', paths[name]);
  svg.append(path);
  return svg;
}

export const stack = (...items) => el('div', 'stack', ...items);
export const row = (...items) => el('div', 'row', ...items);
export const hint = (key, ...args) => el('p', 'hint', t(key, ...args));
export const actions = (...items) => el('div', 'actions', ...items);
export const title = (key, ...items) => el('div', 'title', el('h1', '', t(key)), ...items);
export const label = (key, ...items) => el('label', 'stack', el('span', 'form-label', t(key)), ...items);
export function input(value = '', props = {}) {
  return el('input', {
    autocomplete: 'off',
    autocapitalize: 'none',
    spellcheck: false,
    maxLength: 1024,
    ...props,
    value,
  });
}
export const select = (options, labels, value) => {
  const picker = el(
    'select',
    {},
    options.map((v, i) => el('option', { value: String(v) }, labels[i])),
  );
  picker.value = String(value);
  return picker;
};

export const btn = (key, callback, css = '', symbol) =>
  el(
    'button',
    {
      type: 'button',
      className: css,
      onclick: (event) => run(() => callback(event)),
    },
    symbol && icon(symbol),
    t(key),
  );
export function iconBtn(symbol, key, callback) {
  const button = btn('', callback, 'icon', symbol);
  button.setAttribute('aria-label', t(key));
  return button;
}
export function toggle(key, checked, change) {
  const control = el('input', { type: 'checkbox', checked, onchange: () => change(control.checked) });
  return el('label', 'row', el('span', 'label-text', t(key)), control);
}
export function secretField(key, control) {
  control.type = 'password';
  control.autocomplete = 'new-password';
  const reveal = iconBtn('eye', '显示或隐藏密钥', () => {
    control.type = control.type === 'password' ? 'text' : 'password';
    reveal.setAttribute('aria-pressed', String(control.type === 'text'));
  });
  reveal.setAttribute('aria-label', t('显示或隐藏密钥') + ' · ' + t(key));
  return stack(el('span', 'form-label', t(key)), row(control, reveal));
}

let timer;
function dismissToast() {
  clearTimeout(timer);
  document.querySelector('#toast').hidden = true;
}
document.addEventListener('pointerdown', dismissToast);
document.addEventListener('keydown', dismissToast);
export function toast(key, ...args) {
  const area = document.querySelector('#toast');
  area.textContent = t(key, ...args);
  area.hidden = false;
  clearTimeout(timer);
  timer = setTimeout(dismissToast, 2600);
}
export function sheet(key, ...items) {
  const dialog = el('dialog', { 'aria-label': t(key) });
  const close = iconBtn('close', '关闭', () => dialog.close());
  dialog.append(el('div', 'toolbar', el('h2', '', t(key)), close), el('div', 'content', ...items));
  dialog.addEventListener('close', () => dialog.remove(), { once: true });
  document.body.append(dialog);
  dialog.showModal();
  return dialog;
}

export function confirmAction(key, body, action = '确认', danger = false) {
  return new Promise((resolve) => {
    const dialog = sheet(
      key,
      body,
      actions(
        btn('取消', () => dialog.close()),
        btn(action, () => dialog.close('yes'), danger ? 'danger' : 'primary'),
      ),
    );
    dialog.addEventListener('close', () => resolve(dialog.returnValue === 'yes'), { once: true });
  });
}
export function progress(key, cancel) {
  const dialog = el('dialog', { 'aria-label': t(key) });
  const stop = btn('取消', async () => {
    stop.disabled = true;
    await cancel();
  });
  dialog.append(el('div', 'busy', el('span', 'loader'), el('h3', '', t(key)), cancel && stop));
  dialog.oncancel = (event) => {
    event.preventDefault();
    if (cancel) stop.click();
  };
  document.body.append(dialog);
  dialog.showModal();
  return () => {
    dialog.close();
    dialog.remove();
  };
}
export async function run(action) {
  try {
    await action();
  } catch (error) {
    if (error?.name === 'AbortError') return;
    const dialog = sheet(
      '操作失败',
      hint(error?.userMessage || '操作失败，请检查配置和网络后重试'),
      btn('关闭', () => dialog.close(), 'primary'),
    );
  }
}
export function problem(key) {
  return Object.assign(new Error(), { userMessage: key });
}
