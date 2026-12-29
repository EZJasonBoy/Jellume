import {
  el,
  t,
  icon,
  row,
  actions,
  hint,
  input,
  label,
  select,
  toggle,
  btn,
  title,
  secretField,
  sheet,
  confirmAction,
  stack,
  toast,
  problem,
  run,
} from './ui.mjs';

function link(key, symbol, callback) {
  const button = btn('', callback, 'row');
  button.append(icon(symbol), el('span', 'grow', t(key)), icon('next', 17));
  return button;
}
const datum = (key, value) => row(el('span', '', t(key)), el('small', '', value || '—'));

export function more(ui) {
  const { device } = ui.state;
  return el(
    'section',
    '',
    title('更多'),
    el(
      'div',
      'pane',
      datum('设备名称', device.name || device.platform),
      datum('系统平台', device.platform),
      datum('应用版本', device.version),
      datum('构建号', device.build),
    ),
    el('h3', 'panel-title', t('设备之间')),
    el(
      'div',
      'pane',
      link('云端备份', 'cloud', () => backup(ui)),
      link('Trakt', 'play', () => trakt(ui)),
    ),
    el('h3', 'panel-title', t('设备维护')),
    el(
      'div',
      'pane',
      link('本地缓存', 'grid', () => cache(ui)),
      link('重新读取电视配置', 'refresh', async () => {
        ui.requireSaved();
        ui.accept(await ui.call('read', {}, '正在读取电视配置…'));
        toast('已读取电视配置');
      }),
      link('恢复默认设置', 'general', async () => {
        ui.requireSaved();
        if (!(await confirmAction('恢复默认设置', hint('将恢复显示、播放和弹幕等设置。'), '确认', true)))
          return;
        ui.accept(await ui.call('reset', {}, '请在电视上确认'));
        toast('已同步到电视');
      }),
    ),
    btn('结束远程配置', ui.end, 'danger wide'),
  );
}

async function cache(ui) {
  let stats = await ui.call('cache', {}, '正在统计…');
  const content = stack();
  function render() {
    content.replaceChildren();
    for (const [id, key, clear] of [
      ['images', '本地图片缓存', '清空图片缓存'],
      ['translations', '翻译缓存', '清除翻译缓存'],
    ]) {
      content.append(
        datum(key, (stats[id] / 1048576).toFixed(2) + ' MiB'),
        btn(
          clear,
          async () => {
            if (!(await confirmAction(clear, hint('将删除电视上的缓存文件。'), '确认', true))) return;
            stats = await ui.call('clearCache', { type: id }, '正在清理…');
            render();
          },
          'danger',
        ),
      );
    }
  }
  render();
  sheet('本地缓存', content);
}

async function version(dates) {
  return new Promise((resolve) => {
    const dialog = sheet(
      '选择要恢复的备份',
      stack(
        dates.map((ms, i) => {
          const item = btn('', () => dialog.close(String(i)));
          item.textContent = new Date(ms).toLocaleString();
          return item;
        }),
      ),
    );
    dialog.addEventListener('close', () =>
      resolve(dialog.returnValue === '' ? null : Number(dialog.returnValue)),
    );
  });
}

