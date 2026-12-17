import {
  el,
  t,
  icon,
  iconBtn,
  title,
  row,
  actions,
  hint,
  input,
  label,
  select,
  toggle,
  btn,
  secretField,
  sheet,
  confirmAction,
  stack,
  problem,
} from './ui.mjs';

const symbols = {
  通用: 'general',
  高级设置: 'general',
  列表: 'grid',
  播放: 'play',
  播放界面: 'tv',
  视频: 'tv',
  音频: 'audio',
  字幕: 'subtitle',
  弹幕: 'chat',
  'AI 配置': 'ai',
};

function field(spec, values, change) {
  const { key, title, labels, options, min, max, unit, step, scale } = spec;
  const selected = values[key];
  const update = (value) => change(key, value);
  const text = el('span', 'label-text', t(title));
  let box;
  if (key === 'accentColor') {
    const colors = el('div', 'swatches');
    for (const color of options) {
      const hex = '#' + color.toString(16).substring(2);
      const swatch = btn('', () => {
        for (const other of colors.children) other.setAttribute('aria-pressed', String(other === swatch));
        update(color);
      });
      swatch.style.setProperty('--swatch', hex);
      swatch.setAttribute('aria-pressed', String(selected === color));
      swatch.setAttribute('aria-label', t('强调色 {0}', hex));
      colors.append(swatch);
    }
    box = el('div', 'field', text, colors);
  } else if (options) {
    const picker = select(
      options,
      labels.map((s) => t(s)),
      selected,
    );
    picker.onchange = () => update(options[picker.selectedIndex]);
    box = el('label', 'field', text, picker);
  } else if (min !== undefined) {
    const control = input(selected, { type: unit === 'MiB' ? 'number' : 'range', min, max, step });
    const output = el('output', '');
    function display() {
      output.value = Number((control.valueAsNumber * scale).toFixed(1)) + (unit || '');
    }
    control.oninput = () => {
      if (control.validity.valid && Number.isFinite(control.valueAsNumber)) {
        update(control.valueAsNumber);
        display();
      }
    };
    display();
    if (unit === 'MiB') {
      control.required = true;
      control.onchange = () => control.reportValidity();
      box = el('label', 'field', text, row(control, el('small', '', '1–8192 MiB')));
    } else {
      box = el('label', 'field', row(text, output), control);
    }
  } else if (spec.placeholder !== undefined) {
    const entry = input(selected, { maxLength: spec.maxLength, placeholder: spec.placeholder });
    const ua = key === 'customUserAgent';
    const invalid = ua ? /[^\x20-\x7e]/ : /[\x00-\x1f\x7f-\x9f\u2028\u2029]/;
    const message = ua
      ? 'UA 只能使用可打印的 ASCII 字符，最多 {0} 个。'
      : '请使用单行文本，最多 {0} 个字符，不含控制字符。';
    entry.oninput = () => {
      entry.setCustomValidity(invalid.test(entry.value) ? t(message, spec.maxLength) : '');
      update(entry.value.trim());
    };
    box = el('label', 'field', text, entry);
  } else if (key === 'danmakuApiUrl') {
    const url = input(selected, { inputMode: 'url', maxLength: 8192, placeholder: 'https://…/api/v2' });
    url.oninput = () => update(url.value.trim());
    box = el('label', 'field', text, url);
  } else {
    box = toggle(title, selected, update);
    box.classList.add('field');
  }
  box.dataset.key = key;
  return box;
}

