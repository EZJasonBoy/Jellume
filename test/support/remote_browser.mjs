import { strict as assert } from 'node:assert';
import { mkdir } from 'node:fs/promises';
import { createRequire } from 'node:module';
const { chromium, webkit } = createRequire(import.meta.url)(process.env.JELLUME_PLAYWRIGHT);
let input = '';
for await (const chunk of process.stdin) input += chunk;
const { target, media } = JSON.parse(input);
const browser = process.env.JELLUME_WEBKIT
  ? await webkit.launch({ headless: true })
  : await chromium.launch({ channel: 'chrome', headless: true });
const page = await browser.newPage({
  locale: 'zh-CN',
  colorScheme: 'dark',
  isMobile: true,
  hasTouch: true,
  viewport: { width: 390, height: 844 },
});
page.setDefaultTimeout(20000);
const errors = [];
page.on('pageerror', (error) => errors.push(error.message));
page.on('response', (r) => {
  if (r.status() >= 400) errors.push(new URL(r.url()).pathname + ' ' + r.status());
});
page.on('request', (request) => {
  if (request.url().includes('#') || request.postDataBuffer()?.includes('test-secret'))
    errors.push('unsafe request');
});
const button = (name) => page.getByRole('button', { name, exact: true }).last();
const tap = (name) => button(name).click();
const clickText = (text) => page.getByText(text, { exact: true }).last().click();
const fill = (label, value) => page.getByLabel(label, { exact: true }).last().fill(value);
const screenshot = async (name) => {
  if (process.env.JELLUME_WEB_PREVIEW) {
    await mkdir('.tmp/remote-tv', { recursive: true });
    await page.screenshot({ path: '.tmp/remote-tv/' + name + '.png' });
  }
  assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
};
const save = async () => {
  await page.locator('footer .primary').click();
  await tap('保存并同步到电视');
  await page.locator('footer').waitFor({ state: 'hidden' });
};
try {
  const initial = await page.request.get(new URL(target).origin, {
    headers: { 'Accept-Language': 'en-US' },
  });
  assert.match(await initial.text(), /Scan the QR code on your TV again\./);
  // Dropping a module must leave a recovery hint and an unused pairing key.
  await page.route('**/services.mjs', (route) => route.abort(), { times: 1 });
  await page.goto(target);
  await page.getByText('加载失败', { exact: true }).waitFor();
  await page.getByText('请重新扫描电视上的二维码', { exact: true }).waitFor();
  assert.equal(new URL(page.url()).hash, '');
  await page.goto('about:blank');
  await page.goto(target);
  await button('添加服务器').waitFor();
  assert.equal(new URL(page.url()).hash, '');
  await screenshot('empty');
  await tap('添加服务器');
  await fill('名称', '临时名称');
  await fill('服务器地址', media + '/proxy/web/index.html#!/home');
  await fill('用户名', 'tester');
  await fill('密码', 'test-secret');
  await tap('测试连接');
  await page.locator('dialog .notice').waitFor();
  assert.equal(await page.getByLabel('服务器地址', { exact: true }).inputValue(), media + '/proxy');
  assert.equal(await page.getByLabel('密码', { exact: true }).inputValue(), '');
  await fill('名称', '家庭媒体库');
  await screenshot('form');
  await tap('再添加一个连接');
  await page.getByLabel('服务器类型').last().selectOption('emby');
  await fill('名称', '第二个连接');
  await fill('服务器地址', media + '/proxy');
  await fill('用户名', 'second');
  await tap('再添加一个连接');
  await tap('移除此项');
  await tap('测试全部连接');
  await page.getByText('服务器拒绝登录，请检查账号权限或设备授权（HTTP 403）').waitFor();
  assert.equal(await page.locator('dialog .notice').count(), 1);
  assert.equal(await page.getByText('private-response-text').count(), 0);
  await screenshot('batch');
  await tap('完成');
  await tap('服务器操作 · 家庭媒体库');
  await tap('复制服务器配置');
  assert.equal(await page.getByLabel('名称', { exact: true }).inputValue(), '家庭媒体库');
  assert.equal(await page.getByLabel('服务器地址', { exact: true }).inputValue(), media + '/proxy');
  assert.equal(await page.getByLabel('用户名', { exact: true }).inputValue(), '');
  assert.equal(await page.getByLabel('密码', { exact: true }).inputValue(), '');
  await tap('关闭');
  await tap('服务器操作 · 第二个连接');
  await tap('上移');
  const grips = page.locator('.grip');
  const first = await grips.first().boundingBox();
  const last = await grips.last().boundingBox();
  await page.mouse.move(first.x + 8, first.y + 8);
  await page.mouse.down();
  await page.mouse.move(last.x + 8, last.y + last.height - 1, { steps: 8 });
  await page.mouse.up();
  assert.equal(await page.locator('.server strong').first().innerText(), '家庭媒体库');
  await tap('服务器操作 · 第二个连接');
  await tap('设为当前服务器');
  await screenshot('servers');
  await save();
  await tap('设置');
  await screenshot('settings');
  await clickText('网络设置');
  const proxyType = page.getByRole('combobox', { name: '代理类型' });
  const proxyUrl = page.getByLabel('代理地址', { exact: true });
  const useProxy = page.getByLabel('开启代理', { exact: true });
  assert.equal(await useProxy.isDisabled(), true);
  await proxyType.selectOption('socks5');
  await proxyUrl.fill('127.0.0.1:7890');
  await useProxy.check();
  await proxyUrl.fill('http://name@127.0.0.1');
  assert.equal(await useProxy.isChecked(), false);
  assert.equal(await useProxy.isDisabled(), true);
  assert.equal(await proxyUrl.evaluate((field) => field.matches(':invalid')), true);
  await proxyUrl.fill('https://proxy.invalid:7890');
  assert.equal(await proxyType.inputValue(), 'https');
  await proxyType.selectOption('socks5');
  assert.equal(await proxyUrl.inputValue(), 'socks5://proxy.invalid:7890');
  await proxyUrl.fill(media);
  assert.equal(await proxyType.inputValue(), 'http');
  await useProxy.check();
  await screenshot('network');
  await clickText('高级设置');
  const ua = page.getByLabel('自定义 UA', { exact: true });
  const identity = page.locator('details').filter({ has: ua });
  assert.equal(await identity.locator('select').count(), 0);
  assert.equal(await identity.getByRole('textbox').count(), 4);
  const networkWarning = identity.getByRole('checkbox', { name: '网络', exact: true });
  assert.equal(await networkWarning.isChecked(), false);
  assert.match(await ua.getAttribute('placeholder'), /^Jellume\//);
  await ua.fill('无效');
  await tap('更多');
  assert.equal(await ua.evaluate((control) => control.matches(':invalid')), true);
  await ua.fill('  TV/1.0 (Browser)  ');
  await fill('客户端名称（Client）', 'Web Test');
  await fill('设备名称（Device）', '客厅');
  await fill('客户端版本（Version）', '4.5.6');
  await clickText('播放');
  const limit = page.locator('input[type=number]').first();
  const savedLimit = await limit.inputValue();
  await limit.fill('8193');
  await tap('更多');
  assert.equal(await limit.evaluate((control) => control.matches(':invalid')), true);
  await limit.fill(savedLimit);
  await page.locator('[data-key="forwardSeconds"] input').evaluate((el) => {
    el.value = 35;
    el.dispatchEvent(new Event('input'));
  });
  await clickText('弹幕');
  await page.locator('[data-key="danmakuEnabled"] input').check();
  await page.locator('.danmaku').scrollIntoViewIfNeeded();
  await screenshot('danmaku');
  await clickText('AI 配置');
  await tap('添加服务');
  await fill('服务地址', media + '/v1');
  await tap('获取模型列表');
  await page.getByLabel('选择模型').waitFor();
  await tap('测试连接');
  await tap('确认');
  await page.locator('dialog .busy').waitFor({ state: 'hidden' });
  await page.locator('dialog .notice').waitFor();
  await tap('完成');
  await save();
  await tap('服务器');
  await tap('服务器操作 · 第二个连接');
  await tap('删除连接');
  await tap('删除');
  await save();
  await tap('更多');
  await screenshot('more');
  await tap('Trakt');
  if (await page.getByLabel('Trakt Client ID').count()) await fill('Trakt Client ID', 'synthetic-app-id');
  await tap('连接 Trakt');
  await page.getByText('ABCD1234').waitFor();
  await page.getByText('Test account').waitFor({ timeout: 15000 });
  const enabled = page.getByLabel('为当前服务器账号开启同步');
  if (!(await enabled.isChecked())) await enabled.check();
  await page.getByLabel('向 Trakt 记录观看进度').uncheck();
  await page.getByLabel('从 Trakt 续播').check();
  await tap('保存');
  await tap('立即同步');
  await page.locator('dialog .busy').waitFor({ state: 'hidden' });
  await tap('断开连接');
  await tap('断开连接');
  await button('连接 Trakt').waitFor();
  await tap('关闭');
  await tap('本地缓存');
  await tap('清空图片缓存');
  await tap('确认');
  await page.getByText('0.00 MiB').waitFor();
  await tap('关闭');
  await tap('云端备份');
  await page.getByLabel('备份位置').selectOption('webDav');
  await fill('WebDAV 目录', media + '/dav');
  await fill('WebDAV 账号', 'user');
  await fill('WebDAV 密码', 'test-secret-dav');
  await fill('加密口令（至少 10 字符）', 'test-secret-pass');
  await tap('预览并上传');
  await tap('确认');
  await page.getByText('加密配置已上传').waitFor({ timeout: 35000 });
  // Session verification during restore must use the incoming identity.
  await tap('设置');
  if (!(await proxyUrl.isVisible())) await clickText('网络设置');
  assert.equal(await useProxy.isChecked(), true);
  await proxyUrl.fill('');
  assert.equal(await useProxy.isDisabled(), true);
  if (!(await ua.isVisible())) await clickText('高级设置');
  await ua.fill('');
  await fill('客户端名称（Client）', '');
  await fill('设备名称（Device）', '');
  await fill('客户端版本（Version）', '');
  await save();
  await tap('更多');
  await tap('云端备份');
  await fill('WebDAV 密码', 'test-secret-dav');
  await fill('加密口令（至少 10 字符）', 'test-secret-pass');
  await tap('预览并恢复');
  await button('确认').waitFor({ timeout: 35000 });
  await tap('确认');
  await page.getByText('备份已恢复').waitFor({ timeout: 35000 });
  await page.setViewportSize({ width: 320, height: 568 });
  await page.emulateMedia({ colorScheme: 'light' });
  await tap('设置');
  if (!(await proxyUrl.isVisible())) await clickText('网络设置');
  assert.equal(await useProxy.isChecked(), true);
  assert.equal(await proxyUrl.inputValue(), media);
  if (!(await ua.isVisible())) await clickText('高级设置');
  assert.equal(await ua.inputValue(), 'TV/1.0 (Browser)');
  await page.locator('input[type=search]').fill('音轨');
  await screenshot('narrow');
  await tap('更多');
  await tap('结束远程配置');
  await tap('断开连接');
  await page.getByText('远程配置已结束').waitFor();
  assert.deepEqual(errors, []);
} catch (error) {
  console.error(errors, await page.locator('dialog h2, dialog .busy, dialog .hint').allTextContents());
  console.error(String(error).split('Call log')[0]);
  process.exitCode = 1;
} finally {
  await browser.close();
}