function backup(ui) {
  ui.requireSaved();
  const options = ui.state.backup;
  const names = { iCloud: 'iCloud', googleDrive: 'Google Drive', webDav: 'WebDAV' };
  const provider = select(
    options.providers,
    options.providers.map((id) => names[id]),
    options.provider,
  );
  const directory = input(options.directory, {
    maxLength: 8192,
    inputMode: 'url',
    placeholder: 'https://dav.example.com/folder',
  });
  const user = input(options.user);
  const password = input('', { 'aria-label': t('WebDAV 密码') });
  const secret = input('', { 'aria-label': t('加密口令（至少 10 字符）') });
  const dav = stack(
    label('WebDAV 目录', directory),
    label('WebDAV 账号', user),
    secretField('WebDAV 密码', password),
  );
  provider.onchange = () => {
    dav.hidden = provider.value !== 'webDav';
    password.value = secret.value = '';
  };
  provider.onchange();
  directory.oninput = user.oninput = () => (password.value = '');
  const httpNotice = () => hint('HTTP 授权仅保存在本机。恢复后，请在服务器列表中逐一确认使用域名或公网 IP 的 HTTP 连接。');
  async function preview(upload) {
    if (secret.value.length < 10) throw problem('加密口令至少 10 个字符');
    if (!dav.hidden && !directory.value.trim()) throw problem('请填写 WebDAV 目录');
    const data = { upload, provider: provider.value, secret: secret.value };
    if (!dav.hidden)
      Object.assign(data, { directory: directory.value, user: user.value, password: password.value });
    password.value = secret.value = '';
    let active = true;
    try {
      const response = ui.call('backupPreview', data, '正在读取云端配置…', true);
      delete data.password;
      delete data.secret;
      let result = await response;
      if (result.versions) {
        const index = await version(result.versions);
        if (index === null) return;
        result = await ui.call('backupVersion', { index }, '正在读取云端配置…', true);
      }
      const body = stack(
        datum('备份位置', names[provider.value]),
        result.account && datum('账号', result.account),
        upload
          ? hint(
              provider.value === 'googleDrive'
                ? '将新增一份备份，包含 {0} 个连接。'
                : '将使用本机 {0} 个连接覆盖云端 {1} 个连接。',
              result.count,
              result.remote,
            )
          : hint(
              '新增 {0} 个，更新 {1} 个，保留本机 {2} 个连接。',
              result.added,
              result.updated,
              result.retained,
            ),
        upload
          ? hint('同时备份全部 {0} 项应用设置。', result.total)
          : result.changed === null
            ? hint('此备份不含应用设置，将保留本机设置。')
            : hint('将修改 {0} 项应用设置。', result.changed),
        result.ai === null
          ? hint('此备份不含 AI 配置，将保留本机配置。')
          : hint(
              upload
                ? '将加密备份 {0} 个 AI 服务、密钥和目标语言。'
                : '将用备份中的 {0} 个 AI 服务及其密钥替换本机列表，并恢复目标语言。',
              result.ai,
            ),
        upload
          ? hint('将加密备份代理类型、地址和开关状态。')
          : result.proxyEnabled === null
            ? hint('此备份不含代理设置，将保留本机配置。')
            : hint(result.proxyEnabled ? '将恢复代理设置并开启代理。' : '将恢复代理设置并关闭代理。'),
        result.blockedHttp && httpNotice(),
        hint('配置包含登录令牌和应用设置，以加密形式保存。'),
      );
      if (!(await confirmAction(upload ? '确认上传？' : '确认恢复？', body))) return;
      const applied = await ui.call('backupApply', {}, '请在电视上确认');
      active = false;
      dialog.close();
      ui.accept(applied.state);
      if (!upload && (applied.failed || result.blockedHttp)) {
        sheet(
          '备份已恢复',
          applied.failed > 0 && hint('有 {0} 个连接无法验证，请在服务器列表中重新登录。', applied.failed),
          result.blockedHttp && httpNotice(),
        );
      } else toast(upload ? '加密配置已上传' : '备份已恢复');
    } finally {
      if (active) await ui.call('cancel').catch(() => {});
    }
  }
  const dialog = sheet(
    '云端备份',
    label('备份位置', provider),
    dav,
    secretField('加密口令（至少 10 字符）', secret),
    hint('密码和加密口令只用于本次操作。'),
    actions(
      btn('预览并上传', () => preview(true)),
      btn('预览并恢复', () => preview(false), 'primary'),
    ),
  );
  dialog.addEventListener('close', () => {
    password.value = secret.value = '';
  });
}

