# Jellume 隐私政策与使用条款网站

双语静态网站，使用 Cloudflare Workers Static Assets，目标域名为 `jellume.altriayu.uk`。只上传生成的 `dist/`；不上传 Flutter 工程、配置凭据或用户资料。没有网站账号、表单、脚本、广告或主动设置的 Cookie。

站点包括[首页](https://jellume.altriayu.uk/)、[隐私政策](https://jellume.altriayu.uk/privacy)和[使用条款](https://jellume.altriayu.uk/terms)。公开开发者与邮箱已由运营者确认为 Altria Yu / `yualtria3@gmail.com`。2026-12-18 已将三页中英文修订发布到 Cloudflare，版本为 `7f04b99b-ecc1-4f53-acb2-33408b9b7a5a`。已通过 HTTPS 核对线上三页和站点地图与本地构建一致，双语目录锚点、日期及 404 响应正常。

## 本次修订与核对重点

- 本地隐私政策分别说明 Sentry 错误报告和 Android TV 卡顿报告。上方的线上核对记录对应此前发布的版本。发布新文案前，复核错误报告的逐次确认和失败重试、电视端默认关闭的卡顿开关和静默发送行为、IP 推断地区以及项目的保留和删除设置。
- Google Drive 可选登录的披露依据 [Google 登录说明](https://developers.google.com/identity/sign-in/ios/app-privacy) 和 iOS GoogleSignIn 10.1.0 的隐私清单。升级 SDK 时，复核账号信息、设备标识、分析用途和 IP 估算位置，并与应用读取邮箱和访问 `drive.appdata` 的行为分开说明。
- 各平台、各渠道的新版均免费。七天体验、永久解锁、订阅、恢复购买和 RevenueCat 仅作旧版说明。保留原交易权益与退款查询途径，不承诺自动退款或取消订阅。
- 媒体服务器与 WebDAV 默认使用 HTTPS。Jellyfin 和 Emby 的域名或公网 IP 仅在用户明确填写 HTTP 地址并逐个确认后才可使用 HTTP。授权只保存在本机，恢复备份后需要重新确认。WebDAV 和自定义弹幕服务仅允许局域网私有 IP 和回环 IP 使用 HTTP。AI 仅允许本机回环 IP 且无 API 密钥时使用 HTTP。发布前对照 `lib/core/network_policy.dart` 和实际发行版本核验。旧版规则可能不同。
- 对照各平台权限和功能，检查 AI 字幕、Trakt、在线字幕、弹幕、云备份、投屏、电视配对、Top Shelf 预览、文件分享、外部链接和 Android 自发行版更新说明。

## 内容与构建

- `scripts/build.mjs`：首页、隐私政策、使用条款及 404 页的中英文正文与 HTML 构建。
- `site.json`：经确认可公开的开发者名称、联系邮箱及政策更新日期。不是 Cloudflare 登录邮箱或凭据配置。
- `public/`：样式、安全响应头及 robots 文件。
- `wrangler.jsonc`：静态资源目录与自定义域名配置。
- 本地预览和发布均使用 `public/icon.png`，交付源码时需包含此文件。

在本目录运行：

```sh
npm ci
npm run build
npm run check
npm run dev
```

本地预览和发布共用同一份中英文正文和图标。构建会检查公开开发者名称和邮箱格式。`site.json` 中的 `homeUpdated`、`privacyUpdated` 和 `termsUpdated` 分别对应首页、隐私政策和使用条款的日期。修改正文时同步更新相应日期，核对页面和 `dist/sitemap.xml`。

`npm run check` 重新构建并运行 Wrangler dry-run，不发布。用 `npm run dev` 在 `http://127.0.0.1:8787` 检查首页、双语目录锚点、退款链接、Trakt 声明、窄屏排版和 404 页面。运营者核对商店披露和法律要求并确认发布后，再执行部署命令。

## Cloudflare CLI 部署

```sh
npx wrangler login
npx wrangler whoami
npm run deploy
```

需要登录能管理 `altriayu.uk` 区域及 Workers 的账号。首次部署会创建 `jellume-legal` Worker，并为 `jellume.altriayu.uk` 绑定 Custom Domain，由 Cloudflare 配置 DNS 和证书。部署前确认同名 Worker 和该域名没有需要保留的服务。Wrangler 凭据由官方 CLI 存于本机目录，不写入仓库。若要求覆盖其他现有服务，先检查其用途。

上线后检查 `https://jellume.altriayu.uk/`、`/privacy`、`/terms` 返回 HTTP 200，随机不存在路径返回 404，HTTPS 证书有效，并检查手机布局及中英文锚点。首次证书签发或 DNS 生效可能需要等待；部署命令成功不代表域名已可访问。

## Cloudflare 自动构建配置

需要自动部署时，可以在 Cloudflare Workers Builds 连接本仓库，设置：

| 字段 | 值 |
| --- | --- |
| Root directory | `legal-site` |
| Build command | `npm ci && npm run build` |
| Deploy command | `npx wrangler deploy` |
| Watch paths | `legal-site/**` |

构建环境的 Node.js 版本需满足 Wrangler 要求。本目录锁定 Wrangler 版本，并提交 `package-lock.json`。此说明不代表已连接远端 Git 仓库或启用自动构建。

## 商店资料

把部署好的隐私政策网址填进 App Store Connect 和 Google Play Console。使用条款继续放在网站上公开。更新网站正文后，用商店资料里填的网址检查线上内容，并对照客户端的实际行为核对商店披露内容。

提供 Trakt 功能的版本需在商店描述中保留以下英文声明，详见 [Trakt API 使用政策](https://developer.trakt.tv/docs/api-use-policy)。应用内声明位于「设置 → 通用 → Trakt」，官网声明位于 [Jellume 首页](https://jellume.altriayu.uk/#trakt)，数据处理说明见[隐私政策](https://jellume.altriayu.uk/privacy)。

Jellume uses Trakt but is not endorsed or certified by Trakt.
