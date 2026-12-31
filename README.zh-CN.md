<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong>
</p>

<p align="center">
  <img src="assets/branding/jellume-icon.png" alt="Jellume 应用图标" width="96">
</p>

<h1 align="center">Jellume</h1>

<p align="center">
  在手机、平板和电视上观看你的 Jellyfin 和 Emby 媒体库。
</p>

<p align="center">
  <a href="https://apps.apple.com/app/id6826261856"><strong>App Store</strong></a> ·
  <a href="https://play.google.com/store/apps/details?id=app.altriayu.jellume.play"><strong>Google Play</strong></a> ·
  <a href="https://github.com/eater-altria/Jellume/releases/latest"><strong>下载 Android APK</strong></a>
</p>

<p align="center">
  <a href="https://testflight.apple.com/join/mhN9Z3Xh">加入 TestFlight 测试</a> ·
  <a href="https://play.google.com/apps/testing/app.altriayu.jellume.play">Google Play 测试版</a>（<a href="https://groups.google.com/g/jellume-test">请先加入测试群组</a>）
</p>

<p align="center">
  <a href="#主要功能">主要功能</a> ·
  <a href="#界面预览">界面预览</a> ·
  <a href="#开始使用">开始使用</a> ·
  <a href="#开发与构建">开发与构建</a>
</p>

## 主要功能

