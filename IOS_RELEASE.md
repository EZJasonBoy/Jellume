# Jellume iOS 免费版发布指南

Jellume 的 Bundle ID 是 `app.altriayu.jellume`。用户打开应用后，可以直接连接自己的 Jellyfin 或 Emby 服务器，免费浏览和播放媒体。

## 构建与验证

用 Xcode 打开 `ios/Runner.xcworkspace`，选择 `Runner` scheme，为 Runner 目标配置现有的开发团队和发布签名。覆盖升级时使用相同的 Bundle ID。先更新 `pubspec.yaml` 的语义化版本号和构建号，确认构建号高于已上传版本，再依次执行以下命令。

```sh
flutter analyze
flutter test
flutter build ios --simulator --debug
flutter build ipa --release
```

生成的归档在 `build/ios/archive/`，IPA 在 `build/ios/ipa/`。用 Xcode Organizer 验证归档后，再上传到 App Store Connect。

在 TestFlight 上检查首次启动、从旧版本覆盖升级、连接服务器和实际播放。发布前还要确认，已保存的服务器和偏好设置在升级后能正常使用。

## 商店资料

在 App Store Connect 核对免费下载价格、旧版内购商品状态、商店描述、截图和 App 隐私申报。隐私政策和使用条款的本地维护说明见 [双语法律页面](legal-site/README.md)。

### 加密出口合规

本次不在法国发行。提交前在 App Store Connect 核对可用地区，确认未选择法国。按 Apple 的[加密文件要求](https://developer.apple.com/help/app-store-connect/reference/app-information/export-compliance-documentation-for-encryption/)，本次无需上传法国加密声明。以后新增法国时重新评估。美国出口分类、可能的报告义务及其他地区要求仍需单独核实。

上传 TestFlight 或送审前，按[出口合规流程](https://developer.apple.com/help/app-store-connect/manage-app-information/overview-of-export-compliance/)逐个核查 iOS 和 tvOS 交付包。

- `lib/sync/server_sync.dart` 使用 Dart 的 `cryptography` 包，通过 PBKDF2-HMAC-SHA256 派生密钥，以 AES-256-GCM 加密备份。核对 iCloud、WebDAV 和 iOS 上的 Google Drive。
- 从 1.26.3 起，电视扫码配置使用 AES-256-GCM。核对 `lib/core/remote/host.dart`、浏览器端的 `assets/remote/cipher.mjs` 和配对协议。手机包也要检查随 Flutter 资源打包的脚本。
- iOS 的 mpv 依赖包含 Mbed TLS 相关框架。核对归档内的二进制和 SDK，不能只按系统 HTTPS 作答。按问卷分别判断算法和协议的分类，不能凭算法名称推断整包豁免。

两端 Runner 均省略 [`ITSAppUsesNonExemptEncryption`](https://developer.apple.com/documentation/bundleresources/information-property-list/itsappusesnonexemptencryption)。上传后逐个检查 TestFlight 构建的合规状态，按实际打包内容填写问卷，留存分类依据、问卷结果及所需文件。

1.26.2（145）的两个归档都包含扫码配对脚本。[XChaCha 的 IETF 草案](https://datatracker.ietf.org/doc/draft-irtf-cfrg-xchacha/)已过期。此次在“App 信息”的加密文稿问卷中同时勾选标准算法和未被国际标准组织认定为标准的算法，法国分发选择“否”。页面要求附上美国工业与安全局（BIS）的 CCATS 批准表，缺少附件时无法保存。

1.26.3（146）已将电视扫码配对改为 AES-256-GCM。核对两个归档中的配对脚本和 App Store 供应地区后，iOS 和 tvOS 构建问卷均选择在 Apple 操作系统之外使用标准加密算法，法国分发选择“否”。两份问卷均已保存，无需附加 CCATS 文件。此结果只适用于本次构建和发行范围，不能代替其他出口合规判断。

### 隐私与权限

1. 在 Xcode Organizer 为本次归档生成隐私报告，按 [Apple 的 SDK 要求](https://developer.apple.com/support/third-party-SDK-requirements/)核对 Flutter、GoogleSignIn、存储、文件选择和播放器依赖的隐私清单及适用的签名要求。检查文件时间戳、磁盘空间、UserDefaults 等 API 的实际用途与原因代码。tvOS 另查 Top Shelf 扩展。
2. 对照[两家商店的数据流清单](CI_RELEASE.md#两家商店的数据流清单)和 [App 隐私定义](https://developer.apple.com/app-store/app-privacy-details/)，逐项判断开发者或第三方合作伙伴能否在完成实时请求后继续访问数据，记录用途、身份关联及跟踪情况。可选功能也要核查。
3. iOS 的 GoogleSignIn 10.1.0 清单列出姓名、邮箱、电话、粗略位置、用户与设备标识、其他使用数据及其他数据，部分用途包括分析。按实际 SDK 配置和服务方说明核实这些项目与公开政策的差异。不能仅凭 Drive 的 `drive.appdata` 文件范围或 `NSPrivacyTracking=false` 填写“未收集数据”。
4. 在真机上检查局域网提示、拒绝授权后的操作及 DLNA 发现。核对多播和 iCloud 容器授权、CloudKit 生产环境、Google 登录回调和备份恢复。验证文档导入导出不会意外请求相册、相机或麦克风权限。

### 审核访问

按 [App Review 指南](https://developer.apple.com/app-store/review/guidelines/)准备以下资料。Google Play 的应用访问说明也可复用这套步骤。

- 由发布方自建外网可访问、证书有效的 HTTPS 审核专用服务器，提供可重复登录的非管理员测试账号和合成或已获授权的媒体、字幕。审核期间保持在线，避免地域限制、一次性验证码、内网或 VPN 依赖。只在商店审核专用字段填写地址和凭据。
- 用干净安装从外网走一遍添加服务器、登录、进入指定媒体库、播放指定影片、切换字幕、退出并继续观看。写明服务器类型、路径前缀和可测试的片名。电视端写明遥控器操作，扫码配置可选。
- 说明媒体来源及授权、可选服务的开启条件和测试方法。核实拒绝 AI 授权仍能使用普通字幕，未连接 Trakt 或云盘也能播放。若审核其他功能需要额外配置，提供可复现的访问方式。核对支持链接、隐私链接、年龄分级和截图，避免把占位功能列为卖点。
