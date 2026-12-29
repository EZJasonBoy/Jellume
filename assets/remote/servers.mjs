import {
  el,
  t,
  title,
  hint,
  stack,
  row,
  actions,
  input,
  label,
  select,
  toggle,
  btn,
  iconBtn,
  icon,
  secretField,
  sheet,
  confirmAction,
  toast,
  problem,
} from './ui.mjs';

export function servers(ui) {
  const { draft } = ui;
  const list = draft.servers;
  const add = () => edit(ui);
  const page = el('section', '');
  if (!list.length) {
    page.append(
      el(
        'div',
        'empty',
        icon('server', 52),
        el('h1', '', t('添加服务器')),
        hint('连接 Jellyfin 或 Emby，保存后即可在电视上浏览媒体。'),
        btn('添加服务器', add, 'primary', 'plus'),
      ),
    );
    return page;
  }
  const group = el('div', 'pane');
  page.append(title('服务器', btn('添加服务器', add, 'primary', 'plus')), group);
  for (const [index, server] of list.entries()) {
    const active = draft.active === server.ref;
    const info = btn('', () => edit(ui, index), 'info');
    info.append(
      el('strong', '', server.name),
      el('small', '', [
        server.httpStatus && t(server.httpStatus === 'pending' ? 'HTTP 待确认' : 'HTTP 未加密'),
        server.protocol === 'emby' ? 'Emby' : 'Jellyfin',
        server.username,
      ].filter(Boolean).join(' · ')),
    );
    if (active && server.httpStatus !== 'pending') info.append(el('span', 'current-label', t('当前使用')));
    const card = el('div', 'server' + (active ? ' current' : ''));
    if (list.length > 1) card.append(grip(ui, group, card, index));
    const menu = iconBtn('more', '服务器操作', () => operations(ui, index));
    menu.setAttribute('aria-label', t('服务器操作') + ' · ' + server.name);
    card.append(el('span', 'logo ' + server.protocol, server.protocol === 'emby' ? 'E' : 'J'), info, menu);
    group.append(card);
  }
  if (list.length > 1) page.append(hint('拖动左侧手柄调整顺序，也可打开菜单移动。'));
  return page;
}

function move(ui, from, to) {
  const list = ui.draft.servers;
  list.splice(to, 0, list.splice(from, 1)[0]);
  ui.render();
  document.querySelectorAll('.server .info')[to]?.focus({ preventScroll: true });
}

function grip(ui, group, card, index) {
  const handle = el('span', 'grip', icon('grip', 18));
  handle.setAttribute('aria-hidden', 'true');
  handle.onpointerdown = (event) => {
    if (!event.isPrimary || event.button !== 0) return;
    handle.setPointerCapture(event.pointerId);
    card.classList.add('dragging');
    let target = index;
    handle.onpointermove = (e) => {
      const y = e.clientY;
      if (y < 86) window.scrollBy(0, -12);
      if (y > window.innerHeight - 100) window.scrollBy(0, 12);
      // Move siblings only so the handle retains pointer capture throughout.
      while (card.nextElementSibling) {
        const rect = card.nextElementSibling.getBoundingClientRect();
        if (y < rect.top + rect.height / 2) break;
        group.insertBefore(card.nextElementSibling, card);
        target++;
      }
      while (card.previousElementSibling) {
        const rect = card.previousElementSibling.getBoundingClientRect();
        if (y > rect.top + rect.height / 2) break;
        group.insertBefore(card.previousElementSibling, card.nextSibling);
        target--;
      }
    };
    handle.onpointerup = () => move(ui, index, target);
    handle.onpointercancel = () => ui.render();
  };
  return handle;
}

function operations(ui, index) {
  const { draft } = ui;
  const server = draft.servers[index];
  const action = (name, symbol, callback, css = '') =>
    btn(
      name,
      async () => {
        dialog.close();
        await callback();
      },
      css,
      symbol,
    );
  const dialog = sheet(
    server.name,
    el('p', '', server.address),
    el(
      'div',
      'menu',
      server.ref !== draft.active &&
        action('设为当前服务器', 'check', () => {
          draft.active = server.ref;
          ui.render();
        }),
      action('编辑服务器', 'edit', () => edit(ui, index)),
      action('测试连接', 'tv', async () => {
        await ui.call('prepare', { ...server, test: true }, '正在测试连接…', true);
        toast('连接成功');
      }),
      action('重新登录', 'refresh', () => edit(ui, index, true)),
      action('复制服务器配置', 'copy', () => edit(ui, null, false, server)),
      index > 0 && action('上移', 'up', () => move(ui, index, index - 1)),
      index < draft.servers.length - 1 && action('下移', 'down', () => move(ui, index, index + 1)),
      action(
        '删除连接',
        'trash',
        async () => {
          if (
            !(await confirmAction(
              '删除服务器连接？',
              hint('将从此设备移除「{0}」及其登录信息。服务器中的媒体会保留。', server.name),
              '删除',
              true,
            ))
          )
            return;
          draft.servers.splice(index, 1);
          if (draft.active === server.ref) draft.active = draft.servers[0]?.ref ?? null;
          ui.render();
        },
        'danger',
      ),
    ),
  );
}

