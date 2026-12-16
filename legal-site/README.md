# Jellume 隐私政策与使用条款网站

双语静态网站，使用 Cloudflare Workers Static Assets，目标域名为 `jellume.altriayu.uk`。只上传生成的 `dist/`；不上传 Flutter 工程、配置凭据或用户资料。没有网站账号、表单、脚本、广告或主动设置的 Cookie。

2026-10-23 已通过 CLI 发布到 [首页](https://jellume.altriayu.uk/)、[隐私政策](https://jellume.altriayu.uk/privacy)和[使用条款](https://jellume.altriayu.uk/terms)。公开开发者与邮箱已由运营者确认为 Altria Yu / `yualtria3@gmail.com`。已验证公共 DNS 及真实 Cloudflare 端点的 HTTPS 200；本机代理存在建站前旧解析时，普通浏览器连接可能需等待缓存更新。远端 Git 自动构建尚未连接。

2026-10-25 已同步并发布中英文七天免费体验说明：Apple 确认零元领取后开始，连续 7×24 小时，不自动续费或扣费，恢复与重装不重置，到期后需手动买断。生产构建与 Wrangler dry-run 通过；首次发布出现 Cloudflare API 10013，重试成功，浏览器已核对在线条款更新日期和七天体验正文。

## 内容与构建

- `scripts/build.mjs`：首页、隐私政策、使用条款及 404 页的中英文正文与 HTML 构建。
- `site.json`：经确认可公开的开发者名称、联系邮箱及政策更新日期。不是 Cloudflare 登录邮箱或凭据配置。
- `public/`：样式、安全响应头及 robots 文件。
- `wrangler.jsonc`：静态资源目录与自定义域名配置。
- `../assets/branding/jellume-icon.png`：沿用应用现有 Logo。

在本目录运行：

```sh
npm ci
npm run build
npm run check
npm run dev
```

生产构建要求 `site.json` 已填写确认公开的开发者名称和有效联系邮箱；缺少时失败，防止误发布占位联系信息。内容应随应用实际功能更新，并由运营者核对适用的商店披露及法律要求。仅本地排版预览可以执行 `node scripts/build.mjs --preview`，页面会显示草稿提示，不应发布该产物。`npm run deploy` 会重新执行生产构建，不能跳过上述校验。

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
| Watch paths | `legal-site/**` 和 `assets/branding/jellume-icon.png` |

构建环境需要能读取整个仓库中的品牌资源，且 Node.js 版本满足 Wrangler 要求。本目录锁定 Wrangler 版本，并提交 `package-lock.json`。此说明不代表已连接远端 Git 仓库或启用自动构建；本次以 CLI 直接部署为目标。

## 商店资料

把部署好的隐私政策网址填进 App Store Connect 和 Google Play Console。使用条款继续放在网站上公开。更新网站正文后，用商店资料里填的网址检查线上内容，并对照客户端的实际行为核对商店披露内容。

提供 Trakt 功能的版本需在商店描述中保留以下英文声明，详见 [Trakt API 使用政策](https://developer.trakt.tv/docs/api-use-policy)。应用内声明位于「设置 → 通用 → Trakt」，官网声明位于 [Jellume 首页](https://jellume.altriayu.uk/#trakt)，数据处理说明见[隐私政策](https://jellume.altriayu.uk/privacy)。

Jellume uses Trakt but is not endorsed or certified by Trakt.

`site.json` 中的 `privacyUpdated` 单独控制隐私政策和首页的更新日期，使用条款沿用 `updated`。2026 年 12 月的 Trakt 网站更新保留了当时线上版本的购买和使用条款。仓库里的免费版文案与线上版本有差异，下次整站部署前请核对发布计划。
