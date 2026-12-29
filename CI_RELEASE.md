# GitHub Actions 发布流程

## Android

1. 在 `pubspec.yaml` 里更新语义化版本号和构建号，把发布提交推到 `main`，再给同一个提交打上对应的 `v<版本>` 标签并推送。
2. 从 `main` 手动运行 Actions 里的 `Android release`。默认情况下，任务不带签名凭据，会构建 ARM64 和 ARMv7 两个 Direct APK，以及同时包含 `armeabi-v7a` 和 `arm64-v8a` 的 Play AAB。构建完成后，工作流会校验包标识、构建号和 ABI，再逐个架构核对 Dart AOT 和 libdovi 桥接库的 ELF Build ID。
3. 发布到 Google Play 时，填入 `release_tag`、勾选 `publish_play`，简体中文版本说明可按需填写。工作流完成签名后，会继续校验上传证书、Dart AOT 和 libdovi 桥接库，读取 Play 上已有的版本号，再上传到 Alpha。如果 Play 上已有正在进行的审核，提交会报错，并保留原有审核。

`google-play-alpha` 环境只接受来自 `main` 的部署。先在 Play Console 注册一个独立于 Direct 的上传密钥，给 `app.altriayu.jellume.play` 的服务账号授予发布到测试轨道的权限，再配置 Google Workload Identity Federation，只允许这个仓库的 `google-play-alpha` 环境换取服务账号凭据。

| 类型 | 环境项 |
| --- | --- |
| Secret | `PLAY_UPLOAD_KEYSTORE_BASE64`、`PLAY_UPLOAD_STORE_PASSWORD`、`PLAY_UPLOAD_KEY_PASSWORD` |
| Variable | `PLAY_UPLOAD_KEY_ALIAS`、`PLAY_UPLOAD_CERT_SHA256`、`DIRECT_SIGNING_CERT_SHA256`、`PLAY_WORKLOAD_IDENTITY_PROVIDER`、`PLAY_SERVICE_ACCOUNT` |

### Google Play 提交前检查