- **媒体搜索** · 输入字母或关键词，在当前服务器搜索电影、剧集、合集、单集和音乐专辑。
- **媒体库管理** · 切换 Jellyfin 和 Emby 服务器及账号，按类型、风格或标签筛选，管理收藏和观看状态，导出海报长图。
- **追剧与续播** · 按剧查看观看记录，跨季连播，跳过片头片尾，或设置本集播完即停。
- **[Trakt](#trakt)** · 按服务器账号开启观看记录同步，跨设备、跨服务器续播。进度冲突时，可选择沿用服务器或 Trakt 的进度，也可从头播放。
- **资源** · 在详情页比较分辨率、动态范围、音频格式、文件大小和码率。选择卡片或打开「全部」切换版本。徽章依据服务器元数据显示，图片来自本地打包的 [Nuvio Badge Kit](https://github.com/jyotiprakash101/nuvio-badge-kit)（[MIT 许可](assets/badges/LICENSE)）。动态范围未知时不显示对应徽章。
- **播放与画质** · 切换媒体版本、原画与转码码率、章节和音轨。手机和平板可分别设置 Wi-Fi 和蜂窝网络的默认画质。
- **播放偏好** · 按整部剧记住音轨和倍速，按季记住单字幕、双字幕或关闭字幕的选择。
- **[在线字幕搜索](#在线搜索字幕)** · 用中英文片名或季集号搜索迅雷字幕，按语言、格式和时长挑选，下载后直接加载。
- **[自动字幕对齐](#字幕时间轴校准)** · 参考其他字幕校正时间偏移和逐渐累积的误差，可开启下载后自动对齐，也可手动微调并应用到整季。
- **[AI 字幕翻译](#ai-字幕翻译)** · 接入兼容 OpenAI 的服务，为主副字幕分别指定目标语言，优先翻译正在看的片段。可按季开启自动翻译，手机和平板支持导出 SRT。
- **弹幕** · 从服务器插件、弹弹play 兼容 API 或 XML、JSON 文件加载，调节字号、透明度、显示区域和时间偏移。
- **手势与投屏** · 手机和平板支持滑动快进快退、调节亮度和音量、长按变速、视频截图及 DLNA 投屏。兼容的 Android 设备还支持画中画。
- **电视体验** · Android TV 和 Apple TV 支持遥控器导航、选集和切换字幕，可用手机扫码配置服务器与播放设置。
- **加密备份** · 通过 iCloud、Google Drive 或 WebDAV 备份和恢复服务器连接与设置，跨 Apple 和 Android 设备可用 WebDAV。
- **界面与语言** · 提供玻璃界面、深浅主题和高对比度模式，支持简体中文、繁体中文、英语和日语。

## 界面预览

| 首页 | 服务器 | 观看记录 | 设置 |
| :---: | :---: | :---: | :---: |
| ![Jellume 首页的精选推荐与继续观看](assets/readme/home.jpg) | ![Jellume 的 Jellyfin 和 Emby 连接列表](assets/readme/servers.jpg) | ![Jellume 的观看记录与已看状态](assets/readme/history.jpg) | ![Jellume 的分类设置页](assets/readme/settings.jpg) |

## Star History

<a href="https://www.star-history.com/?type=date&repos=eater-altria%2FJellume">
 <picture>
   <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/chart?repos=eater-altria/Jellume&type=date&theme=dark&legend=top-left" />
   <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/chart?repos=eater-altria/Jellume&type=date&legend=top-left" />
   <img alt="Star History Chart" src="https://api.star-history.com/chart?repos=eater-altria/Jellume&type=date&legend=top-left" />
 </picture>
</a>

## 开始使用

Jellume 目前免费，提供 iOS 和 Android 客户端，用 Flutter 开发，通过 media_kit / mpv 播放。使用前请准备自己的 Jellyfin 或 Emby 服务器和账号。移动端可以独立运行和构建，不依赖桌面参考项目。

[官网](https://jellume.altriayu.uk/)、[隐私政策](https://jellume.altriayu.uk/privacy)和[使用条款](https://jellume.altriayu.uk/terms)均提供中英文版本。源码和发布说明见 [legal-site](legal-site/README.md)。

1. 打开「服务器 → 添加服务器」，选择 Jellyfin 或 Emby。
2. 输入服务器地址并登录。使用反向代理时，地址需要保留部署路径前缀。
3. 从首页的「继续观看」、媒体库或搜索结果进入详情页，即可播放。

在「设置 → 关于」查看当前安装的应用版本、构建号和开发者信息。选择「查看仓库」可打开 [Jellume 的 GitHub 仓库](https://github.com/eater-altria/Jellume)，选择「加入讨论组」可打开 [Telegram 群组 @AltriaJellume](https://t.me/AltriaJellume)。如果设备无法打开链接，可以用手机扫描弹出的二维码。

仅 Android Direct 手机、平板和电视在「关于」中提供「检查更新」。点击后，应用向 GitHub 查询最新正式版，按构建号判断是否有更新。选择「下载并安装」后，应用会根据设备架构下载 ARM64 或 ARMv7 安装包，核对 SHA-256、包名、签名和构建号，再打开系统安装界面供你确认。首次安装时，按提示允许 Jellume 安装应用，返回后继续。下载过程中可以取消。如果检查、下载或安装失败，可以选择「前往 GitHub 下载」手动获取安装包。

如果 Android 电视没有单独为应用授权的页面，Jellume 会检查「安装未知来源应用」的全局开关。需要授权时，应用会尝试打开安装来源列表、电视安全设置或系统设置首页。可用入口取决于电视固件。授权后返回应用，在系统安装界面确认更新。

首页轮播最多展示 10 项。手机和平板可以左右滑动切换，点按封面打开详情。电视首页轮播约占屏幕高度的 60%，横版剧照铺满轮播区，片名和评分在左下角，轮播指示点在右下角。用遥控器聚焦轮播后，按左右键切换，按确认键打开详情。

### 资源徽章

打开「设置 → 列表 → 资源徽章」。默认内置 Obsidian，首次使用无需联网。可选择 Obsidian、Prism、Neon、Cinema 或 Liquid，也可填写自定义 Nuvio 徽章包地址。点击「保存并预载」下载或刷新图标。应用按 `filters` 中已启用条目的 `id` 或 `name` 匹配 `imageURL`。也支持 `{"4K":"4k.webp","HDR10":"hdr10.png"}` 这样的简单映射。相对路径以 JSON 地址为基准。

请使用 HTTPS 地址，或使用局域网 IP 的 HTTP 地址。只下载应用支持的 20 类徽章。JSON 文件和每张静态图片分别限制为 1 MiB，图片最大为 2048 × 1024。刷新失败时保留上一套徽章。详情页只读本地文件，缺图时使用内置图标。地址与图片仅保存在当前设备上。若 tvOS 清除了缓存，请重新预载。点击「恢复内置徽章」可移除下载的徽章包。

### 功能一览

| 功能 | 支持内容 |
| --- | --- |
| 首页收藏 | 「Favourite」位于「接下来」和「最新」之间，用竖版海报展示当前账号收藏的电影、剧集和单集。长按海报可移出收藏，或标记为已观看、未观看。没有收藏时隐藏这一栏。 |
| 媒体库 | 在多个服务器间切换，按类型、风格或标签筛选媒体，管理收藏和观看状态。在音乐库中点开专辑可查看曲目。在影视库中打开「更多操作 → 导出海报长图」，可按指定部数导出 JPEG 或 PNG。 |
| 观看记录 | 按最近观看时间排列电影和电视剧，两者都使用竖版海报。同一部电视剧只出现一次，并显示首播年份和最近看过的季集。点开后可以查看该剧已看过的单集、季集号和横版封面。 |
| 跳过片头片尾 | 在「播放界面」开启「显示跳过片头片尾按钮」（默认关闭）。片头、片尾分别优先使用 Jellyfin 媒体片段或 Emby 章节标记，其次识别明确的章节名。缺少这些信息时，可在剧集的「播放设置」中设置本季从开头或结尾计算的秒数，0 秒停用。仅在对应时段显示右下角按钮，按下才跳转。电视隐藏底栏时可按上键选中按钮、下键返回。 |
| 播放 | 支持续播、同步播放进度、切换媒体版本与码率、倍速、章节、音轨、字幕和切集。直接播放原片时，即使服务器为同一轨道提供了字幕提取地址，也能切换内嵌字幕轨。 |
| 手势与小窗 | 手机和平板上，长按左半屏以 0.5x 播放，长按右半屏以 2.0x 播放。长按时在画面中间偏上显示倍率，松手后恢复原速。默认倍率可在手势设置中调整。横向滑动快进或快退，在左、右半屏上下滑动分别调节亮度和系统媒体音量。Android 8.0 及以上且支持画中画的设备可以手动开启小窗。 |
| 弹幕与界面 | 通过服务器插件、自定义 API 或 XML / JSON 文件载入弹幕。手机使用底部导航，平板使用侧栏。支持简体中文、繁体中文、日语、英语和深浅主题，开启高对比度模式时会自动回退玻璃效果。 |

在 iPhone Duo 内屏上，播放器按钮用于进入或退出全屏。进入全屏后，系统状态栏会隐藏，主屏幕指示条也会自动隐藏。屏幕方向仍由系统管理。「开始播放时全屏」在内屏会直接进入全屏，在外屏仍沿用横屏播放。关闭播放器后，系统界面会恢复显示。

在 iPhone Duo 上，UIKit 提供垂直导航区域时，主导航标签会移到系统指定的一侧。

在 iOS 27.1 的 iPhone Duo 模拟器上，已经验证了合上、半折和完全展开三种状态。半折时，进度条和媒体库海报会避开折痕，播放设置和媒体库排序面板会在触发按钮所在的那一侧打开。开合后，搜索词、滚动位置和当前播放会话都会保留。Duo 真机还没有验收。

播放远程 STRM 时，在「服务器」页打开对应 Emby 连接的「… → STRM 播放方式」。每个连接在本机独立保存设置，下次打开原画视频时生效。默认使用「自动」。在 Android TV 上，如果 Emby 将所选版本标记为远程片源，并支持直接传输原片，播放器会优先通过服务器播放。收到媒体数据前，如果连接失败、超时或服务器返回 HTTP 404、5xx，可以改用符合条件的直链。服务器鉴权或 TLS 校验失败时会停止尝试。其他情况下，「自动」优先使用直链，直链不可用或收到媒体数据前直连失败时改由 Emby 中转。起播后拖动或重试都沿用已选路径，不会自动转码。「仅服务器中转」始终通过 Emby 播放。「仅直链」在直链不可用或连接失败时提示错误。

直连会让片源服务看到你的出口 IP 地址。客户端在跳转前后使用同一个 User-Agent，不发送 Emby 鉴权头。不含 Emby 凭据的 STRM 直链可使用 HTTP 或 HTTPS。无需单独授权 HTTP 的服务器仍支持原画 302 跳转到公网 HTTP 地址。已校验的域名兼容系统 TUN 代理的 Fake IP（`198.18.0.0/15`，如 Surge、Clash 等）。需要其他请求头，或指向回环地址、链路本地地址及其他内网 IP 的链接仍无法直连。如果只有服务器能访问片源，可以选择「仅服务器中转」。播放进度和字幕仍由 Emby 管理。该设置不影响普通本地文件、固定码率、Jellyfin 和 DLNA 投屏。

Android、Android TV 和 iPhone/iPad 使用 mpv 在本地解码原片，TrueHD 音轨可以解码为 PCM。自动选轨时，如果 TrueHD 解码失败，播放器会尝试同语言的兼容音轨。如果手动选择的音轨无法解码，播放器会提示更换音轨，或手动选择固定码率。PCM 输出的声道数取决于设备，Atmos 对象渲染和原始码流直通需要单独验证。

这些设备开启「优先硬件加速」时，mpv 会先尝试在播放中切换到软解。如果解码报错后视频轨仍被停用或播放器已空闲，客户端会用软解重新打开同一播放地址一次，恢复进度、暂停状态、音轨和字幕。重试沿用当前码率和服务端会话，不修改硬件加速偏好。单独的网络或音频错误不会触发视频重试。

手机和平板使用 mpv 播放原片时，网络等待时间为 45 秒。原片中转和服务器字幕下载最多跟随 5 次 HTTP(S) 跳转，跨域时移除媒体服务器的认证头和查询参数中与当前令牌相同的值。DLNA 投屏仍不跟随跳转。

固定码率播放时，客户端通过本机回环地址中转 HLS 转码流。中转逐层检查清单中的地址，把子清单和分片改写为本次播放专用的本地路径。跨域请求不附带媒体服务器凭据。中转不支持内容引导（`EXT-X-CONTENT-STEERING`）和变量定义（`EXT-X-DEFINE`），遇到包含任一标签的清单会拒绝播放。

服务器返回有效的 HTTP 206 字节范围后，如果连续 8 秒没有数据或服务器提前断开连接，中转会从第一个未收到的字节开始续传，先读取最多 512 KiB，再恢复连续传输。每个请求最多重试两次。拖动进度条时，如果播放器已断开旧连接，中转会停止重试原来的片段。服务器忽略范围请求、返回的范围不符或文件标识发生变化时，无法保证续传成功。

### 追剧与续播

播放电视剧时，在手机、平板、Android TV 或 Apple TV 上打开「更多播放设置 → 剧集」，就能查看当前季的剧集。列表自动定位到正在播放的一集，显示每集的封面、集号和标题。选中另一集即可切换，电视上按返回键可回到「剧集」入口。关闭「显示预览图片」后，列表只显示文字。选集范围不影响跨季连播。

详情页和「查看全部」每次向服务器请求 24 集，滑动或用遥控器移到列表末尾附近时再加载下一页。后续请求失败时，已加载的剧集仍可浏览，点击「重试」会从失败的那一页继续。

开启智能续播后，详情页还会在后台每次读取 100 条不含图片的剧集记录，直到查完整部剧。首屏可以先浏览，续播按钮要等跨季查询结束才能确定播放哪一集。如果续播目标尚未出现在已加载的列表里，仍可用顶部按钮直接播放。开始滑动或把焦点移到剧集卡片后，后台查询不会再自动切季或移动列表。

「智能续播与自动连播」默认开启，可在播放设置中关闭。剧集详情按观看记录定位。播完后可立即播放下一集、取消 10 秒倒计时，或提前在播放器中选择「本次播完停止」。跨季连播依赖服务器提供的剧集编号，跳过第 0 季和缺少季集号的内容。

开启智能续播后，如果播放进度上报失败，本机会为每个服务器账号分别保留最多 50 条待补传记录。应用启动、回到前台或切换账号时会检查当前账号的记录，前台有待补传记录时每分钟重试一次。补传前会先查询服务器。如果服务器已标记看完、进度相同或更靠后，或上次播放时间更新，就保留服务器记录。服务器没有提供上次播放时间时，无法仅凭进度识别其他设备上最近从头重看的情况。

### 在线搜索字幕

播放时打开「字幕 → 搜索字幕」，确认或修改自动填入的片名，再点击搜索。可以用中文或英文片名搜索。搜剧集时建议加上季集号，例如 `示例剧.S01E03` 或 `Demo.S01E03`，只搜剧名可能会找到合辑或剧场版。根据语言、格式、字幕时长和文件名选好版本，点选后就会直接加载。SRT、ASS 和 SSA 字幕都支持双字幕和 AI 翻译。应用会先按 UTF-8 读取，失败后再根据语言标记尝试 GBK 或 Big5。Apple TV 会把下载的字幕转成 SRT，不保留特效和排版。

在线搜索不需要登录，也不需要 API Key。搜索面板会提示搜索词将发送给迅雷，请仅下载和使用有权使用的字幕。提交搜索后才会发送关键词，选定结果后才会下载字幕。请求不会附带媒体服务器的凭据。字幕只用于本次播放，不会写回媒体库。搜索结果取决于第三方的收录情况和接口是否可用。

### 手机和平板播放控件

顶部的关闭按钮、网速和电量显示区以及底部控制栏都使用毛玻璃背景，能透出视频画面的颜色。开启高对比度后，这些控件改用实色背景。进度条悬浮在控制栏上方，背后的视频画面保持清晰。

控制栏左侧控制播放，右侧提供字幕、弹幕和播放设置等操作。屏幕较窄时，全屏按钮固定在右端。竖屏下，如果左侧还能放下三个播放按钮，「…」也会固定在全屏按钮旁，方便随时选集。其余按钮可以横向滑动。打开播放设置后，顶部和底部控件会暂时隐藏。宽屏横放时，设置从右侧展开，竖屏时从底部展开。进入子菜单后，返回可回到上一级原来的滚动位置。

在「设置 → 播放界面 → 移入更多播放设置」中，可以分别把字幕、弹幕和小窗播放移到「…」菜单顶部。三项默认关闭，关闭后恢复原来的布局。窄屏下仍可从菜单打开字幕。小窗播放只在支持画中画的 Android 移动设备上显示，电视端只能调整字幕和弹幕。

### 剧集播放偏好

播放器在本机按服务器和账号记住整部剧的音轨与手动选择的倍速。长按临时变速不会改写偏好。字幕按季记忆，包括关闭字幕、单条字幕和主副字幕组合。「记住选择的音轨」和「记住选择的字幕」仍分别控制对应的记忆功能。跨集时按语言、轨道名、字幕组和简繁等特征匹配，无法唯一匹配时沿用原有选轨规则。导入或在线搜索的字幕文件只用于本次播放。

AI 字幕会记住本季所选的服务和目标语言。默认只在翻译面板中回填配置。勾选「允许本季自动翻译」并点「应用」后，播放本季其他集时，匹配的字幕会自动发送给该服务，可能产生费用。服务配置变更或字幕无法匹配时不会自动发送。取消勾选并应用可停止后续自动翻译，当前集仍会翻译。选择普通字幕或关闭字幕也会替换本季的翻译偏好。

播放 Jellyfin 远程 STRM 时，客户端优先用当前版本的原始 `.strm` 路径匹配外挂字幕。只有远程播放地址时，字幕列表采用 Jellyfin 为该版本关联的字幕。关闭外挂字幕后，这些字幕仍会隐藏。当 Jellyfin 返回共享文件路径时，客户端通过服务器的字幕接口加载文件，无需直接访问 SMB 共享。

首次播放时，如果使用自动选择且没有正在显示的内嵌字幕，播放器会加载默认外挂字幕。没有默认轨道时，加载第一条符合条件的外挂字幕。已记住的选择、语言偏好和关闭字幕的设置仍然生效。「外挂字幕规则」控制列表中显示哪些轨道。

### 字幕时间轴校准

播放时打开「字幕 → 字幕时间轴校准」。面板打开时底部控制栏会自动隐藏，关闭后恢复显示。两种调整可以叠加，都不会修改原字幕文件或服务器数据。

**手动延迟**适合字幕始终提前或滞后相同时间的情况。字幕比对白晚就点减号，比对白早就点加号。每次可调 0.1 秒、1 秒或 5 秒，立即生效，可累加。主副字幕一起调整，切换字幕轨时保留偏移。点「归零」只清除手动延迟。偏移默认只用于本次播放，点「应用到本季」可让其他集沿用，归零后再点一次可清除本季设置。

**自动校准**适合只调整一条字幕，或字幕逐渐偏离对白的情况。使用双字幕时，先选要调整的轨道。点「自动校准字幕」后，播放器优先参考同一视频的其他内嵌文本字幕，也会尝试符合条件的外挂字幕。查看参考源、偏移、倍率、分段数和匹配度后，点「应用」或「取消」。结果仅用于本次播放，可点「撤销校准」还原。导出译文时，SRT 会采用该轨自动校准后的时间，不含手动延迟。

在「字幕 → 搜索字幕」中，「下载后自动校准」默认关闭。开启后，下载的字幕只有在匹配度达到 85% 时才会自动应用校准，否则保留下载时的时间轴。匹配度反映时间分布的相似程度，不能保证字幕与对白同步。

自动校准需要能读取的 SRT、WebVTT、ASS 或 SSA 文本字幕，不支持图片字幕。烧录在画面里的字幕也无法手动调整。算法可尝试修正 ±60 秒内的偏移、时间倍率和局部分段偏移。对白太少、参考字幕本身错位或剪辑差异过大时，可能找不到可靠匹配或出现误差。

**音频参考仍属试验功能。** 找不到可靠的参考字幕时，手动校准和「下载后自动校准」都可以尝试在设备上分析人声。播放器通过 HTTP Range 读取所选版本的静态原片，在本地解码为 8 kHz 单声道 PCM，不请求服务端音视频转码。音频匹配不支持分段校准。

此功能仅适用于 Jellyfin 或 Emby 上原画播放、时长 1 分钟至 24 小时且只有一条内置音轨的 MP4、M4V、MOV、MKV 或 WebM 点播文件。取样会额外消耗流量，每次最多分析 4 段，每段最多 24 秒。所有片段共用 96 MiB 的原片读取预算，取样超过 30 秒会停止网络读取。服务器重定向、不支持分段读取、本地解码失败或匹配不可靠时，播放器保留原字幕时间。

[本地音频校准测试](integration_test/local_pcm_native_test.dart) 已在 iOS、Android 手机、Android TV 和 tvOS 模拟器上通过。测试使用合成的 MP4 和 MKV 文件，检查 AAC 解码和重采样，并用一段双声道 MP4 验证能否校正 2.4 秒的字幕延迟。真实对白、其他音频编码和实际服务器兼容性仍需验证。

Jellume 使用 Dart 改写了 [FFsubsync](https://github.com/smacke/ffsubsync) 的时间轴匹配算法。原项目版权归 Stephen Macke 所有（2019 年），采用 [MIT 许可证](lib/player/subtitle_sync/LICENSE.ffsubsync)。

### AI 字幕翻译

在「设置 → AI 配置」添加兼容 OpenAI Chat Completions 的服务，填写包含版本路径的基础地址、密钥和模型。可以获取模型列表或手动填写模型。测试连接会发送一条示例字幕。远程服务需要 HTTPS，只有本机回环 IP 允许不带密钥使用 HTTP。

播放时打开「字幕 → AI 字幕翻译」，分别选择下方主字幕和上方副字幕的来源、翻译开关和目标语言。点「应用」后，播放器按原时间轴显示字幕，优先翻译播放位置附近的内容，再分批处理整条字幕。未完成或失败的部分显示原文。选择普通字幕或关闭字幕可结束翻译。

首次向所选服务发送字幕前，请核对服务地址和模型。授权后，服务会分批收到整条字幕的原文、行号、相邻原文、目标语言、模型和已配置的 API 密钥，可能产生费用。授权其他服务会替换原授权。只有另行勾选「允许本季自动翻译」并应用，才会在本季其他集自动发送匹配的字幕。在「设置 → AI 配置」点「撤销 AI 翻译授权」可停止后续发送，包括本季自动翻译。已发送的数据无法收回。

支持可通过服务器提取或已导入的 UTF-8 文本字幕（SRT、WebVTT、ASS、SSA）。双字幕模式只显示文本，不保留特效和排版。图片字幕、烧录字幕和无字幕音轨不支持翻译。手机和平板可在翻译完成后导出 SRT。译文不会写回服务器，也不会随 DLNA 投屏发送。

服务配置和密钥保存在平台安全存储，默认目标语言保存在本机偏好设置。译文以明文保存在应用缓存目录，系统可能回收，用户也可以在「AI 配置」清除。翻译缓存不参与云端备份。

云端备份会加密保存 AI 服务名称、地址、API 密钥、模型、服务顺序、默认服务和目标语言。请先在配置好 AI 的设备上重新上传，再在其他设备上预览并恢复。确认恢复后，备份中的服务列表会整体替换本机列表，空列表也会清空本机服务。恢复不含 AI 配置的旧备份时，本机 AI 配置和目标语言保持不变。

### DLNA 投屏

DLNA 投屏发送只在 Android 和 iOS 移动端提供。

横屏或竖屏播放时，点顶部状态胶囊内电量右侧的投屏图标，打开设备列表。选择同一局域网内已开启 DLNA 接收的电视。原片由手机中转，投屏期间请保持播放器在前台。中途投屏时，手机会等电视开始播放后再发送跳转指令，并读回播放位置来确认。如果电视一直无法确认跳转，手机会保留投屏前的进度。

投屏页显示的是电视返回的播放位置。点「结束投屏」时，手机会先读取电视的最终位置，再停止投屏，然后把本地播放器定位到同一位置并保持暂停，点播放就能继续。如果用电视遥控器停止播放，或电视断线导致无法读取位置，本地会使用最近一次确认过的进度。播放进度会沿用当前媒体账号的播放会话回传。

DLNA 投屏只发送选中的原片，电视需要支持原片的封装格式和编码。手机本地选中的外挂字幕和弹幕不会随投屏一起发送。Apple TV 可以通过支持 DLNA 接收的 tvOS 应用尝试投屏，例如 8player。iOS 真机要发现电视，需要本地网络权限和 Apple 批准的组播签名授权。[8player 的 tvOS 功能说明](https://08software.com/8player)

小米电视 6 至尊版的内置接收端返回控制响应后会直接断开连接，即使响应头里没有注明。复用 HTTP 连接时，五组实机查询的第二条指令都失败了。改成每条 AVTransport 指令单独建连接后，用应用代码连续查询十次都成功了。两次合成 MP4 测试都能正常起播，接收端都没有请求外挂 SRT。投屏失败时，手机上会显示控制阶段、HTTP / UPnP 状态码或视频请求次数，方便排查问题。

### Trakt

打开「设置 → 通用 → 设备之间 → Trakt」，选择「连接 Trakt」。在手机上可以复制授权码并打开授权页，在电视上可以用手机扫码后输入授权码。首次连接时，只为当前媒体服务器账号开启观看记录和续播。切换到其他 Jellyfin 或 Emby 账号后，需要单独打开「为当前服务器账号开启同步」。使用同一个 Trakt 账号可以跨设备、跨服务器续播。

Jellume 会在首页「继续观看」、影片详情页和播放前核对两边的进度。电影和单集按外部编号匹配，不凭同名认定是同一部作品。首页只尝试补充最近 12 条能在当前库中唯一匹配的 Trakt 续播记录。不同语言的标题、缺失的编号或多个版本都可能导致首页找不到对应作品。详情页底部的「媒体信息」会显示 Trakt 匹配结果。

有些 Emby 服务器在影片和媒体源里都不提供片长。只要外部编号匹配、Trakt 有片长和续播进度，Jellume 就能先估算续播位置。打开视频时，播放器会先核对实际片长，再按进度百分比定位。若两边片长相差超过 5%，或起播前仍无法确认片长，就保留服务器的原始位置。估算值不会用于向 Trakt 上报进度。

进度可以回退。Jellume 会比较上次同步的快照、当前服务器记录和 Trakt 记录。无法判断时，播放前可以选择服务器进度、Trakt 进度或从头播放。播放中不会因远端更新而跳转。播放、暂停、恢复和停止时，播放器会向当前媒体服务器和已启用记录的 Trakt 上报。Trakt 和媒体服务器对「已观看」的判定可能不同。

补发离线进度前，Jellume 会先检查 Trakt 的续播记录和观看历史。对于未看完的影片，还会用本机保存的媒体条目编号向当前服务器核对进度。服务器暂时不可用时，只能依据 Trakt 上的记录判断。补记已看记录时使用实际观看时间。

连接 Trakt 不会批量导入历史，也不会把远端进度直接写入其他服务器。手动标记已看或未看不会删除 Trakt 记录。访问令牌和刷新令牌保存在系统安全存储中，Trakt 连接、同步设置、进度快照和待重试事件均不随云端备份迁移。断开连接会清除本机的 Trakt 数据，已经上传的观看记录会保留。

官方构建使用 Jellume 的公开 Client ID。自行开发时可在 [Trakt 开发者平台](https://developer.trakt.tv/) 注册应用，用 `--dart-define=TRAKT_CLIENT_ID=你的开发应用ID` 指定自己的 Client ID。设备码授权不需要在应用里保存 Client Secret。

Jellume uses Trakt but is not endorsed or certified by Trakt.

### 连接同步与隐私

在「设置 → 关于」可查看[隐私政策](https://jellume.altriayu.uk/privacy)和[使用条款](https://jellume.altriayu.uk/terms)。手机和平板会尝试用浏览器打开页面。电视或无法打开浏览器的设备会显示网址和二维码，可用手机扫码阅读。

省略协议时，Jellume 默认使用 HTTPS。HTTPS 登录失败后不会自动改用 HTTP。如果 Jellyfin 或 Emby 服务器只支持 HTTP，请明确填写 `http://`。使用域名（包括 `localhost` 和解析到内网的域名）或公网 IP 时，请核对主机和端口，选择「继续使用 HTTP」后再登录。通过手机扫码配置电视时，需要在电视上确认。**HTTP 不加密，账号、密码、令牌、播放地址和媒体内容都可能被截获。**

授权仅对本机保存的这条连接有效，其他连接和跨源跳转不会继承授权。服务器列表会标明未加密的连接。在「服务器 → … → 撤销 HTTP 授权」中可撤销授权并保留登录信息，下次连接时需要重新确认。云端备份不包含授权。恢复后，这些连接会保持离线，请在「服务器」中逐一选择并确认。

「设置 → 网络设置 → HTTP 连接提醒」默认关闭，用于控制局域网私有 IP 和回环 IP 等连接的额外提醒。关闭此开关也无法跳过上述域名或公网 IP 的确认。WebDAV 和自定义弹幕 API 仍只允许对私有 IPv4、IPv6 ULA 或回环 IP 地址直接使用 HTTP。AI 服务仅允许不带密钥的回环 IP 使用 HTTP。电视和扫码配置网页的同一页面还可以单独设置网络代理。

Android 的 Direct 和 Play 版本都移除了生物识别和指纹权限。只有 Direct 版声明请求安装应用包的权限，用于由用户确认安装更新。

Jellume 连接 Jellyfin 和 Emby 时，默认使用 `Jellume/当前应用版本` 作为 HTTP User-Agent（UA）。客户端名称（Client）和设备名称（Device）都默认为 `Jellume`，客户端版本（Version）默认跟随应用版本。可以在「设置 → 通用 → 高级设置 → 客户端标识」中分别手动填写这四项，不提供预设或下拉选项。清空任意一项后，该项会单独恢复默认值。这些设置适用于所有 Jellyfin 和 Emby 服务器，不会更改设备 ID 或登录凭据。电视用户也可以用手机扫码，在远程配置的「设置 → 高级设置」里填写。

#### 自愿发送错误报告

启用 Sentry 的版本会在记录到崩溃或未处理的应用错误后，于下次启动时询问是否上报。播放失败时立即询问。如果切换解码方式或备用音轨后恢复播放，等到暂停或退出播放器时再询问。同一次尝试中的内部重试合并为一份报告。之后如果播放中断，会单独询问。

选择「查看报告」可以检查本次内容。选择「不发送」、按返回键或关闭弹窗都会丢弃报告。「发送报告」只授权发送当前这一份。如果网络中断，应用会在前台重试，最长 24 小时。本地队列最多保存 5 份已同意发送的报告，系统可能提前清理缓存。

**Android TV 自动上报播放卡顿默认关闭。** 配置了有效 Sentry 项目的版本在「设置 → 播放 → 播放诊断」中提供「自动上报播放卡顿」。开启后，前台播放出现加载慢、缓冲、掉帧或其他卡顿迹象时，应用会静默发送报告。关闭后停止采样并取消待发送的请求。自动报告不写入磁盘，也不重试。开关只对这台电视生效，不随云端备份同步，配对手机也无法更改。恢复默认设置会关闭开关。播放失败和恢复后的错误报告仍按上面的流程逐次询问。

报告包含应用版本、设备平台和事件类别。错误报告可能包含调用堆栈。播放诊断还可能包含各阶段耗时、封装与编码格式、分辨率、码率、解码方式和回退过程、HTTP 状态码、中继与缓冲统计、帧计数，以及设备和网络的大致状态。应用不附带片名、媒体和账号标识、观看位置、地址、凭据、设备标识、原始异常消息或播放器日志。Sentry 接收网络请求时，可能根据 IP 地址推断大致地区。SDK 的自动日志、性能追踪和会话回放均已关闭。

#### Android TV 和 Apple TV 的网络代理

在电视上打开「设置 → 网络设置」，选择 HTTP、HTTPS 或 SOCKS5，填写主机和端口，或直接粘贴 `http://127.0.0.1:7890` 这样的完整 URL。粘贴 URL 时会自动选中对应类型。「开启代理」默认关闭，地址为空或无效时无法开启，清空地址会关闭代理。请使用无需账号和密码的代理。连接 HTTP 代理无需证书，连接 HTTPS 代理或访问 HTTPS 网站时使用系统证书校验。

开启后，电视端 Jellume 主动发出的 HTTP 和 HTTPS 请求都经过代理，包括局域网请求、媒体库、封面、视频和 HLS 分片、字幕搜索、AI 翻译、Trakt、WebDAV 和 Google Drive API。代理不可用时请求会失败，不会改为直连。代理能读取未加密的 HTTP 内容，请只使用可信的代理。播放器与应用之间的本机中转、手机配对时的入站连接、UDP 发现、CloudKit 和系统登录等系统服务以及外部浏览器不受此设置控制。

手机与电视配对后，可在浏览器的「设置 → 网络设置」中修改代理，保存后在电视上确认。`127.0.0.1` 指电视本身。若代理运行在另一台电脑上，请填写设备可以访问的网络地址。代理类型、地址和开关状态保存在平台安全存储中，随云端备份一起加密。恢复不含代理设置的旧备份时，会保留电视上现有的代理配置。手机和平板应用没有代理入口，恢复备份时也不会启用电视代理。手机或平板更新共享备份时，会保留备份中已有的电视代理设置。

#### 云端备份

在「设置 → 通用 → 云端备份」中，可以手动备份或恢复服务器连接和可同步的应用设置，包括通用、列表、HTTP 连接提醒、播放、播放界面、手势、视频、音频、字幕和弹幕设置。电视端还会备份网络代理设置。iPhone 和 iPad 默认使用 iCloud，也可以改用 Google Drive 或 WebDAV。Apple TV 支持 iCloud 和 WebDAV，会保留之前选中的备份位置。Android 默认使用 Google Drive，也可以改用 WebDAV。iPhone、iPad 和 Apple TV 使用同一 Apple 账号和加密口令时，可以从同一份 iCloud 备份恢复。跨 Apple 和 Android 设备可以使用 WebDAV。恢复不含应用设置的旧备份时，只会合并服务器连接，并保留本机设置。

iCloud 会把加密快照保存在用户的 CloudKit 私有数据库中，用记录版本检查并发更新。Google Drive 使用应用专属的隐藏目录 `appDataFolder`，每次手动备份都会新增一份快照。恢复时可以按时间选择，多台设备同时上传的快照也能分别找回。WebDAV 使用与桌面客户端兼容的 `myjellyfinclient-servers-v1.json` 文件，并通过强 ETag 条件写入防止并发覆盖。各存储位置共用 PBKDF2-SHA256（600,000 次迭代）和 AES-256-GCM 密文格式。

开发和发行配置：

- iCloud 容器标识是 `iCloud.app.altriayu.jellume`。在 Apple Developer 里，把它分别关联到 iOS 和 tvOS 的 Runner App ID，再更新两边的描述文件。tvOS 的 Release 使用 CloudKit 生产环境，用来读取和手机发行版相同的加密快照。首次发布前，把 `ServerBackup` 记录类型和 `snapshot`（Asset）字段部署到 CloudKit 生产环境。
- Google Drive 需要在同一个 Google Cloud 项目中启用 Drive API，并配置 OAuth 同意页面和 `drive.appdata` 范围。为 Android 自发行版和 Play 版分别登记包名和实际安装签名的 SHA-1。为 iOS 的 `app.altriayu.jellume` 创建 OAuth 客户端，把客户端 ID 和反向 URL Scheme 填入 `ios/Flutter/GoogleDrive.xcconfig` 中的 `JELLUME_GOOGLE_IOS_CLIENT_ID` 和 `JELLUME_GOOGLE_IOS_URL_SCHEME`。这些字段都是公开标识，不需要客户端密钥。

确认恢复后，应用会跳过需要单独授权的 HTTP 连接，检查其余连接能否读取媒体库。新设备可以直接使用快照中仍然有效的令牌。如果服务器返回 HTTP 401，可以选择「登录为本机设备」，输入密码，用新的设备标识建立独立会话。再次恢复同一服务器和账号时，应用会保留本机独立登录的凭据。

如果 Emby 需要管理员批准新设备，请在获批后使用相同的服务器地址和用户名重试。即使重启应用，这次申请也会沿用同一个设备标识。重新登记设备时，原有登录会话会保留到新连接保存成功。

连接、令牌和设备身份保存在平台安全存储中，一般设置使用 SharedPreferences。媒体登录密码、WebDAV 密码和加密口令都不会保存在本地。客户端保留系统 TLS 校验，请求外部资源时不会附带媒体服务器凭据。部分同源播放地址包含令牌，请勿分享完整地址。

### 当前限制

Jellume 的 App ID 已经绑定 `iCloud.app.altriayu.jellume`，开发和生产环境都部署了 `ServerBackup.snapshot`（Asset），iOS Google OAuth 客户端和回调 URL 也已配置好。Apple 已经批准 Multicast Networking，Jellume 的 iOS App ID 也已经开启这项权限。用 Xcode 自动签名重新生成描述文件后，归档签名和描述文件都应该包含 `com.apple.developer.networking.multicast`。云端备份上线前，还需要用测试账号在两台设备上实际验证授权、备份和恢复。

桌面版的功能和界面还在逐项适配。本地文件播放、网络链接播放、IPTV、iOS 画中画和备用线路同步还没有实现。播放器缓存和会话切换、字幕匹配与记忆、弹幕边界处理，以及部分设置还需要完善。真实服务器兼容性、真机解码、HDR、性能，以及原生环境下的 WebDAV 完整流程都需要单独验证，Web 播放也还没有验收。

在 Android 手机和平板、iPhone 和 iPad 的「设置 → 播放 → 默认码率」中，可以分别为 Wi-Fi 和蜂窝流量选择原画或 80、40、20、10、5、2 Mbps，两项默认都是原画。每次打开视频或切集时，客户端会按当时的网络类型选择对应预设。在 Android 上使用 VPN 时，如果系统报告的底层网络类型明确为 Wi-Fi 或蜂窝网络，客户端也会使用对应的预设。只有当前账号在当前服务器上的 `Policy.EnableVideoPlaybackTranscoding` 明确为 `true` 时，客户端才会自动使用固定码率预设。如果权限被拒绝、缺失、读取失败，或无法识别网络，则从原画起播。重试时会沿用本次打开视频时选定的网络预设，并重新检查权限；如果已在播放器内手动选择画质，重试会沿用手动选择。Android TV 和 Apple TV 上没有这项设置。

### 用手机配置电视

在 Android TV 或 Apple TV 上打开「设置 → 远程配置」。第一次添加服务器时，也可以在「服务器」页选择「使用手机配置」。手机和电视接入同一个可信的局域网后，用手机扫码打开浏览器。核对两端的六位配对码，一致时在电视上选择「允许」。如果电视同时连着多个网络，可用「切换网络地址」选择手机能访问的地址。

在「服务器」中粘贴 Jellyfin 或 Emby 的网页地址，电视会保留反向代理路径并负责登录。点「再添加一个连接」可以一次填写多个账号。「测试全部连接」会逐项显示结果，修正失败的账号后可直接重试。也可以复制连接信息、拖动排序和选择当前账号。只改名称时可以留空密码。

在「设置」中可搜索并修改外观、列表、播放、解码、音轨、字幕、弹幕和 AI 翻译选项，网页按电视平台显示可用项目。点「保存并同步到电视」核对改动后提交。放弃修改会清除草稿，已经向媒体服务器发出的登录请求无法撤回。

「更多」中的备份、Trakt 和缓存清理单独执行。请先保存或放弃草稿，再开始备份、修改 Trakt 或恢复默认设置。删除服务器连接、上传或恢复备份、断开 Trakt 和恢复默认设置都需要在电视上再次确认。使用 Google Drive 时，如果系统授权界面使应用进入后台，请完成授权后重新扫码。

二维码只能配对一次，3 分钟内有效。一次只连接一部手机。退出电视配置页、应用进入后台或连接后闲置 10 分钟，服务都会关闭。网页不需要外部脚本或云端中转。配对密钥放在二维码链接的片段中，配置请求和响应使用 AES-256-GCM 加密并校验。升级电视端后，请重新扫码加载配套网页，旧网页无法连接新版本。已有的服务器令牌、设备标识和 AI 密钥不会发给手机。修改 AI 服务地址时需要重新填写密钥。媒体登录密码、WebDAV 密码和备份口令均不落盘。

**仅在可信的局域网使用。** 浏览器首次从电视通过 HTTP 加载网页，无法防止同网攻击者主动替换网页脚本。访客网络、公共 Wi-Fi 或开启设备隔离的网络不适合使用。电视访问媒体服务器和 WebDAV 时沿用各自地址的协议，建议使用有效证书和 HTTPS。

### 电视布局

Android TV 和 Apple TV 的五个主标签固定在顶部。用遥控器左右移动焦点，按确认键切换标签，按下键进入内容区。搜索和服务器切换分别从顶部的「搜索」和「服务器」标签进入。首页按横排浏览媒体，点选栏目标题可以打开完整列表。按钮获得焦点时会高亮，海报会略微放大并投下阴影。详情页把操作区和主图分成两栏，设置首页使用分类网格。二级页面和播放器占满整屏，按遥控器返回键退出。两个平台沿用现有的媒体请求、播放会话和设置存储。

用遥控器移动焦点时，横排媒体和纵向列表会平滑滚动，首页轮播也会按方向滑动。开启系统的「减少动态效果」后，焦点滚动和轮播切换会立即完成。

在电视端「设置 → 通用」中，用方向键移动焦点时，主题强调色圆点会轻微放大并显示阴影。按确认键应用颜色，已选中的颜色带有勾选标记。

Android TV 和 Apple TV 共用同一套播放器界面。左上角的关闭按钮、右上角的网速和底部控制栏使用实时毛玻璃效果，进度条悬在控制栏上方。播放设置从右侧滑入，打开时上下控制栏收起。开启系统的「减少动态效果」后，控件和侧栏直接显示或隐藏。高对比度模式下，毛玻璃改用实色背景。

控制栏隐藏时，按确认键暂停或继续，按左右键快退或快进，按上下键打开控制栏。焦点先落在播放或暂停按钮上，白色双环标出当前按钮。按上键进入进度条，按左右键调整播放位置，再按上键选中关闭按钮。按下键可逐级回到播放键。按返回键逐级关闭菜单、收起控制栏，再退出播放器。关闭菜单后，焦点回到打开菜单的按钮。

电视端「设置 → 播放界面 → 显示快进快退按钮」控制底栏中的两个跳转按钮，默认关闭。隐藏按钮时，仍可在控制栏收起后用遥控器左右键快退或快进。

控制栏右侧可以打开字幕和更多播放设置，音轨和剧集列表在播放设置里。Android TV 继续使用 mpv 解码，Apple TV 的原生视频层使用系统模糊。两个平台共用控件布局和玻璃描边。

1.20.1 在 Android TV 和 Apple TV 模拟器上用合成片验证了方向键导航、确认、进度跳转、选集、返回和焦点恢复。在小米 MiTV-MFZP0 上，独立测试包用 1080p、24 fps 的 H.264 合成片检查了播放控制、侧栏和菜单返回，Direct ARMv7 正式包也验证了覆盖安装和启动。这台电视的系统截屏只显示左半幅画面，不能用来核对整个界面。4K、HDR 和长时间播放时的流畅度还需要单独验证。

### Android TV 预览

Android TV 的浏览界面继续使用轻量渲染。卡片用带细描边的静态底色，详情页保留主图和静态渐变背景。浏览时页面、菜单和弹窗直接切换，首页轮播由遥控器手动切换。

Android TV 的「设置 → 视频 → Skia 兼容模式」默认关闭，由 Flutter 自动选择渲染方式。如果播放时画面或控件花屏，可尝试开启，改用 Skia 渲染整个应用，不改变视频硬解设置。每次切换后，请在电视系统设置的应用列表中强行停止 Jellume，再重新打开。只退出播放器或返回桌面不会重启渲染引擎。此选项仅保存在本机，不随云备份迁移。

所有 Android TV 真机默认开启「优先使用 MediaCodec 直接解码」，以减少视频帧复制。之前手动关闭的设置会保留。若遇到花屏，可在「设置 → 视频」中关闭此选项，退出播放器后重新打开视频，改用自动硬解。关闭「优先硬件加速」时、使用模拟器或无法确认是真机时，不显示此选项。

在这台电视上，用同一段 10 秒的本地合成样片（4K HEVC、30 fps）对比，播放器输出的掉帧计数从 4 降到了 0。另一段约 69 Mbps 的样片（4K HEVC Main 10、23.976 fps、TrueHD 5.1）在两种方式下的输出掉帧计数都是 0。样片没有覆盖 Dolby Vision Profile 7 和 Atmos。

Android TV 点播原画视频时，本机中继在独立的 Dart isolate 中运行。速度显示按中继实际收到的媒体字节计算，mpv 缓存充足、暂停读取时可以显示为零。mpv 起播时目标为缓存 2.5 秒视频，缓存耗尽后目标为缓存 5 秒。临近片尾的最后 30 秒，如果根据两次有效采样估算出的剩余数据缺口加 1 秒余量小于常规目标，可以把恢复缓冲目标缩短至 2.5–4.5 秒。如果起播已等了 5 秒，播放器已取得视频参数，且连续两次半秒采样的接收速率都达到片源标注码率的 125%，起播目标可降至 1.5 秒。预读量根据标注码率和用户设置的字节上限计算，最多 60 秒，内存紧张或暂时查不到内存信息时最多 30 秒。慢速连接下，等待缓存可能延长起播时间。如果片源的持续下载速度低于播放所需码率，缓存仍会耗尽。

剩余可播时长不足 2 秒且 HTTP 206 分段请求停止接收数据时，中继可以从下一个字节开始试读最多 512 KiB。通常会先等 2 秒。播放中如果缓存不足 1 秒，等待时间缩短至 1.25 秒。如果过去 20 秒内曾成功切换连接，可缩短至 0.75 秒。试读期间保留原连接，校验新数据的范围后才会切换。播放器主动暂停读取的时间不计入断流等待。服务器整体断流时仍可能卡顿。

部分 4K 电视只给应用提供 1080p 的界面。开启「优先硬件加速」和「优先使用 MediaCodec 直接解码」后，Jellume 可以通过独立的 SurfaceView 按原始分辨率输出视频。适用范围为电视能硬解、分辨率已知且高于界面尺寸、无需旋转的 HEVC、H.264、VP9 和 AV1 原片，最高 4096×2160。控件和字幕仍按界面分辨率绘制。

文字字幕和常见的蓝光 PGS 字幕可以叠加在视频上，保留原始视频分辨率。PGS 支持 MKV 内嵌轨道和不超过 16 MiB 的外挂 SUP 文件。从电视本机导入需要系统文件选择器，从服务器加载外挂 SUP 需要可访问的字幕下载地址。遇到复杂的 PGS 组合、其他图形字幕或直出失败时，播放器可能短暂中断，随后改用纹理渲染，直到本次播放结束。直播和转码视频也使用纹理渲染，画面按界面尺寸等比缩放，在测试电视上最高为 1080p。

开启硬件加速后，Android TV 真机会先播放杜比视界 Profile 7 原片。若解码失败且视频轨已停止，播放器会依次尝试 Profile 8.1 和 HDR10。也可打开「播放设置 → 尝试 Dolby Vision 8.1 兼容播放」手动切换，选择「恢复 Dolby Vision 7 原片」即可切回。切换会短暂中断播放，仅对当前媒体源生效。

此功能适用于可直接播放的 MKV，要求单条未加密的 HEVC 视频轨同时包含基础层和增强层，且 Profile 7 的 HDR10 兼容标识为 6。电视会移除增强层，通过 Dart FFI 调用 [libdovi 3.4.0](https://crates.io/crates/dolby_vision/3.4.0) 将动态元数据（RPU）转换为 8.1 格式，保留原始 4K 基础层、音轨和字幕。回退到 HDR10 时还会移除 RPU。服务器只提供原片，两次回退均不请求转码、不修改源文件，也不降低网络码率。完整增强层（FEL）提供的额外画面细节会丢失。原生 Profile 8、直播和固定码率播放仍按原有流程处理。

在小米 MiTV-MFZP0 上，独立的 ARMv7 release 测试包通过本地服务器播放合成样片。SurfaceFlinger 显示视频层为 3840×2160，界面层为 1920×1080。下表使用 mpv 的视频输出丢帧计数，包含起播阶段。

| 视频编码 | 视频码率 | 帧率 | 字幕 | 时长 | 丢帧数 / 总帧数 |
| --- | ---: | ---: | --- | ---: | ---: |
| 杜比视界 7.6 MEL | 60.0 Mbps | 23.976 fps | PGS | 24 秒 | 0 / 576 |
| 杜比视界 7.6 MEL | 94.3 Mbps | 23.976 fps | PGS | 24 秒 | 1 / 576 |
| HEVC Main 10 | 60.1 Mbps | 23.976 fps | PGS | 288 秒 | 1 / 6912 |
| HEVC Main 10 | 60.1 Mbps | 23.976 fps | PGS | 96 秒 | 1 / 2304 |
| HEVC Main 10 | 60.1 Mbps | 23.976 fps | SRT | 96 秒 | 1 / 2304 |
| HEVC Main 10 | 59.9 Mbps | 29.97 fps | PGS | 48 秒 | 2 / 1440 |
| HEVC Main 10 | 60.5 Mbps | 59.94 fps | PGS | 48 秒 | 9 / 2880 |
| H.264 | 59.9 Mbps | 23.976 fps | ASS | 48 秒 | 0 / 1152 |
| VP9 | 63.3 Mbps | 23.976 fps | ASS | 48 秒 | 0 / 1151 |
| AV1 | 67.2 Mbps | 23.976 fps | ASS | 48 秒 | 1 / 1151 |

288 秒的样片只在起播时丢了 1 帧。AV1 起播时前两帧间隔约 0.6 秒。暂停时反复切换 PGS 和 SRT，播放位置保持不变，SRT 有时会延迟显示。

HEVC Main 10 样片使用 BT.2020/PQ 和单声道 DTS。表中的双层杜比视界样片使用最小增强层（MEL），默认音轨为 48 kHz、24 位单声道 DTS-HD MA。

在同一台电视上，客户端通过 libdovi 将三段 Profile 7.6 MKV 实时转换为 8.1。60.0 和 94.3 Mbps 的 MEL 样片以及 67.5 Mbps 的模拟 FEL 样片均保持 3840×2160 画面和 PGS 字幕。切换后分别从头播放 24 秒，mpv 的解码和输出丢帧计数均为 0。另一次遥控器测试也确认，暂停时在原片与 8.1 之间切换，播放位置和当前 PGS 字幕保持不变。

起播时模拟 Profile 7 解码器初始化失败，自动切到 8.1 后仍保持 4K 和 PGS，解码丢帧均为 0。60.0 Mbps 长样片播放 288 秒，6912 帧中输出丢了 1 帧。另测 24 秒短样片，每段 576 帧，60.0 Mbps 丢了 2 帧，94.3 Mbps 未丢帧，模拟 FEL 两次分别丢了 8 帧和 0 帧。所有输出丢帧都发生在起播首秒。首秒过后，SurfaceFlinger 在长样片上记录的最长画面间隔为 71.0 毫秒。

人为触发两次解码器初始化失败后，播放器依次完成了两次本地回退。该会话只协商播放一次，所有视频请求都读取静态原片。应用播放原片和转换后的码流时都使用了 `OMX.MTK.VIDEO.DECODER.HEVC` 解码器。

另用 MediaCodec 单独测试时，Android 没有找到匹配的杜比视界 Profile 7 解码器。电视上的 `OMX.dolby.vision.dvhe.st.decoder` 成功解码了电视客户端转换出的 8.1 样片，36 帧全部输出为 4K。普通 HEVC 解码器也能解码这两个版本。能播原片并不能证明电视处理了原始增强层，也无法确认面板是否启用杜比视界或 HDR。无损音频输出、商业蓝光 FEL 片源及其他电视的表现仍待验证。

服务器页、媒体页、设置和应用内弹窗共用同一套电视端纵向滚动方式。按上下方向键时，焦点会移到附近可选的控件，遇到长简介、图片或列表的空档时会分段滚动。如果滚动区域里暂时没有可见控件，就用区域边框标出焦点。

Google Play 和 Direct 都提供 Android TV 界面，支持从电视主屏幕打开 Jellume。Google Play 的同一个 AAB 同时包含 ARMv7 和 ARM64，Play 会根据设备分发对应的原生库。手动安装 Direct 时，只支持 32 位 ARM 应用的电视请选择 ARMv7 APK。电视端沿用手机端的 Jellyfin / Emby 登录方式。在服务器、搜索和媒体页面，可以用方向键移动焦点，按确认键打开项目。编辑服务器信息或搜索内容时，按确认键打开电视键盘。

在云端备份页，按确认键打开加密口令输入。按电视键盘上的完成键返回表单，再按向下方向键，就可以选择预览并上传或预览并恢复。

在 macOS ARM64 的 API 34 电视模拟器上，已经验证了遥控登录、搜索、播放控制、字幕切换和续播进度回传。模拟器截屏里的视频区域是黑的，真机画面、硬件解码、HDR 和性能需要单独验证。

1.3.4 在 Android TV 模拟器上验证了按方向键从详情页底部回到顶部、返回后恢复搜索结果焦点，以及打开和关闭播放设置。在 ARMv7 电视真机上验证了覆盖安装和启动。

iOS 和 tvOS 不再预填 `ITSAppUsesNonExemptEncryption`。上传新构建后，在 App Store Connect 核对加密出口合规问卷。从 1.26.3 起，电视扫码配对和同步备份均使用 AES-256-GCM，备份仍使用 PBKDF2-SHA256 派生密钥，原有备份格式不变。1.26.3（146）未在法国分发，两端的 TestFlight 问卷均已保存，Apple 未要求附加 CCATS 文件。详见 [Apple 发布指南](IOS_RELEASE.md#加密出口合规)。

### Apple TV 预览

Apple TV 沿用电视版的方向键、确认和返回操作，保留玻璃材质和页面动效，并遵循系统的减少动态效果设置。媒体详情页的简介字号增大 50%。备份支持 iCloud 和 WebDAV。手机版的系统音量、截图、海报导出、本地文件导入、Google Drive 备份和 DLNA 发送暂不提供。

**播放协商与画质**

原画模式只请求所选媒体版本的静态原片。电视端只有手动选择 80、40、20、10、5 或 2 Mbps 时，才会请求服务器转码；手机和平板还可以使用「默认码率」。切回原画时，客户端会结束之前的编码会话。手机 DLNA 投屏始终中转原片。

Apple TV 使用 AVPlayer 播放兼容的 MP4、M4V 和 MOV。遇到 MKV、不兼容的音轨，或 AVPlayer 无法解码的原片时，客户端会改用内置的 MPVKit 1.0.0 解封装和解码。启用硬件加速时，libmpv 会优先使用 VideoToolbox。切换后端时，会恢复媒体版本、播放进度、音轨和已加载的文本字幕。网络和鉴权错误会直接提示。4K 高码率、HDR10 的实际 HDMI 输出、Dolby Vision Profile 7 以及持续播放性能，仍需在真机上验证。[MPVKit 项目](https://github.com/mpvkit/MPVKit/tree/1.0.0)

Apple TV 原画播放时，libmpv 会先尝试在当前会话内从硬解切到软解。如果视频解码或视频输出仍然失败，且尚未切到软解，客户端会用软件解码重新打开同一版本一次，沿用播放位置、音轨、字幕和暂停状态。这个过程不会修改硬件加速偏好，也不会请求服务器转码。网络、鉴权、封装和音频错误不会触发这次重试。

本地播放失败时，错误卡片会显示可用的 libmpv 阶段、错误码、解码方式和媒体请求状态。例如 `mpv load -13 · HW requested · HTTP-403` 表示原片请求被拒绝，播放器申请了硬解，但尚未确认实际解码方式。诊断不包含媒体地址、请求头或原始日志。第三代 Apple TV 4K 的合成测试已验证注入视频故障后能切到软解并继续播放，也验证了服务器返回 403 时不会重试。测试没有复现特定蓝光原片的故障。

在 Apple TV 的「设置 → 播放 → 缓存」中，可以分别设置预读和回退上限，范围都是 1–8192 MiB，默认值分别为 128 MiB 和 32 MiB。设置会在下次使用 libmpv 播放原片时生效，AVPlayer 仍由系统管理。如果预读超过 192 MiB 或回退超过 64 MiB，客户端在本地转发原片时会使用循环写入的临时磁盘缓存。开始播放时会预留 1 GiB 可用空间，空间不足时缩小缓存。如果无法使用磁盘，或者服务器不支持按字节范围读取，就只使用受限的内存缓存。切换片源或退出播放时会清理临时文件。

Android 上可在「设置 → 播放 → 外部播放器 → 使用外部播放器」开启（默认关闭）：仅杜比视界片源以原画直连交给外部播放器（如 DV Player），并传递标题、续播位置、请求头与外挂文本字幕，返回后把进度上报服务器。其他片子仍用内置播放器，保留字幕与弹幕；外部播放时没有弹幕，未安装外部播放器时自动改用内置播放器。

手机和 Android TV 也可以在「设置 → 播放 → 缓存」中分别设置预读和回退上限。两项范围均为 1–8192 MiB，新安装默认分别是 128 MiB 和 32 MiB，下次播放生效。升级时会按旧版分配规则拆分原有的总额度，取整后每项至少 1 MiB。两项合计超过 256 MiB 时使用临时磁盘缓存，并预留 1 GiB 空间。空间不足时按比例缩小，磁盘不可用时改用最多 256 MiB 的内存缓存。

1.9.1 修复了 Apple TV 播放部分 4K MKV 时画面只占左上角、按遥控器上键打开控制栏时可能退出的问题。旧版把 3840×2160 的视频像素当成布局尺寸，在 2 倍显示比例下创建了 7680×4320 的 Metal 渲染缓冲。新版改为按播放器窗口布局，由 mpv 负责画面的适应和裁切。在第 3 代 Apple TV 4K 真机上，73.1 Mbps 的 4K HEVC Main 10 HDR10 合成 MKV 画面已从左上四分之一恢复为全屏。用系统遥控器连续按三轮上、右和返回键，控制栏可以开关，视频持续播放。Dolby Vision Profile 7 原片和实际 HDMI HDR 输出仍待单独验证。

1.9.2 修复了 Apple TV 本地播放 MKV 时，简体中文 SubRip 字幕显示为方块的问题。tvOS 播放器现在随包附带 Noto Sans SC 字体和 SIL Open Font License 1.1，用于在设备上绘制字幕。已在第 3 代 Apple TV 4K 上用合成样片验证了内嵌字幕、切换到外挂 SRT 和关闭字幕。[字体来源](https://github.com/notofonts/noto-cjk/tree/Sans2.004/Sans/SubsetOTF/SC)

1.12.1 修复了 Apple TV 上滚动弹幕移动不连贯的问题。弹幕按屏幕刷新节奏绘制，用播放器进度校准位置。连续 500 毫秒没有新进度时，弹幕会停止移动。在第 3 代 Apple TV 4K 上，用本地解码的 4K HEVC 合成 MKV 和 150 条弹幕测试，正常播放时弹幕层从每秒约 4 次绘制提高到 59.94 次，1.5 倍速下也达到每秒 59.94 次。这里测量的是弹幕层的绘制频率，实际 HDMI 输出帧率和长时间播放表现仍待验证。

**如何复核 tvOS 播放**

运行 `flutter test test/tvos_playback_test.dart test/tvos_playback_session_test.dart` 可以检查原画与固定码率协商、音轨选择、字幕恢复、会话清理和取消。原生测试使用 FFmpeg、ffprobe、Node.js 和专用的 tvOS 模拟器。先在一个终端里运行以下命令：

```sh
python3 tool/generate_tvos_fixture.py
bash tool/generate_truehd_fixture.sh
JELLUME_FIXTURE_PORT=5279 node tool/fixture_server.cjs
```

在另一个终端运行 `flutter-tvos drive --driver=test_driver/integration_test.dart --target=integration_test/tvos_avplayer_native_test.dart -d <模拟器ID>`。这项测试会先触发一次 404 来检查原生错误传递，再打开当前设备支持的 fMP4 HLS，检查视频尺寸和续播后的进度。生成器会用 ffprobe 检查 PQ、BT.2020、Mastering Display 和 Content Light Level。加上 `--uhd` 可以额外生成 3840×2160、23.976 fps 的高码率 HDR10 测试片。真机测试时，使用合成媒体库所在的 Jellyfin 地址。

这次在 tvOS 模拟器上，用同一份包含 H.264、TrueHD 和 AC-3 的合成 MKV 分别连接 Jellyfin 10.11.10 和 Emby 4.9.3.0，验证了从原画切到 5 Mbps 再切回原画。两端的播放报告依次是 `DirectPlay`、`Transcode`、`DirectPlay`，服务端编码日志出现在固定码率的 HLS 请求中。在独立的本地解码测试中，也验证了按流索引选轨、暂停和跳转。下面的服务端重封装和基础层数据来自旧版播放策略。

在独立的 Jellyfin 10.11.10 实例上，用 256×144 的双层 Profile 7 MEL 测试流和合成音轨验证了两种情况。自动选择同语言 AC-3 5.1 时，音频原样保留；指定 TrueHD 时，服务器输出 AAC 5.1。两次输出都是 HEVC Main 10、PQ、BT.2020，并保留了 HDR10 静态元数据。259 帧的基础层图像数据和解码后的画面都逐帧吻合。输出里已经没有 Dolby Vision 配置记录和 RPU，但仍留有一部分增强层封装的 NAL 单元。这个结果不足以证明实际蓝光 FEL 在 Apple TV 上的播放效果。[测试码流来源](https://github.com/quietvoid/dovi_tool/tree/41dae646193c12de152333ff5dbc33579cb9ef4a/assets/hevc_tests)

在同一个实例上，还测试了一个 3840×2160、23.976 fps 的 HDR10 MKV 文件。ffprobe 测得的平均码率是 72.80 Mbps。Jellyfin 返回的 PQ 分片仍然是 3840×2160 HEVC、BT.2020 和 AC-3。这里验证的是服务端输出，Apple TV 的网络吞吐和持续播放性能需要另外测试。

tvOS 27.2 模拟器显示没有 HEVC 硬解，也没有 HDR 输出。目前已经验证了 AVC/AAC fMP4 续播、AVPlayerLayer 和 NSError 采集。在实际播放器页面上，用 XCTest 的系统遥控器按确认、向右、向下和菜单键，验证了进度上报、跳转至少 14 秒，以及返回后停止上报的位置。原始 4K REMUX 的故障环节、HDMI 能否切换到 HDR、实体遥控器的手感，以及持续高码率下的首帧和丢帧情况，仍需用原片和 Apple TV 真机确认。

用户反馈，安装这次改动后，原先无法播放的 4K REMUX 已经能在 Apple TV 4K（第 3 代）上播放。这次播放实际选用的音轨、服务器是否复制了视频，以及 HDMI 输出模式，目前还没有收集到。

构建使用 [flutter-tvos v3.50.1-tvos.1.13.0](https://github.com/fluttertv/flutter-tvos/releases/tag/v3.50.1-tvos.1.13.0)、Xcode 的 tvOS SDK 和 CocoaPods。将 `flutter-tvos` 加入 `PATH` 后，先运行 `flutter-tvos precache`，再从项目根目录运行 `flutter-tvos build tvos --simulator --debug`。Xcode 中的独立工程位于 `tvos/Runner.xcworkspace`，测试包标识为 `app.altriayu.jellume.tvos`。

模拟器构建完成后，运行 `python3 tool/verify_tvos_privacy.py --app build/tvos/Debug-appletvsimulator/Runner.app`，检查 Runner 和 TopShelf 各自的 `PrivacyInfo.xcprivacy` 是否与源码一致，并检查 Flutter 和相关插件的隐私清单是否已打包。不传 `--app` 时仅检查工程配置和源清单。

部署到真机时，先把 Mac 和 Apple TV 连到同一局域网。在 Apple TV 上打开「设置 → 遥控器与设备 → 遥控器 App 与设备」，然后在 Xcode 的设备窗口里选择 Apple TV，输入电视上的配对验证码。为 tvOS Runner 配置好开发团队和签名后，运行 `flutter-tvos run -d <Apple-TV-ID> --release`。命令行可以用 `DEVELOPMENT_TEAM` 环境变量指定团队 ID。配对步骤见 [Apple 的配对说明](https://developer.apple.com/support/install-beta)。

iOS 和 tvOS 共用同一个 App Store Connect 应用时，构建用于分发的 tvOS 归档需要设置 `JELLUME_TVOS_BUNDLE_IDENTIFIER=app.altriayu.jellume`。先运行 `flutter-tvos build tvos --release --no-codesign` 生成真机 AOT 文件，再用 tvOS Runner 的 Release 配置做归档。分发用的 Runner（`app.altriayu.jellume`）和 TopShelf（`app.altriayu.jellume.top-shelf`）都要关联 `group.app.altriayu.jellume.tvos`。Apple 要求启用了 CloudKit 的 tvOS Runner 带有 `aps-environment` 签名权限。从 App ID 为 `app.altriayu.jellume.tvos` 的开发版切换到 TestFlight 版时，需要重新登录服务器，或者从云端备份恢复连接。

在 tvOS 27.2 的 Apple TV 4K 模拟器上，已经验证了初始焦点、方向键、确认、返回和焦点恢复。用模拟的 Jellyfin 服务器，也验证了登录、Keychain 读写，以及 720p 样片的续播、暂停、跳转和播放进度回传。

在 Apple TV 4K（第 3 代，tvOS 27.3）真机上，已经完成了开发签名、无线安装和启动。真机遥控器、播放、HDR、HLS 转码，以及实际服务器的兼容性仍需验收。

把 Jellume 放在 tvOS 系统首页的顶排。选中图标时，Top Shelf 会显示当前服务器应用内首页轮播里的前八张可用封面。按向上键可以进入系统轮播，再用方向键切换。首次打开应用并加载首页后才会有预览图，切换服务器或关闭预览图时会清除旧的轮播内容。扩展使用 App Group `group.app.altriayu.jellume.tvos` 读取本地缓存的图片和标题，Runner 和 TopShelf 两个目标都需要为这个 App Group 签名。

1.4.0 调大了 Apple TV 应用内的文字、侧栏、媒体库和媒体卡片尺寸。在 tvOS 27.2 模拟器上检查了放大后的首页，并用合成服务器验证了系统首页的八张轮播图和详情跳转。包含 Top Shelf 扩展的 1.4.0（68）已在 Apple TV 4K（第 3 代，tvOS 27.3）上完成开发签名、无线更新并启动。真机上的轮播图和实际服务器仍待验收。

在 Apple TV 4K（第 3 代，tvOS 27.3）真机上，1.4.1（69）已经验证可以签名、安装和启动。签名里包含了与 iPhone、iPad 发行版共用的 CloudKit 生产容器权限。备份预览和取消功能已经用模拟的 CloudKit 响应测过。

Apple TV 真机第一次查询 CloudKit 时，服务端拒绝了 tvOS 应用标识（10/2007）。在 Apple Developer 里，已经把 `app.altriayu.jellume.tvos` 关联到了 `iCloud.app.altriayu.jellume`。在同一个生产环境重新测试后，iCloud 账号检查通过了，私有数据库里查询随机测试记录也通过了。实际备份的读取、解密和恢复，还需要在应用里验收。[Apple 的 CloudKit 容器关联说明](https://developer.apple.com/documentation/technotes/tn3164-debugging-the-synchronization-of-nspersistentcloudkitcontainer)

## 开发与构建

项目使用 Flutter 3.50.1 和 Dart 3.14.0。iOS 最低支持 15，开发需要 macOS、Xcode 和 CocoaPods。Android 使用 SDK 36、JDK 21 和仓库内的 Gradle Wrapper。

构建 Android 应用和运行 `flutter test` 需要 [rustup](https://rustup.rs/) 和 Rust 1.88 或更高版本的稳定版。Flutter 构建钩子会按 `native/dovi/Cargo.lock` 锁定的版本编译 libdovi。首次构建需要访问 crates.io。iOS 和 tvOS 构建会跳过此库。

```sh
rustup toolchain install stable --profile minimal
# 构建 Android 应用时还需安装以下目标
rustup target add --toolchain stable armv7-linux-androideabi aarch64-linux-android x86_64-linux-android
```

`packages/liquid_glass_widgets` 是 Git 子模块。克隆仓库时可以用 `git clone --recurse-submodules` 一并拉取；如果已经克隆了仓库，先在项目根目录运行 `git submodule update --init --recursive`。之后运行 `flutter pub get` 安装依赖，再用 `flutter devices` 查看设备 ID。

| 操作 | 命令 |
| --- | --- |
| iOS 调试 | `flutter run -d <iOS设备ID>` |
| Android 调试 | `flutter run --flavor direct -d <Android设备ID>` |
| 静态分析和单元、组件测试 | `flutter analyze`、`flutter test` |
| iOS 模拟器构建 | `flutter build ios --simulator --debug` |

### 配置 Sentry

在项目根目录新建已被 Git 忽略的 `.env.sentry.json`，按 `{"SENTRY_DSN":"<项目的公开 HTTPS DSN>"}` 填写。在运行或构建命令后加上 `--dart-define-from-file=.env.sentry.json`，例如 `flutter run --flavor direct --dart-define-from-file=.env.sentry.json`。`flutter-tvos` 使用相同参数。没有有效 DSN 时，应用不会记录报告或显示上报弹窗。Direct、Play 和未签名 iOS 发布工作流读取 GitHub Actions 仓库变量 `SENTRY_DSN`。请勿将账号令牌打进客户端。

Dart Sentry SDK 负责发送逐次确认的错误报告和电视上开启自动上报后的卡顿事件。Android 在本机记录 JVM 异常，并通过 Sentry Native 的文件传输方式记录原生崩溃。iOS 和 tvOS 使用 PLCrashReporter 在本机采集。版本标记为 `jellume@版本号+构建号`，环境分为 `development`、`profile` 和 `production`。请为每个构建保留对应的 Apple dSYM、Android 原生符号和 R8 `mapping.txt`。应用会嵌入 R8 映射文件的 UUID，符号文件需另行上传。随包提供的 Android libmpv 等已剥离符号的第三方库可能只能显示地址。系统强制终止、内存压力或记录器启动前的异常可能没有可用堆栈。

运行 `flutter test test/error_reports_test.dart test/report_dialog_test.dart test/tvos_playback_session_test.dart test/player_page_view_test.dart` 检查授权、脱敏、重试和切集。原生测试 `integration_test/error_reports_native_test.dart` 使用本机回环服务器和模拟的 Sentry 接收端，覆盖 HTTP 403、404、连接被拒绝，以及三种返回 HTTP 200 却无法播放的情况，分别是协商数据无效、没有可用版本和媒体请求返回 HTML 页面。

#### 排查 Android TV 播放卡顿

先筛选 `category=stutter`，再查看 `symptom`、`phase`、`backend` 和 `stutter_window.signals`。同时出现的症状合并为一份报告。每次持续采样期间，同一症状间隔至少 60 秒才会再次上报。每个电视应用进程在 10 分钟内最多尝试自动发送 12 次，一次只发送一份。发送期间，最多有 12 份报告可以在内存中等待。发送前会丢弃已等待超过 15 秒的报告，并检查原播放会话是否仍符合上报条件。关闭开关或转入后台会清空队列。

| 观察到的现象 | 排查方向 |
| --- | --- |
| 等待 5 秒仍未起播的 `startupPending`，或起播耗时至少 3 秒的 `slowStart` | 在 `playback_timing` 中对比剧集查询、续播核对、播放器页面初始化、旧会话退出、画质选择、PlaybackInfo 协商、缓存和画面输出准备、打开媒体、续播跳转与选轨耗时。连续两次读取播放时钟并确认进度向前后才记录首次推进。视频参数和进度都无法证明屏幕实际显示首帧的时刻。 |
| `rebuffer`、`slowSeek`、`noProgress`、`slowProgress` | 关注单次缓冲至少 1.25 秒、30 秒内至少 3 次各 300 毫秒以上的短缓冲、跳转或进度停滞至少 2.5 秒，以及 4 秒内推进速度低于预期的一半。查看 `expected_speed_pct` 和 `stutter_window.recent` 中最近 6 次采样。`mpv_clock` 和 `audio_clock` 只记录时钟变化方向。跳转后还需观察到进度继续推进。 |
| `stallResolved` | 统计卡顿次数时排除这类信息事件。缓冲、慢跳转、进度停滞或解码恢复仍在持续时，首次报告的时长只是下限。若持续采样至结束，可根据 `resolved_symptom` 对照 `stutter_window.initial_ms` 和 `resolved_ms`。这些字段也可能合并到同时发生的其他事件中。冷却、限流、取消或断网都可能导致缺少结束记录。 |
| 中继传输慢 | 对比 `media_relay.last_http` 与 `last_relay_http`，检查建连、响应头、首次输入与输出、重定向、续传、缓存和 HLS 处理。最早仍在读取正文的请求中，`unpaused_input_wait_ms` 扣除了观测到的输出订阅暂停时间。对照 `max_input_gap_ms`、`max_unpaused_input_gap_ms` 和 `max_output_pause_ms`。这些数据来自应用内的数据流，也受调度和本地处理影响。建连可能包含 DNS、TCP 和 TLS 耗时。 |
| `decoderDrops`、`outputDrops`、`presentationDelay`、`videoPending`、`avDrift`、`recovery` | 分别查看 [mpv 各类计数器](https://mpv.io/manual/stable/#command-interface-decoder-frame-drop-count)、音画偏差、片源帧率、屏幕刷新率、位深、HDR、软硬解切换、杜比视界转换、画面输出和字幕回退。10 秒内解码或输出环节各自累计掉帧达到 3 帧即可触发。读取不到计数时保留未知状态。还要关注持续 5 秒缺少视频参数或画面输出、恢复耗时达到 3 秒、音画偏差连续两次达到 200 毫秒的情况。 |
| `uiJank`、`eventLoopLag` | 对照 Flutter 构建与光栅化耗时、采样延迟、控件、字幕、弹幕、内存、应用 CPU 负载（每个核心为 100%）、热状态和省电模式。仅凭界面慢帧无法判断解码是否掉帧。 |

#### 排查播放失败

筛选 `category=playback` 或 `category=recovered`，先看 `phase`、`backend`、`failure` 和 `error_kind`。应用会在清理播放器前保留故障阶段和可用的播放器状态。缺失字段表示数据不可用或已过滤。

| 播放停止的环节 | 排查依据 |
| --- | --- |
| 打开播放器之前 | `backend=preparation` 可区分剧集查询、续播核对和会话交接。取消切集、切换账号和等待用户选择续播位置都不计为失败。 |
| 协商或选择媒体源 | 对照 `requested_source`、`source_rejection`、`server_error` 和 `network_detail`。在 `playback_attempt` 中检查预设码率权限、`negotiation_step`、HTTP 状态、响应类型，以及等待响应头、首批数据、正文接收完成和解析的耗时。即使 HTTP 返回 200，正文也可能是 HTML 登录页。 |
| 读取媒体 | 查看 `relay_detail` 和 `media_relay.issues`，核对请求方法、资源类型、阶段、状态码和故障顺序。后续成功请求可能改变 `last_http`。只有播放时钟推进过、剩余时长至少 30 秒且至少占全片 10%、最近 10 秒内又发生过中继失败，才会标记 `interruptedEnd`。直播和单独的 HTTP 416 除外。 |
| 解码或输出 | 将 `player_detail`、`playback_errors.recent` 和 `playback_attempt.retries` 与 `media_source`、`player_state`、`mpv`、`av_player`、`tv_capabilities` 对照。中继和播放器的错误记录各保留首条及最近最多 5 条。播放器错误只记录预设类别，连续重复的错误合并计数。无声故障上报后，后续中断仍可单独上报。 |

#### Android TV 起播与下载排查

即使关闭自动上报，应用也会在 Android 的 logcat 中写入少量本机日志。按播放键前开始采集，起播或发生卡顿后停止。

```sh
adb -s ANDROID_DEVICE_ID logcat -v time -s flutter:I | grep JellumeStart
```

按 `attempt` 区分每次播放。较长的记录会分行，`event=detail` 和对应记录的 `elapsed_ms` 相同。`pending` 显示当前阶段和能读到的 mpv 状态，`negotiation_ms` 是 PlaybackInfo 协商耗时。每条 `request` 分别记录请求开始时间、建立连接、等待响应头和等待首批数据的耗时。`range` 区分文件开头、尾部小段、其他位置和指定范围。对比 `first_media_output_ms`、`first_video_params_ms`、`first_audio_params_ms` 和 `first_progress_ms`，可以看到中继首次输出数据、取得音视频参数和播放时钟开始前进的时间。时钟前进无法证明电视在何时显示了首帧。出现 `late_video_params` 表示播放时钟开始前进后，播放器才拿到视频尺寸。结合 `cache_pause`、`demux_cache_ms`、`source_mbps`、`speed_kib_s` 和 `unpaused_input_wait_ms`，可以区分等待缓存和数据到达中断。原画播放时，`waiting` 表示持续缓冲。如果播放器没有发出缓冲通知，但连续 5 个半秒采样间隔内播放时钟都没前进，`no_progress` 会记录同样的指标。`wait_end` 给出观测到的等待时长。每次播放最多记录 8 次起播请求、6 份起播等待状态和 4 次停顿。日志不含片名、播放位置、请求地址、请求头或凭据。应用不会上传这些日志。

复测时请使用专用 Android TV 模拟器。先停止 Node 合成服务器，在装有 FFmpeg 和 libx265 的开发机上运行 `python3 tool/tv_buffer_fixture.py`。它会生成 24 秒、约 50 Mbps 的 4K HEVC 合成视频，只监听 `127.0.0.1:5277`。模拟器通过 `10.0.2.2` 访问。在另一个终端依次运行以下测试。

```sh
python3 tool/run_android_test.py ANDROID_DEVICE_ID --target integration_test/android_tv_throughput_native_test.dart --define=DOWNLOAD_ROUNDS=6 --output .tmp/tv_buffer/download.json
python3 tool/run_android_test.py ANDROID_DEVICE_ID --target integration_test/android_tv_buffer_native_test.dart --output .tmp/tv_buffer/playback.json
python3 tool/run_android_test.py ANDROID_DEVICE_ID --target integration_test/android_tv_buffer_native_test.dart --define=BUFFER_CASES=headers,resume,negotiation,body --output .tmp/tv_buffer/startup.json
```

给播放测试加上 `--define=BUFFER_CASES=repeat,slow --define=BUFFER_COMPLETE=true`，可以持续播放到第 23 秒，观察反复断流和带宽持续不足的影响。纯下载测试绕过 mpv，对比 HTTP 直连、界面 isolate 中继和独立 isolate 中继。界面阻塞可能让数据短暂中断，即使平均下载速度看起来正常。播放测试默认使用 mpv 软解，关闭画面和声音输出。可加上 `--define=BUFFER_CASES=steady --define=BUFFER_RENDER=true` 单独验证 GPU 输出。运行其他测试前，先停止 Python 服务，再启动 Node 合成服务器。播放测试测量的是播放进度和缓存暂停，无法据此判断真机硬解性能、实际首帧时间或某台电视卡顿的具体原因。

运行 `flutter test test/playback_health_test.dart test/playback_diagnostic_settings_test.dart test/media_relay_serving_test.dart test/strm_relay_test.dart` 检查判定和中继。准备合成视频、启动测试服务并转发端口后，运行 `python3 tool/run_android_test.py ANDROID_DEVICE_ID --mode debug --target integration_test/android_tv_diagnostics_native_test.dart`。测试会将播放协商延迟 6.5 秒，在传输途中暂停发送媒体数据 7.4 秒，并在内存中接收报告。测试还会检查暂停播放和重试期间关闭开关的行为。加上 `--define DIAGNOSTIC_REMOTE=true` 可验证系统遥控器。看到 `DIAGNOSTIC_REMOTE_READY` 后依次按确认、向下六次、确认、返回。

测试解码时，运行 `bash tool/generate_truehd_fixture.sh` 并启动 `node tool/fixture_server.cjs`。在专用 Android 模拟器上用 `adb reverse` 转发 5277 端口后，运行 `python3 tool/run_android_test.py ANDROID_DEVICE_ID --mode debug --target integration_test/truehd_native_test.dart`。如果模拟器无法创建 EGL 表面，加上 `--define EXPECT_VIDEO_OUTPUT_FAILURE=true` 检查视频输出失败时的上报流程。再单独用 `--define HEADLESS_AUDIO_TEST=true` 关闭画面输出，检查视频解码重试和音轨解码失败。硬件解码和实际显示效果仍需真机验证。

在 Android TV API 34 模拟器上纯下载 4K HEVC 合成片时，界面停顿 900 毫秒，原版中继最长断流的中位数为 913 毫秒，独立中继为 21 毫秒。两种方式在 6 轮限速测试中的传输速率中位数均约为 66 Mbps。另一次 GPU 输出测试让每个媒体请求延迟 2.5 秒。从头播放时，请求数从 4 次降至 1 次，屏幕采样观察到画面开始变化的时间从约 12.2–12.5 秒缩短至 4.9–5.2 秒。从第 8 秒续播时仍需 3 次请求，画面开始变化的时间从约 11.8–12.1 秒缩短至 9.2–9.6 秒。计时从 `PlaybackSession.open` 开始，测试覆盖纹理输出。真机的 MediaCodec 直出仍需单独验证。

### 网络和远程配置测试

代理传输测试使用 `openssl` 命令生成临时证书，在本机验证 TLS 连接。

在 Android TV（API 34）和 Apple TV（tvOS 27.2）独立模拟器上，用离线测试程序将 `http://203.0.113.8` 填入服务器表单。用模拟器遥控器打开旧连接或提交新增表单，均能看到要求改用 HTTPS 的提示。方向键可从地址栏移到用户名，返回后焦点分别恢复到原连接和「添加服务器」。未测试实体遥控器逐字输入。

在 Android TV 和 Apple TV 模拟器上，分别用 Chrome 和 WebKit 的手机视口打开电视二维码中的链接，验证了遥控器配对、添加合成服务器、保存和重新读取设置、退出断开，以及从电视打开媒体库。

1.25.1 放大了 Apple TV 远程配置页的说明、按钮、配对码和二维码。在第三代 Apple TV 4K 的 1080p 模拟器上，二维码边长从 456 像素增加到约 613 像素。已用模拟器遥控器复测配对和返回后的焦点恢复，并在同代真机上验证覆盖安装和启动。实体手机扫码配对和真实云端账号授权仍待验证。

`flutter test` 会使用 Node.js 和本机回环地址验证浏览器与电视间的加密通信、拒绝配对、重放拦截和闲置断开。完整浏览器测试使用合成媒体、Trakt、AI 和 WebDAV 响应。在本机安装 Playwright 和 Chrome 后，将 `JELLUME_PLAYWRIGHT` 设为 `playwright` 或 `playwright-core` 包的绝对路径，运行 `flutter test test/remote_browser_test.dart`。安装对应版本的 WebKit 后，额外设置 `JELLUME_WEBKIT=1` 可用 WebKit 运行同一流程。

浏览器资源位于 `assets/remote/`。`cipher.mjs` 仅打包了 `@noble/ciphers@2.5.0` 的 `gcm`，文件头保留 MIT 许可。重建时可在该版本的包目录新建入口文件，内容为 `export { gcm } from "./aes.js"`，用 esbuild 0.27.3 和 `--bundle --target=es2020 --format=esm --minify` 生成模块，再附上原始许可并运行通信测试。应用运行和常规构建都不需要 npm。

### GitHub Actions

提交 PR 或推送到 `main` 时，会运行 Flutter 静态分析、单元测试和组件测试、iOS 模拟器构建，以及隐私站点的 dry-run。`Native smoke tests` 每晚会运行 iOS WebDAV 恢复和多语言布局测试，也可以手动触发。Android 的 WebDAV 和 DLNA 合成用例目前只手动运行，因为 GitHub 托管的模拟器在测试期间多次断开连接。真机上的覆盖安装、冷启动、播放和性能验证仍按下文执行。

手动触发 `Android release` 可以检查 Direct APK 和 Play AAB，不需要签名密钥。Google Play Alpha、隐私站点发布和凭据配置见 [CI 发布流程](CI_RELEASE.md)。

合并 PR 或直接推送到 `main` 后，`Direct release` 会在同一个 [GitHub Release](https://github.com/eater-altria/Jellume/releases/latest) 中发布 Android 的 ARM64 和 ARMv7 APK、iOS 真机用的 `Jellume-<版本>-ios-unsigned.ipa` 和每个文件的 SHA-256 校验值。

**IPA 未签名，安装前需要自行签名。** 重新签名时，iCloud 同步和 DLNA 发现等功能取决于签名所用的 App ID 和描述文件是否包含相应权限。

### Android 发布

自发行版 `direct` 和 iOS 的包标识是 `app.altriayu.jellume`，Google Play 版是 `app.altriayu.jellume.play`。两个 Android 渠道独立保存数据，覆盖安装时必须使用对应渠道原来的签名。自动发布的 APK 沿用原 Direct 签名，32 位 ARM 设备请选择 ARMv7 包。

在本地创建 `android/key.properties`，里面的 `storeFile` 路径相对于 `android/` 目录解析。不要把密钥和这个配置文件提交到仓库。

```properties
storeFile=../.signing/jellume-release.jks
storePassword=REPLACE_WITH_LOCAL_SECRET
keyAlias=REPLACE_WITH_KEY_ALIAS
keyPassword=REPLACE_WITH_LOCAL_SECRET
```

自发行版 APK 会生成在 `build/app/outputs/flutter-apk/app-direct-release.apk`。安装或交付前，检查包内 Dart AOT 和 libdovi 桥接库的 ELF Build ID 是否都与本次编译结果一致。校验不通过就不能分发。

```sh
flutter build apk --release --flavor direct --target-platform android-arm64
python3 tool/verify_android_release.py
```

如果电视只支持 32 位 ARM 应用，可以单独构建 ARMv7 的 Direct APK。两次构建会输出到同一个路径，所以先把 ARM64 安装包复制到交付目录，再构建 ARMv7。

```sh
flutter build apk --release --flavor direct --target-platform android-arm
python3 tool/verify_android_release.py --abi armeabi-v7a
```

交付时按架构区分文件名，例如 `Jellume-1.3.0-direct-armv7.apk`。

Google Play 版本使用以下命令构建包含 ARMv7 和 ARM64 的 AAB，并逐个校验两种架构的 Dart AOT 和 libdovi 桥接库。iOS 的归档、签名和商店提交见 [iOS 发布指南](IOS_RELEASE.md)。

```sh
flutter build appbundle --release --flavor play --target-platform android-arm,android-arm64
for abi in armeabi-v7a arm64-v8a; do
  python3 tool/verify_android_release.py --flavor play --aab build/app/outputs/bundle/playRelease/app-play-release.aab --abi "$abi"
done
```

## 原生集成测试

请使用专用的测试模拟器或设备，部分流程会操作安全存储和设置。各平台的构建和原生测试需要串行运行。跑完 iOS 测试后，如果要构建 Android release，请执行上面的完整构建命令，避免 `--no-pub` 继续沿用测试插件的注册文件。

合成媒体测试需要 Node.js、Python 3、Pillow 和带 libx264 的 ffmpeg。部分单元测试也会用到 Node.js。先在项目根目录准备素材并启动服务：

```sh
python3 -m venv .tmp/venv
.tmp/venv/bin/python -m pip install Pillow
.tmp/venv/bin/python tool/generate_fixture.py
node tool/fixture_server.cjs
```

服务只监听开发机的 `127.0.0.1:5277`。在同一台 Mac 上另开一个终端运行 iOS 测试。下面以 DLNA 为例，把 `IOS_SIMULATOR_UDID` 换成模拟器 ID。测试会用回环网络模拟电视，覆盖发现、重新搜索、拒播、视频分段读取和结束投屏。其他测试入口见 [integration_test/](integration_test/)。

```sh
flutter drive --driver=test_driver/integration_test.dart \
  --target=integration_test/dlna_native_test.dart -d IOS_SIMULATOR_UDID
```

要验证手机上的 HLS 中转，先用上面的生成命令准备合成媒体，再将测试目标改为 `integration_test/default_bitrate_native_test.dart`。测试使用本机的主清单、子清单和两秒一个的 MPEG-TS 分片，检查原生播放器的本地地址、视频宽度及跨分片播放进度。

用同一份合成视频运行 `integration_test/strm_playback_native_test.dart`，可验证 Emby STRM 的直链跳转、HTTP 403 回退、两种手动模式、跳转进度和所选版本的进度回传。测试用本机代理模拟 Emby 和片源服务。Android 端请先按下文转发 5277 端口。本次在 Android TV API 34 模拟器上用 `-gpu swiftshader -feature GuestAngle` 启动模拟器，解决了 `EGL_BAD_ATTRIBUTE`，已确认测试视频能正常显示。

将测试目标改为 `integration_test/network_proxy_native_test.dart` 可验证手机和平板忽略已保存的代理，电视端通过代理完成播放协商、HLS 和原画播放及进度回传。在 Android TV 模拟器上，请先运行 `adb -s DEVICE_ID reverse tcp:5277 tcp:5277`。若模拟器无法输出画面，可以加上 `--dart-define=HEADLESS_VIDEO_TEST=true`，仅验证解码和进度。Apple TV 还需先运行 `python3 tool/generate_tvos_fixture.py`，再使用 `flutter-tvos drive` 运行同一测试。合成服务端口默认为 `5277`。如需更换，请给服务设置 `JELLUME_FIXTURE_PORT`，并通过 `--dart-define` 给应用传入相同的值。

在 Android TV API 34 和 tvOS 27.2 模拟器上，已用遥控器按键验证代理类型选择、关闭键盘、开关代理和返回后的焦点恢复。两个平台的 HLS、原画和进度回传请求均经过本机测试代理。Android TV 模拟器在开启和关闭代理时均报 `EGL_BAD_ATTRIBUTE`，因此该平台使用无画面模式验证播放。尚未实测电视真机画面。

### Android 真机性能采样

把 `ANDROID_DEVICE_ID` 换成设备 ID，使用仓库里的运行器校验并安装独立测试包。直接在个人手机上运行普通的 `flutter drive`，可能会卸载正式包并删除数据。

```sh
adb -s ANDROID_DEVICE_ID reverse tcp:5277 tcp:5277
python3 tool/run_android_test.py ANDROID_DEVICE_ID --output .tmp/performance/run.json
python3 tool/performance_report.py .tmp/performance/run.json
adb -s ANDROID_DEVICE_ID reverse --remove tcp:5277
```

验证 Android 投屏时，保留同一个端口映射，把运行器参数改为 `--mode debug --target integration_test/dlna_native_test.dart`。模拟器的帧率和真机表现需要分开测量。采样方法和数据见 [性能记录](PERFORMANCE.md)。

## 项目导航

[协议与状态](lib/core/) · [页面与玻璃组件](lib/ui/) · [播放器与投屏](lib/player/) · [加密同步](lib/sync/) · [本地化](lib/l10n/) · [维护约定](AGENTS.md) · [隐私政策与使用条款](legal-site/README.md)

## 许可证

Jellume 主项目采用 [MIT 许可证](LICENSE)。第三方依赖和 Git 子模块适用各自的许可证。