function preview() {
  const area = el('div', 'area');
  const screen = el('div', 'danmaku', area, el('small', '', t('弹幕效果预览')));
  for (const [i, phrase] of ['好喜欢这个镜头', '来了！', 'Jellume', '下一集见'].entries()) {
    const line = el('span', '', t(phrase));
    line.style.top = i * 24 + '%';
    line.style.animationDelay = 'var(--delay-' + i + ')';
    area.append(line);
  }
  return {
    screen,
    update(values) {
      const seconds = values.danmakuDuration / 0.7;
      screen.style.setProperty('--area', values.danmakuArea * 100 + '%');
      screen.style.setProperty('--opacity', values.danmakuOpacity);
      screen.style.setProperty('--size', values.danmakuFontSize * 0.78 + 'px');
      screen.style.setProperty('--duration', seconds + 's');
      for (const [i, part] of [0.7, 0.46, 0.83, 0.56].entries()) {
        screen.style.setProperty('--delay-' + i, -part * seconds + 's');
      }
    },
  };
}

export function preferences(ui) {
  const { draft } = ui;
  const values = draft.settings;
  const search = input('', { type: 'search', placeholder: t('搜索设置'), 'aria-label': t('搜索设置') });
  const view = el('section', '', title('设置'), el('div', 'search', icon('search'), search));
  const demo = preview();
  const sections = [];
  const noResult = hint('没有匹配的设置');
  function filter() {
    const keyword = search.value.trim().toLowerCase();
    let any = false;
    for (const { group, heading, boxes } of sections) {
      let visible = false;
      for (const box of boxes) {
        const unavailable = box.dataset.key === 'preferDirectMediaCodec' && !values.preferHwDecode;
        box.hidden = unavailable || !(heading + ' ' + box.textContent).toLowerCase().includes(keyword);
        visible ||= !box.hidden;
      }
      group.hidden = !visible;
      if (keyword) group.open = visible;
      any ||= visible;
    }
    noResult.hidden = any;
  }
  function change(key, value) {
    values[key] = value;
    if (key === 'preferHwDecode') {
      if (!value) values.preferDirectMediaCodec = ui.state.settings.preferDirectMediaCodec;
      const box = view.querySelector('[data-key=preferDirectMediaCodec] input');
      if (box) box.checked = values.preferDirectMediaCodec;
      filter();
    }
    if (key.startsWith('danmaku')) demo.update(values);
    ui.changed();
  }
  search.oninput = filter;
  for (const [name, specs] of Object.entries({ ...draft.fields, 'AI 配置': [] })) {
    const heading = t(name);
    const group = el('details', '', el('summary', '', icon(symbols[name]), heading, icon('next', 17)));
    group.open = ui.expanded?.has(name) ?? false;
    group.ontoggle = () => {
      if (!search.value) {
        ui.expanded ??= new Set();
        if (group.open) ui.expanded.add(name);
        else ui.expanded.delete(name);
      }
    };
    if (name === '弹幕') group.append(demo.screen);
    const boxes = specs.map((spec) => field(spec, values, change));
    if (name === 'AI 配置') boxes.push(aiSettings(ui));
    group.append(...boxes);
    if (name === '高级设置')
      group.append(hint('用于自托管媒体服务器的兼容性配置与连接调试。各项可单独修改，留空使用默认值。设备 ID 保持不变。请遵守服务器管理员的访问策略及相关服务条款。'));
    if (name === '视频') group.append(hint('切换 Skia 后，请强行停止应用再重新打开。'));
    if (name === '播放')
      group.append(
        hint(
          draft.device.platform === 'Apple TV'
            ? '仅用于 MPV，下次播放生效。预读超过 192 MiB 或回退超过 64 MiB 时使用临时磁盘缓存，空间不足时自动缩小。'
            : '下次播放时生效。存储空间不足时，播放器会自动调低缓存上限。',
        ),
      );
    sections.push({ group, heading, boxes });
    view.append(group);
  }
  demo.update(values);
  view.append(noResult);
  filter();
  return view;
}