- 在勾选 `publish_play` 前完成 [Play Console 应用内容检查](https://support.google.com/googleplay/android-developer/answer/9859455?hl=en)。核对隐私政策、广告、目标受众、内容分级、应用访问权限和数据安全表。按[审核访问步骤](IOS_RELEASE.md#审核访问)在控制台填写英文说明和专用账号，覆盖手机及 Android TV。不要把凭据写进版本说明、仓库或 Actions 日志。
- 在本次 Play AAB 的合并清单中核对目标 API、网络、音频和唤醒锁等权限。检查 `tool/ci_android_release.sh` 的权限校验结果，确认未引入 `USE_BIOMETRIC`、`USE_FINGERPRINT` 或 Direct 专用的 `REQUEST_INSTALL_PACKAGES`。从 Play 测试轨道安装后验证没有 APK 自更新入口，并用 Play 应用签名证书核对 Google 登录的 OAuth 配置。
- 依照 [Android 16 KB 页面大小指南](https://developer.android.com/guide/practices/page-sizes)检查 AAB 的打包配置、生成 APK 的 ZIP 对齐和 ARM64 原生库的 ELF 加载段对齐，覆盖 Flutter、mpv、libdovi 桥接库和 JNI 依赖。用 16 KB 环境验证冷启动和播放。ELF Build ID 校验只能确认编译产物是否一致。

## 两家商店的数据流清单

每次发布按平台记录实际启用的功能、接收方、发送时机、数据类型、用途、保留期限和删除方式。将结果与应用内提示、[公开隐私政策](https://jellume.altriayu.uk/privacy)、第三方 SDK 说明及商店表单逐项比对。有差异时先查清并同步更新。

| 功能 | 需要核实的数据和行为 |
| --- | --- |
| Jellyfin / Emby | 登录凭据、账号与设备标识、搜索、播放进度和观看记录分别发往哪里。核对外部封面、字幕和弹幕请求是否携带媒体服务器凭据。 |
| AI 字幕 | 获取模型、测试和翻译分别核对授权范围、服务地址、API 密钥、示例文本、字幕及上下文。检查拒绝、撤回和更换服务后是否停止未经授权的发送。 |
| Trakt | 核对授权账号、媒体编号、进度和观看事件。说明断开连接后本地数据及已上传记录如何处理。 |
| 云备份 | 区分备份密文、账号邮箱、OAuth 授权和请求元数据。核对密文内的服务器令牌、设备标识及 AI 密钥，区分删除本机连接、撤销授权和清除云端副本。 |
| 局域网 | 手机 DLNA 接收端可获得片名、播放地址和媒体流。电视扫码配置需核对配对浏览器可见的设置、配对确认及会话结束行为。 |
| Sentry 错误报告 | 核对崩溃、解码和连接失败是否逐次征求同意。检查拒绝后无上传、已授权报告最多重试 24 小时、预览中没有媒体或账号信息。核实 Sentry 项目的保留与删除设置，以及根据请求 IP 推断大致地区的处理。 |
| Android TV 卡顿报告 | 检查本机开关默认关闭，且不会通过备份或手机配对开启。开启后用合成视频验证慢起播和断流会静默上报，关闭后无上传、无提示。核对性能字段不含片名、观看位置、地址、凭据或设备标识，自动报告不落盘、不重试。 |

按 [Google Play 数据安全说明](https://support.google.com/googleplay/android-developer/answer/10787469?hl=en)覆盖同一包名在 Play 发布的所有在用版本及其 SDK，分别判断收集、共享、临时处理、是否可选和删除机制。逐项核实用户主动传输或端到端加密等例外的适用条件。Apple 的判断标准见 [iOS 隐私与权限](IOS_RELEASE.md#隐私与权限)。

填写 Play 的传输加密项时，检查所有纳入申报的用户数据及 SDK 流量。媒体服务器仍可使用 HTTP，本地 WebDAV、DLNA 和电视配对也要分别检查。即使备份正文或配对消息已加密，也要检查凭据和其他字段。只要有一条应申报的收集路径明文传输用户数据，就不能勾选全部加密。

### 上报配置与符号文件

Direct、Play 和未签名 IPA 构建使用仓库变量 `SENTRY_DSN`。只填写 Sentry 项目公开的 HTTPS 接收地址。该值会随客户端分发。未配置时上报功能关闭。tvOS 本地构建使用根目录说明中的 `--dart-define-from-file` 参数。

每次构建都要核对版本号、构建号和渠道。若需还原原生堆栈，在受控位置保存对应的 Apple dSYM、Android 未剥离符号及 R8 映射。Direct 连续构建两种架构时，下一次构建会覆盖 `build/app/outputs/mapping/directRelease/mapping.txt`。先保留对应文件，再切换架构。用 `sentry debug-files proguard uuid mapping.txt` 比对 APK 的 `assets/jellume-proguard.uuid`。发布工作流不会把符号文件或源码上传到 Sentry。

## Direct APK 和未签名 IPA 自动发布

每次推送到 `main` 都会触发 `Direct release`，多次发布按顺序排队运行。工作流会根据上一版 Direct 发行自动递增补丁版本号和 Android 构建号；如果 `pubspec.yaml` 里设置了更高的版本，则优先采用它。发行标签指向同时更新了 `pubspec.yaml` 的发行快照，普通分支提交和发行流程不会互相触发。对同一个提交重跑工作流时，会复用已分配的版本。

CI 通过后，工作流构建并校验 ARM64 和 ARMv7 两个 Direct APK。随后 macOS 任务使用同一提交、版本号和构建号执行 `flutter build ios --release --no-codesign`。打包脚本检查包标识、真机平台、版本、ARM64 架构和未签名状态，再将 `Payload/Runner.app` 打包为 `Jellume-<版本>-ios-unsigned.ipa`。此步骤无需 Apple 签名凭据。

只有 `main` 分支能使用 `android-direct` 环境。签名步骤导入原 Direct 密钥的独立 PKCS#12 副本，校验两个 APK 的包名、ABI、版本、历史证书和 Dart AOT。发布前会检查 `Jellume-<版本>-direct-arm64.apk`、`Jellume-<版本>-direct-armv7.apk` 和未签名 IPA 的 SHA-256。三个包及各自的 `.sha256` 文件全部上传成功后，工作流才会公开这份 GitHub Release。

| 类型 | `android-direct` 环境项 |
| --- | --- |
| Secret | `DIRECT_KEYSTORE_BASE64`、`DIRECT_KEYSTORE_PASSWORD` |
| Variable | `DIRECT_KEY_ALIAS`、`DIRECT_SIGNING_CERT_SHA256` |

可以从 [最新 Direct 发行](https://github.com/eater-altria/Jellume/releases/latest) 下载 APK。覆盖安装、冷启动和播放仍在专用 Android 真机上验收。

## 隐私站点

在 `legal-site` 环境中，配置 Cloudflare 站点所在账号的 `CLOUDFLARE_ACCOUNT_ID` 变量，以及限制了权限的 `CLOUDFLARE_API_TOKEN` Secret。之后从 `main` 手动运行 `Deploy legal site`，工作流会先检查构建和 Wrangler dry-run，再发布站点。

## iOS

GitHub Actions 负责运行模拟器构建和原生测试。TestFlight 发布仍按 [iOS 发布指南](IOS_RELEASE.md) 在本机归档和上传。Jellume 的 iOS App ID 已启用 Multicast Networking。归档前让 Xcode 自动更新描述文件，确认 `com.apple.developer.networking.multicast` 同时出现在描述文件和应用签名中。