function edit(ui, index = null, login = false, copy = null) {
  const { draft } = ui;
  const old = index === null ? null : draft.servers[index];
  const forms = [];
  const group = stack();
  const test = btn('测试连接', () => verifyAll(true));
  function numberForms() {
    test.textContent = t(forms.length > 1 ? '测试全部连接' : '测试连接');
    forms.forEach((form, i) => {
      form.heading.hidden = forms.length === 1;
      form.heading.firstChild.textContent = t('连接 {0}', i + 1);
    });
  }
  function add() {
    const form = serverForm(ui, old, login, forms.length ? null : copy);
    form.heading = row(
      el('h3', ''),
      iconBtn('trash', '移除此项', () => {
        const i = forms.indexOf(form);
        form.clear();
        forms.splice(i, 1);
        form.box.remove();
        numberForms();
        forms[Math.min(i, forms.length - 1)].focus();
      }),
    );
    form.box.prepend(form.heading);
    forms.push(form);
    group.append(form.box);
    numberForms();
    if (forms.length > 1) form.focus();
  }
  // The TV processes one login at a time. Keep successful references while
  // the user fixes other rows, without submitting their passwords again.
  async function verifyAll(testOnly) {
    for (const form of forms) {
      if (!form.valid()) return;
    }
    const values = [];
    let failed;
    for (const form of forms) {
      try {
        values.push(await form.verify(testOnly));
      } catch (error) {
        if (!error.userMessage || forms.length === 1) throw error;
        form.error(error.userMessage);
        failed ??= form;
      }
    }
    if (failed) return failed.showError();
    if (testOnly) return;
    if (old) draft.servers[index] = { ...values[0], original: old.original ?? old.ref };
    else draft.servers.push(...values);
    if (!draft.active || draft.active === old?.ref) draft.active = values[0].ref;
    dialog.close();
    ui.render();
  }
  add();
  const dialog = sheet(
    !old ? '添加服务器' : login ? '重新登录' : '编辑服务器',
    group,
    !old && btn('再添加一个连接', add, 'quiet', 'plus'),
    actions(
      test,
      btn('完成', () => verifyAll(false), 'primary'),
    ),
  );
  dialog.addEventListener('close', () => forms.forEach((form) => form.clear()));
}

function serverForm(ui, old, login, copy) {
  const source = old || copy;
  const protocol = select(['jellyfin', 'emby'], ['Jellyfin', 'Emby'], source?.protocol || 'jellyfin');
  const name = input(source?.name);
  const address = input(source?.address, {
    placeholder: 'https://media.example.com',
    inputMode: 'url',
    maxLength: 8192,
    required: true,
  });
  const user = input(old?.username, { required: true });
  const password = input('', { maxLength: 8192 });
  let register = false,
    tested = null;
  const state = el('small', { role: 'status' });
  const needsLogin = () =>
    !old ||
    login ||
    register ||
    password.value !== '' ||
    protocol.value !== old.protocol ||
    address.value.trim() !== old.address ||
    user.value.trim() !== old.username;
  const passwordBox = secretField('密码', password);
  password.setAttribute('aria-label', t('密码'));
  const registerBox =
    old &&
    !old.imported &&
    toggle('重新登记此服务器的登录设备', false, (value) => {
      register = value;
      reset();
    });
  function reset() {
    state.textContent = '';
    state.className = '';
    if (tested && needsLogin()) password.placeholder = t('请重新登录');
    tested = null;
  }
  for (const field of [address, user, password, protocol]) field.addEventListener('input', reset);
  address.addEventListener('input', () => {
    password.value = '';
  });
  protocol.addEventListener('change', () => {
    password.value = '';
  });
  async function verify(test) {
    if (tested && (!name.value.trim() || tested.name === name.value.trim())) return tested;
    const signIn = !tested && needsLogin();
    const value = await ui.call(
      'prepare',
      {
        ref: (tested || old)?.ref,
        name: name.value,
        address: address.value,
        protocol: protocol.value,
        username: user.value,
        login: signIn,
        register: signIn && register,
        test,
        ...(signIn ? { password: password.value } : {}),
      },
      signIn ? '正在登录…' : '正在测试连接…',
      true,
    );
    state.textContent = t('连接成功') + ' · ' + value.username + (value.version ? ' · ' + value.version : '');
    state.className = 'notice';
    tested = value;
    address.value = value.address;
    user.value = value.username;
    name.value = value.name;
    password.value = '';
    return value;
  }
  const box = stack(
    label('服务器类型', protocol),
    label('名称', name),
    label('服务器地址', address),
    hint('支持粘贴网页地址，反向代理路径会保留。'),
    label('用户名', user),
    passwordBox,
    hint(
      old && !login ? '仅修改名称时可留空密码。修改地址或账号需重新登录。' : '密码仅用于本次登录，不会保存。',
    ),
    old?.imported && hint('本次登录将为此设备创建独立会话。'),
    registerBox,
    state,
  );
  return {
    box,
    verify,
    valid: () => address.reportValidity() && user.reportValidity(),
    clear: () => (password.value = ''),
    focus: () => protocol.focus(),
    error(key) {
      state.textContent = t(key);
      state.className = 'failure';
    },
    showError: () => state.scrollIntoView({ block: 'center' }),
  };
}