function aiSettings(ui) {
  const { draft } = ui;
  const box = el('div', '');
  function refresh() {
    box.replaceChildren();
    const services = draft.services;
    for (const [index, s] of services.entries()) {
      const button = btn('', () => edit(index), 'row');
      button.append(el('span', 'grow', el('strong', '', s.name), el('small', '', s.model)), icon('next', 17));
      box.append(button);
    }
    box.append(btn('添加服务', () => edit(null), 'quiet wide', 'plus'));
    if (services.length) {
      const choose = select(
        services.map((_, i) => i),
        services.map((s) => s.name + ' · ' + s.model),
        0,
      );
      choose.onchange = () => {
        services.unshift(services.splice(choose.selectedIndex, 1)[0]);
        refresh();
        ui.changed();
      };
      box.append(el('label', 'field', t('翻译服务'), choose));
    }
    const langs = draft.languages;
    const target = select(langs, langs, draft.target);
    target.onchange = () => {
      draft.target = target.value;
      ui.changed();
    };
    box.append(el('label', 'field', t('默认目标语言'), target));
  }
  function edit(index) {
    const old = draft.services[index];
    const name = input(old?.name ?? 'OpenAI');
    const url = input(old?.url ?? 'https://api.openai.com/v1', { inputMode: 'url', maxLength: 8192 });
    const warning = hint('HTTP 不加密，仅支持通过回环 IP 连接本机无密钥服务。建议使用 HTTPS。');
    const updateWarning = () => (warning.hidden = !/^http:/i.test(url.value.trim()));
    updateWarning();
    const key = input(old?.key, { maxLength: 8192 });
    key.setAttribute('aria-label', 'API Key');
    const model = input(old?.model);
    const models = el('div', { hidden: true });
    const status = el('small', { role: 'status' });
    let keep = !!old?.configured && old?.key === undefined;
    key.placeholder = keep ? t('已配置，留空保留原密钥') : '';
    url.oninput = () => {
      updateWarning();
      keep = false;
      key.value = key.placeholder = '';
      models.hidden = true;
      status.textContent = '';
    };
    function read(fetching = false) {
      if (!name.value.trim() || !url.value.trim() || (!fetching && !model.value.trim())) {
        throw problem('请填写名称和模型');
      }
      return {
        ref: old?.ref,
        name: name.value.trim(),
        url: url.value.includes('://') ? url.value.trim() : 'https://' + url.value.trim(),
        model: model.value.trim(),
        configured: keep || !!key.value.trim(),
        ...(key.value.trim() || (old?.configured && !keep) ? { key: key.value.trim() } : {}),
      };
    }
    async function test(fetching) {
      const service = read(fetching);
      if (!fetching && !(await confirmAction('测试连接', hint('发送一条示例字幕，服务商可能收费。')))) return;
      const result = await ui.call(fetching ? 'aiModels' : 'aiTest', { service }, '正在测试连接…', true);
      if (fetching) {
        const list = result.models;
        const picker = select(list, list, list.includes(model.value) ? model.value : list[0]);
        picker.onchange = () => (model.value = picker.value);
        models.replaceChildren(label('选择模型', picker));
        models.hidden = false;
        if (!model.value) model.value = picker.value;
      }
      status.className = 'notice';
      status.textContent = t('连接成功');
    }
    const dialog = sheet(
      'API 服务',
      hint('填写包含版本路径的基础地址。修改地址会清空密钥。'),
      label('名称', name),
      label('服务地址', url),
      warning,
      secretField('API Key', key),
      label('模型', model),
      models,
      actions(
        btn('获取模型列表', () => test(true)),
        btn('测试连接', () => test(false)),
      ),
      status,
      actions(
        old &&
          btn(
            '删除',
            async () => {
              if (await confirmAction('删除服务', hint('保存后将从电视移除此服务。'), '删除', true)) {
                draft.services.splice(index, 1);
                dialog.close();
                refresh();
                ui.changed();
              }
            },
            'danger',
          ),
        btn(
          '完成',
          () => {
            const value = read();
            if (old) draft.services[index] = value;
            else draft.services.push(value);
            dialog.close();
            refresh();
            ui.changed();
          },
          'primary',
        ),
      ),
    );
    dialog.addEventListener('close', () => (key.value = ''));
  }
  refresh();
  return box;
}