async function trakt(ui) {
  ui.requireSaved();
  const body = stack();
  let state = await ui.call('traktStatus', {}, '正在读取电视配置…');
  const dialog = sheet('Trakt', body);
  const client = input('');
  let timer;
  function render() {
    if (!dialog.open) return;
    clearTimeout(timer);
    body.replaceChildren();
    if (state.code) {
      body.append(
        hint('请打开授权页，输入下方授权码。'),
        el('h1', '', state.code),
        el(
          'a',
          { href: state.url, rel: 'noreferrer noopener', target: '_blank', className: 'action' },
          t('打开 Trakt'),
        ),
        btn('取消', async () => {
          state = await ui.call('traktCancel');
          render();
        }),
      );
      timer = setTimeout(
        () =>
          run(async () => {
            try {
              state = await ui.call('traktStatus');
              render();
            } catch (e) {
              dialog.close();
              throw e;
            }
          }),
        3000,
      );
      return;
    }
    if (!state.connected) {
      body.append(
        hint(
          '连接后，Jellume 会向 Trakt 发送匹配影片的公开编号、播放进度和观看时间，并读取进度与近期观看记录。不会上传媒体文件或服务器登录信息。',
        ),
      );
      if (state.needsClientId) body.append(label('Trakt Client ID', client));
      body.append(
        btn(
          '连接 Trakt',
          async () => {
            state = await ui.call('traktConnect', { client: client.value }, '正在获取授权码', true);
            render();
          },
          'primary',
        ),
      );
      return;
    }
    body.append(datum('已连接 Trakt', state.username || 'Trakt'));
    if (state.expired) body.append(hint('Trakt 授权已失效，请断开后重新连接。'));
    const server = ui.state.servers.find((s) => s.ref === ui.state.active);
    if (server) {
      body.append(datum('当前服务器', server.name + ' · ' + server.username));
      const options = stack();
      const save = btn(
        '保存',
        async () => {
          state = await ui.call(
            'traktConfigure',
            {
              enabled: state.enabled,
              record: state.record,
              resume: state.resume,
            },
            '正在保存…',
          );
          render();
        },
        'primary',
      );
      save.disabled = true;
      options.append(
        toggle('向 Trakt 记录观看进度', state.record, (v) => {
          state.record = v;
          save.disabled = false;
        }),
        toggle('从 Trakt 续播', state.resume, (v) => {
          state.resume = v;
          save.disabled = false;
        }),
      );
      options.hidden = !state.enabled;
      body.append(
        toggle('为当前服务器账号开启同步', state.enabled, (enabled) => {
          state.enabled = enabled;
          options.hidden = !enabled;
          save.disabled = false;
        }),
        options,
        save,
      );
      if (state.last) body.append(hint('上次同步 {0}', new Date(state.last).toLocaleString()));
      if (state.pending) body.append(hint('有 {0} 条观看进度待同步', state.pending));
      if (state.enabled && (state.resume || state.record))
        body.append(
          btn('立即同步', async () => {
            if (!save.disabled) throw problem('请先保存或放弃当前修改');
            state = await ui.call('traktSync', {}, '正在同步');
            render();
          }),
        );
    } else body.append(hint('添加媒体服务器后，可为该账号开启同步。'));
    body.append(
      btn(
        '断开连接',
        async () => {
          if (
            !(await confirmAction(
              '断开 Trakt 连接',
              hint('将清除此设备上所有服务器账号的 Trakt 设置和待同步记录。已上传的观看记录会保留。'),
              '断开连接',
              true,
            ))
          )
            return;
          state = await ui.call('traktDisconnect', {}, '请在电视上确认');
          render();
          if (!state.revoked) body.append(hint('本机已断开。请前往 Trakt 账号设置撤销授权。'));
        },
        'danger',
      ),
    );
  }
  dialog.addEventListener('close', () => {
    clearTimeout(timer);
    if (state.code) ui.call('traktCancel').catch(() => {});
  });
  render();
}
