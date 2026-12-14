# GitHub Actions 发布流程

## Android

1. 在 `pubspec.yaml` 里更新语义化版本号和构建号，把发布提交推到 `main`，再给同一个提交打上对应的 `v<版本>` 标签并推送。
2. 从 `main` 手动运行 Actions 里的 `Android release`。默认情况下，任务不带签名凭据，会构建 ARM64 和 ARMv7 两个 Direct APK，以及同时包含 `armeabi-v7a` 和 `arm64-v8a` 的 Play AAB。构建完成后，它会校验包标识、构建号、ABI 和两种架构的 Dart AOT ELF Build ID。
3. 发布到 Google Play 时，填入 `release_tag`、勾选 `publish_play`，简体中文版本说明可按需填写。工作流完成签名后，会继续校验上传证书和 AOT，读取 Play 上已有的版本号，再上传到 Alpha。如果 Play 上已有正在进行的审核，提交会报错，并保留原有审核。

`google-play-alpha` 环境只接受来自 `main` 的部署。先在 Play Console 注册一个独立于 Direct 的上传密钥，给 `app.altriayu.jellume.play` 的服务账号授予发布到测试轨道的权限，再配置 Google Workload Identity Federation，只允许这个仓库的 `google-play-alpha` 环境换取服务账号凭据。

| 类型 | 环境项 |
| --- | --- |
| Secret | `PLAY_UPLOAD_KEYSTORE_BASE64`、`PLAY_UPLOAD_STORE_PASSWORD`、`PLAY_UPLOAD_KEY_PASSWORD` |
| Variable | `PLAY_UPLOAD_KEY_ALIAS`、`PLAY_UPLOAD_CERT_SHA256`、`DIRECT_SIGNING_CERT_SHA256`、`PLAY_WORKLOAD_IDENTITY_PROVIDER`、`PLAY_SERVICE_ACCOUNT` |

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
