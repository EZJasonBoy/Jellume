<p align="center">
  <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <img src="assets/branding/jellume-icon.png" alt="Jellume app icon" width="96">
</p>

<h1 align="center">Jellume</h1>

<p align="center">
  Watch your Jellyfin and Emby libraries on your phone, tablet or TV.
</p>

<p align="center">
  <a href="https://apps.apple.com/app/id6826261856"><strong>App Store</strong></a> ·
  <a href="https://play.google.com/store/apps/details?id=app.altriayu.jellume.play"><strong>Google Play</strong></a> ·
  <a href="https://github.com/eater-altria/Jellume/releases/latest"><strong>Download Android APK</strong></a>
</p>

<p align="center">
  <a href="https://testflight.apple.com/join/mhN9Z3Xh">Join TestFlight</a> ·
  <a href="https://play.google.com/apps/testing/app.altriayu.jellume.play">Google Play beta</a> (<a href="https://groups.google.com/g/jellume-test">join the testing group first</a>)
</p>

<p align="center">
  <a href="#features">Features</a> ·
  <a href="#screenshots">Screenshots</a> ·
  <a href="#getting-started">Getting started</a> ·
  <a href="#development-and-builds">Development and builds</a>
</p>

## Features

- **Search** · Enter letters or keywords to find movies, series, collections, episodes and music albums on the current server.
- **Library management** · Switch Jellyfin and Emby servers and accounts, filter by type, genre or tag, manage favorites and watched status, and export poster collages.
- **Series and progress** · Browse history by series, autoplay across seasons, skip intros and credits or stop after an episode.
- **[Trakt](#trakt)** · Sync watch history per server account and resume across devices and servers. If progress conflicts, choose where to resume or start over.
- **Sources** · Compare resolution, dynamic range, audio format, size and bitrate on the detail page. Select a card or open **All** to switch versions. Badges use server metadata and bundled [Nuvio Badge Kit](https://github.com/jyotiprakash101/nuvio-badge-kit) artwork ([MIT](assets/badges/LICENSE)). Unknown dynamic range is omitted.
- **Playback and quality** · Switch versions, choose original quality or a transcoding bitrate, jump to chapters and change audio tracks. Set separate Wi-Fi and cellular defaults on mobile.
- **Playback preferences** · Remember audio and speed per series and keep single, dual or disabled subtitle settings per season.
- **[Online subtitle search](#subtitle-search-and-timing)** · Search Xunlei by English or Chinese title or episode number. Compare language, format and duration, then load a result directly.
- **[Automatic subtitle alignment](#subtitle-search-and-timing)** · Use another track to correct offsets and drift. Enable alignment after download or fine-tune the delay manually and apply it to a season.
- **[AI subtitle translation](#ai-subtitle-translation)** · Connect an OpenAI-compatible provider and choose a target language for each track. Translate the current scene first, opt into automatic translation per season and export SRT on mobile.
- **Danmaku** · Load timed comments from server plugins, a Dandanplay-compatible API or XML and JSON files. Adjust size, opacity, screen coverage and timing.
- **Gestures and casting** · Swipe to seek or adjust brightness and volume, hold to change speed, capture frames and cast over DLNA on mobile. Compatible Android devices also support picture-in-picture.
- **TV controls** · Navigate Android TV and Apple TV, select episodes and switch subtitles by remote. Scan a QR code to configure servers and playback from your phone.
- **Encrypted backups** · Back up and restore connections and settings with iCloud, Google Drive or WebDAV. Use WebDAV across Apple and Android devices.
- **Appearance and languages** · Enjoy glass controls, light and dark themes and high contrast mode in English, Japanese, Simplified Chinese or Traditional Chinese.

## Screenshots

| Home | Servers | Watch history | Settings |
| :---: | :---: | :---: | :---: |
| ![Featured titles and Continue Watching](assets/readme/home.jpg) | ![Jellyfin and Emby connections](assets/readme/servers.jpg) | ![Watch history and watched status](assets/readme/history.jpg) | ![Settings categories](assets/readme/settings.jpg) |

## Star History

<a href="https://www.star-history.com/?type=date&repos=eater-altria%2FJellume">
 <picture>
   <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/chart?repos=eater-altria/Jellume&type=date&theme=dark&legend=top-left" />
   <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/chart?repos=eater-altria/Jellume&type=date&legend=top-left" />
   <img alt="Star History Chart" src="https://api.star-history.com/chart?repos=eater-altria/Jellume&type=date&legend=top-left" />
 </picture>
</a>

## Getting started

Jellume is a free Flutter client for iOS, iPadOS, Android, Android TV and Apple TV. Bring your own Jellyfin or Emby server and account. You can build and run Jellume independently of the desktop project.

1. Open **Servers → Add Server** and select Jellyfin or Emby.
2. Enter your server URL, including any reverse proxy path prefix, and sign in.
3. Pick a title from Continue Watching, a library or search results and press Play.

Visit the [website](https://jellume.altriayu.uk/), [privacy policy](https://jellume.altriayu.uk/privacy) or [terms of use](https://jellume.altriayu.uk/terms) in English or Chinese. **Settings → About** shows your version and build number and links to [GitHub](https://github.com/eater-altria/Jellume) and the [Telegram group](https://t.me/AltriaJellume). Devices without a browser display a QR code.

The **Direct** Android build can check for updates under **About**. It compares build numbers, downloads the ARM64 or ARMv7 APK and verifies its SHA-256, package name, signature and build number before opening the system installer. You may need to allow Jellume to install apps. You can cancel the download or get the APK from GitHub.

On Android TVs without a per-app permission page, Jellume checks the system-wide setting for installation from unknown sources. If needed, it tries to open the list of installation sources, the TV’s security settings or the main settings screen. The available options depend on the TV firmware. Confirm the update in the system installer.

## Watching your library

### Source badges

Open **Settings → Lists → Source badges**. Obsidian works offline out of the box. Choose Obsidian, Prism, Neon, Cinema or Liquid, or enter a custom Nuvio pack URL. Select **Save and preload** to download or refresh the icons. Jellume matches enabled entries in `filters` by `id` or `name` and reads `imageURL`. It also accepts a simple map such as `{"4K":"4k.webp","HDR10":"hdr10.png"}`. Relative paths resolve against the JSON URL.

Use HTTPS or a local IP address over HTTP. Only the 20 supported badge types are eligible. The JSON file and each static image are limited to 1 MiB each, with images up to 2048 × 1024. A failed refresh leaves the previous pack active. Detail pages use local files and fall back to bundled artwork for missing icons. The URL and images stay on this device. If tvOS clears its cache, preload again. **Restore built-in badges** removes the downloaded pack.

### Browse and organize

Swipe through up to ten featured titles or use Left and Right on a TV remote. Long-press a favorite on Home to remove it or change its watched status. History groups episodes by series and shows the last episode you watched. Open a series to see individual episodes.

Filter by type, genre or tag. Open an album to browse tracks, or export a collection of film and TV posters as a single JPEG or PNG on mobile. The interface supports English, Japanese, Simplified Chinese and Traditional Chinese, light and dark themes, and solid backgrounds in high contrast mode.

### Resume and autoplay

Smart resume and autoplay are on by default. Open **More playback settings → Episodes** to switch within the current season. Episode lists load in pages of 24. Smart resume checks the full series in the background, so you can browse while it finds your place.

After an episode, play the next one immediately or cancel the ten-second countdown. You can also choose to stop after the current episode. Autoplay uses server numbering to cross seasons and skips season zero and unnumbered episodes.

With smart resume on, Jellume queues up to 50 failed progress updates per server account. It checks at startup, on foregrounding and on account changes, then retries every minute in the foreground. Watched items and newer or further progress on the server take precedence. Without a last-played timestamp, a recent restart on another device can be hard to detect.

Enable the skip button in playback interface settings. Jellume uses Jellyfin media segments, Emby chapter markers or recognizable chapter names. If those are missing, set intro and credit durations per season in the series playback settings. Zero disables a duration. The button appears during the relevant segment and waits for you to press it.

### Player controls and quality

On phones and tablets, swipe horizontally to seek. Swipe vertically on the left for brightness or on the right for volume. Hold the left or right side for temporary 0.5× or 2× playback. Change these speeds in gesture settings. You can move subtitles, danmaku and supported picture-in-picture controls into the overflow menu. Picture-in-picture requires a compatible Android device running Android 8.0 or later.

Jellume remembers the audio track and manually selected speed per series and account. Subtitle choices, including dual tracks and subtitles off, apply per season. Temporary speed changes and imported or downloaded subtitles last only for the current session. Load danmaku from a server plugin, a custom API or XML and JSON files.

Original quality requests the selected source file. Choose 80, 40, 20, 10, 5 or 2 Mbps to request server transcoding. On mobile, set separate Wi-Fi and cellular defaults under **Settings → Playback**. Both start at original quality. Automatic transcoding requires a known network type and explicit permission from the server. TV users select a bitrate manually.

For remote STRM files, open **Servers → … → STRM playback** on an Emby connection. Each connection has its own setting on this device. Changes apply the next time you open a video in original quality. **Automatic** is the default. On Android TV, if Emby marks the selected source as remote and supports direct streaming of the original, Jellume tries the server first. It can try an eligible direct link on a connection failure, timeout, HTTP 404 or 5xx before media arrives. A server authentication or TLS error stops the attempt. In other cases, Automatic tries the direct link first and falls back to Emby if the link is unavailable or fails before media arrives. It keeps that route for seeks and retries and never starts a transcode on its own. **Server only** always uses Emby. **Direct link only** shows an error if the link is unavailable or fails.

Direct requests expose your network's IP address to the source. Jellume keeps the same User-Agent across redirects and sends no Emby authorization headers. Unauthenticated STRM direct links can use HTTP or HTTPS. Original-media redirects to public HTTP destinations remain available for servers that do not need an HTTP exception. Resolved domains are compatible with system TUN Fake IPs (`198.18.0.0/15`, such as Surge or Clash). Links that require other headers or target loopback, link-local, or other private IPs remain ineligible. Choose **Server only** for sources only Emby can reach. Emby still manages playback progress and subtitles. This setting leaves local files, fixed bitrates, Jellyfin and DLNA unchanged.

On Android, **Settings → Playback → External player → Use external player** is off by default. When enabled, an external player such as DV Player takes priority for original-quality Dolby Vision sources. Jellume passes the title, resume position, request headers and external text subtitles, then reports the returned position to the server. Danmaku is unavailable during external playback. If the external player cannot launch, Jellume tries the built-in player.

Phones, tablets and Android TV normally use mpv for original files. TrueHD can decode to PCM. If automatic selection fails, the player tries a compatible track in the same language. Hardware video decoding can fall back to software without changing your preference. Under **Playback → Cache**, the default read-ahead and back buffer limits are 128 MiB and 32 MiB. Changes apply on the next mpv playback.

The mobile player relays transcoded HLS through loopback and rejects playlists with `EXT-X-CONTENT-STEERING` or `EXT-X-DEFINE`. For [stream retries and device-specific behavior](README.zh-CN.md#功能一览), see the detailed Chinese notes.

### Checking Dolby Vision on Android phones, tablets and TVs

To test the built-in player, turn off **Use external player** and enable **Prefer hardware decoding**. On a physical Android TV also enable **Prefer direct MediaCodec decoding** under **Settings → Video**. Play the original file and open **Playback settings → Video decoding**. For an MKV, MP4, M4V or MOV with one unrotated HEVC video track marked as Dolby Vision by the server, Jellume checks the display’s capabilities and tries Media3. A dedicated hardware decoder must accept the file’s actual Profile 5, 7 or 8 configuration and render a frame to a separate `SurfaceView`.

The row shows the active profile and decoder name. The RPU indicator checks for a Dolby metadata header in the first few compressed samples sent to the decoder. BT.2020 PQ appears only when reported by the decoder. Neither confirms that a panel applies the metadata. With the synthetic `03-DV81-Step4s` sample, look for changes at 4 and 8 seconds. The matching HDR10 and steady Dolby Vision controls should stay constant. To inspect the latest decoder events and any available display-layer information during playback, run `sh tool/check_android_dolby.sh -s DEVICE_ID`.

On a compatible TV, check for the Dolby Vision notification or picture mode. Compare its timing with Jellume’s decoder, `firstFrame=true` and `rpu=true`. Some TVs expose `showDoViToast` for all inputs. An old event or a BT.2020 PQ layer alone cannot distinguish Dolby Vision from HDR10. Both an original 8.1 file and a converted Profile 7 file can show Profile 8. Look for `tvProfile=7 retry=8.1` immediately before the new decoder starts to identify automatic conversion.

If the row reads **mpv**, the dedicated Dolby Vision decoder is inactive. Decoder or track incompatibility can return playback to mpv using the same original stream, position and server session. Network or authentication failures remain playback errors. Media3 targets up to 128 MiB of forward buffering in memory and uses its own subtitle renderer. External UTF-8 text tracks use plain text, and external SUP tracks use the bitmap overlay. Full ASS styling and Profile 7 enhancement-layer processing remain unverified.

Starting with Direct 1.33.1, Android 8 and later can decode TrueHD to PCM through the [Media3 FFmpeg audio extension](https://github.com/putdotio/media3-ffmpeg-decoder) while keeping Dolby Vision video on the hardware decoder. Audio and video share one player clock. Saved audio choices use file order across both decoders. If the saved track is unavailable, Jellume keeps the playable track and indicates this in Playback settings. Manually selecting an unsupported track can still switch playback to mpv. Android 7 keeps the platform audio path. Atmos object rendering and audio bitstream passthrough remain unverified.

On an Android 17 phone, Direct 1.31.1 used HEVC and showed an SDR layer for the synthetic 4K Profile 8.1 MKV. Direct 1.33.0 (165) played the same file through `c2.qti.dv.decoder` with `video/dolby-vision`. Jellume detected the RPU header and rendered the first frame. Android reported a separate 10-bit BT.2020 PQ video layer alongside the sRGB interface and an active HDR layer. The gray chart changed brightness every four seconds with a constant base image.

The same phone also played the 4K Profile 7 MEL MKV `04-DV7-MEL-Step4s` with its AAC track in Direct 1.33.0. The dedicated decoder reported Profile 7 and the RPU header was detected. The 10-bit BT.2020 PQ video layer stayed active during sampling, and the gray chart changed brightness every four seconds. These checks do not establish FEL reconstruction, Profile 5 playback or output on other displays.

A separate Profile 7 file with multiple audio tracks exposed an audio fallback after the first video frame in 1.33.0. On the same phone, Direct 1.33.1 (166) decoded DTS-HD and TrueHD through FFmpeg while keeping the Dolby Vision decoder and 10-bit HDR layer active. Reopening the file restored TrueHD immediately. Audio, picture and synchronization were confirmed during playback. The diagnostic script reports `audio=rendered` and `audio=advancing` with the audio format. Check for a later `backend=mpv` event before assuming the initial decoder is still active.

An Android API 34 emulator verified MKV and MP4 identification, mpv recovery and handling of HTTP 403. Run `python3 tool/run_android_test.py DEVICE_ID --mode debug --target integration_test/android_dolby_native_test.dart` on a dedicated SDR emulator. Add `--define EXPECT_DOLBY_VISION=true` on a dedicated Dolby Vision phone to require native first-frame and RPU evidence. The test serves its own synthetic file.

For the optional TrueHD and FLAC test, run `bash tool/generate_truehd_fixture.sh` with Python 3 and FFmpeg, start `node tool/fixture_server.cjs` and run `adb -s DEVICE_ID reverse tcp:5277 tcp:5277`. Add `--define DV_MULTIAUDIO=true` to the Android command above. With `EXPECT_DOLBY_VISION=true` the test checks audio output after restoring TrueHD and switching to FLAC and back. Remove the forward with `adb -s DEVICE_ID reverse --remove tcp:5277`.

### Checking Dolby Vision on iPhone and iPad

In 1.36.0, turn on **Prefer hardware decoding** and choose **Original**. The iOS player checks the system’s Dolby Vision mode and hardware HEVC support when opening a file. For a compatible indexed MKV, Jellume checks for Dolby metadata, keeps Profile 8.1 or converts Profile 7 to 8.1, and sends the original base video to an AVPlayerLayer through local fragmented MP4. Profile 7 enhancement video is discarded, including any extra FEL picture data. The server supplies the original file. The player enables [per-frame HDR metadata](https://developer.apple.com/documentation/avfoundation/avplayeritem/appliesperframehdrdisplaymetadata) without attaching a second 8-bit video output.

**Playback settings → Video decoding** shows AVPlayer, the profile and the RPU check for the local MKV path. Try `02-DV81-Steady.mkv` first. Its gray steps should stay constant. Then compare `03-DV81-Step4s.mkv` and `04-DV7-MEL-Step4s.mkv` at 4, 8 and 12 seconds on the same screen. [System capabilities](https://developer.apple.com/documentation/avfoundation/avplayer/availablehdrmodes) and the RPU check alone cannot confirm how the screen renders each frame. Physical display behavior still needs verification.

Select TrueHD to try local lossless FLAC, with one AAC retry if needed. This path has no TrueHD passthrough or Atmos object rendering. Embedded PGS, SubRip, WebVTT and plain ASS/SSA dialogue are supported. Switching audio can briefly interrupt playback. The speed indicator averages incoming network traffic over about three seconds. When the buffer is full, it can read zero.

A compatible Dolby Vision MP4, M4V or MOV with at most one audio track and no embedded subtitles can open directly in AVPlayer. This direct path does not inspect individual RPUs. The in-app screenshot command is unavailable during native Apple playback. Other files, fixed-bitrate streams and unsuccessful native decoder attempts use mpv. Origin authorization or transport errors remain visible.

On dedicated iPhone 16 Pro and iPad Pro simulators running iOS 26.2, the native muxer preserved 576 RPUs per 4K test file. Metadata stayed constant in 02 and alternated every four seconds in 03, 04 and 06. AVPlayer played the actual FLAC and AAC audio renditions across a segment boundary. The playback controls and subtitle tests used an SDR video control.

The iOS target links the local Swift package in `apple/Package.swift`. It keeps MPVKit 1.0.0’s FFmpeg and libdovi in `JellumeDolbyMux.framework`, separate from the mobile mpv libraries. To repeat these checks, generate the two sets of fixtures from [tvOS playback tests](#tvos-playback-tests), start the loopback server on port 5279 and run `integration_test/ios_dolby_native_test.dart` and `integration_test/tvos_dolby_native_test.dart` on an iOS simulator. To include the optional 4K checks, copy the four MKVs from the 1.36.0 test pack into `.tmp/fixture/dv/` and add `--dart-define=JELLUME_DV_STEP_SAMPLES=true` to the second test.

### Subtitle search and timing

For Jellyfin STRM playback, Jellume matches sidecar subtitles against the original `.strm` path when available. If Jellyfin returns only a remote video URL, Jellume uses the tracks associated with that version. When Jellyfin supplies a shared file path, Jellume requests the subtitle through the server’s subtitle API. The device needs no SMB access.

On first playback with automatic selection and no active embedded subtitles, Jellume loads the default external subtitle or the first eligible track. Saved choices, language preferences and disabled subtitles still apply. The external subtitle rule controls which tracks appear in the list.

Open **Subtitles → Search subtitles**, check the title and add an episode number such as `Demo.S01E03`. Submitting sends the query to Xunlei. Only the selected file downloads, without media server credentials. Use subtitles you have permission to download. Apple TV converts downloads to plain SRT.

Under **Subtitles → Subtitle timing**, use these options together or separately without changing the source file.

- **Manual delay** moves both tracks. Subtract time for late subtitles or add time for early ones. Adjust by 0.1, 1 or 5 seconds and optionally save the offset for the season.
- **Automatic alignment** compares one readable text track with another. Preview the result, apply it or undo it for this session. Optional alignment after download requires an 85% match. A high score cannot guarantee a dialogue match.

Alignment supports SRT, WebVTT, ASS and SSA and can correct drift, local shifts and offsets up to ±60 seconds. Experimental on-device voice analysis can help when no reliable reference track exists. It requires range requests and an original MP4, M4V, MOV, MKV or WebM file with one embedded audio track and a duration of one minute to 24 hours. Sampling can read up to 96 MiB. [Native tests](integration_test/local_pcm_native_test.dart) use synthetic media. Real dialogue and codec coverage still need testing.

The Dart timing algorithm adapts [FFsubsync](https://github.com/smacke/ffsubsync), copyright 2019 Stephen Macke, under the [MIT license](lib/player/subtitle_sync/LICENSE.ffsubsync).

### AI subtitle translation

Add an OpenAI Chat Completions compatible service in **Settings → AI configuration**. Enter the base URL including the version path, API key and model. Remote endpoints require HTTPS. Only loopback IPs allow HTTP without a key. Testing sends a sample subtitle.

Open **Subtitles → AI subtitle translation** to choose the source and target language for each track. Review the endpoint and model before authorizing. The provider receives the full text in batches, line numbers, surrounding text, target language, model and configured key. Charges may apply. Translation starts near the playhead and shows the original text while waiting or on failure.

Automatic translation for matching episodes in the same season requires separate opt-in. Revoke authorization in AI settings to stop future requests. Data already sent cannot be recalled. Image-based and burned-in subtitles are unsupported. Mobile users can export finished translations as SRT. Translations stay off the media server and DLNA stream.

Service credentials use secure storage. The local translation cache contains plain text and can be cleared in AI settings. Encrypted backups include service details, keys and language preferences but exclude cached translations. Restoring replaces the entire provider list, even with an empty list. Older backups without AI settings leave those settings intact.

### DLNA casting

On Android and iOS phones and tablets, tap the cast icon beside the battery indicator and choose a DLNA receiver on the same network. Keep the app in the foreground while it relays the original file. The receiver must support the container and codecs. External subtitles and danmaku stay on the sending device.

Ending a cast pauses local playback at the last confirmed TV position. Discovery on iOS requires local network access and the multicast entitlement. Apple TV can receive through a compatible third-party app such as [8player](https://08software.com/8player). Jellume on TV cannot send casts.

### Trakt

Open **Settings → General → Between devices → Trakt** and follow the device code instructions. Enable sync separately for each server account. Jellume matches movies and episodes by external IDs and checks progress on Home, on detail pages and before playback. Home considers up to 12 recent Trakt entries with unique local matches.

If progress conflicts, choose the server position, Trakt position or a fresh start. Remote changes never seek during playback. Jellume checks history before retrying offline updates. Connecting does not bulk-import history, and changing watched status manually does not erase Trakt history.

Tokens use secure storage. Backups exclude Trakt credentials, settings, progress snapshots and pending events. Disconnecting clears local Trakt data and leaves uploaded history intact. Developers can [register a Trakt app](https://developer.trakt.tv/) and pass `--dart-define=TRAKT_CLIENT_ID=YOUR_CLIENT_ID`. Device authorization needs no embedded client secret.

Jellume uses Trakt but is not endorsed or certified by Trakt.

## Connections, backup and privacy

Jellume defaults to HTTPS when you omit the scheme. It never retries a failed HTTPS login over HTTP. For a Jellyfin or Emby server that only supports HTTP, enter `http://` explicitly. If you enter a hostname (including `localhost` or a name that resolves to a LAN address) or a public IP, check the host and port and choose **Continue with HTTP** before signing in. When setting up a TV through a paired browser, confirm on the TV. **HTTP can expose your account, password, token, playback URLs and media.**

Approval applies only to that saved connection on this device. Other connections and cross-origin redirects do not inherit it. The server list marks unencrypted connections. Choose **Servers → … → Revoke HTTP access** to require confirmation again without deleting login details. Backups exclude approvals. After restoring, these connections stay offline until you select and approve each one in **Servers**.

**Settings → Network settings → HTTP connection warning** is off by default. It controls additional warnings for private LAN and loopback connections. Turning it off cannot skip the hostname or public IP confirmation above. WebDAV and custom danmaku APIs still allow explicit HTTP only for private IPv4, IPv6 ULA and loopback IP literals. AI services allow HTTP only on a loopback IP without an API key. The TV and paired browser also have separate proxy controls.

Connections, tokens and device identities use platform secure storage. General preferences use SharedPreferences. Jellume does not save media login passwords, WebDAV passwords or backup passphrases. It uses system TLS validation and keeps media server credentials off external resource requests. Avoid sharing playback URLs because some contain tokens.

Under **Settings → General → Advanced**, customize the User-Agent, client name, device name and version across all servers. Clear a field to restore its default. These settings leave the device ID and credentials intact.

### Optional error reports

In builds with Sentry enabled, Jellume asks on the next launch after a recorded crash or unhandled app error. A failed playback attempt prompts immediately. If playback recovers after a decoder or audio fallback, the prompt waits until you pause or leave the player. Internal retries share a report. A later playback failure gets its own prompt.

Choose **View report** to inspect the event. **Don’t send**, Back and dismissing the dialog discard it. **Send report** authorizes only that event. If the connection fails, Jellume can retry while open for up to 24 hours. The local queue holds up to five approved reports. The system may clear the cache earlier.

**Automatic Android TV playback reports** are off by default. Builds with a valid Sentry configuration offer **Settings → Play → Playback diagnostics → Automatically report playback stalls**. Turn this on to send reports silently when foreground playback shows signs of slow loading, buffering, dropped frames or other stalls. Turning it off stops sampling and cancels pending sends. Automatic reports are never queued on disk or retried. The choice stays on this TV, is excluded from cloud backups and paired phone settings, and resets to off with the other defaults. Failures and recovered errors still use the separate prompt above.

Reports include the version, platform and event category. Error reports can include stack frames. Playback diagnostics can include stage timings, media format, codec, resolution, bitrate, decoder and fallback steps, HTTP status, relay and buffer statistics, frame counters, and coarse device and network conditions. Jellume omits titles, media and account IDs, playback positions, addresses, credentials, device identifiers, raw messages and player logs. Sentry receives the network request and may infer an approximate region from the IP address. Automatic SDK logs, tracing and session replay are disabled.

### Network proxy on Android TV and Apple TV

On the TV, open **Settings → Network settings**, select **HTTP**, **HTTPS** or **SOCKS5**, and enter a host and port or paste a URL such as `http://127.0.0.1:7890`. A pasted URL selects the matching type. **Use proxy** starts off and requires a valid address. Clearing the address turns it off. Use a proxy that requires no credentials. HTTP connects to the proxy without TLS. HTTPS connections to a proxy or a destination use system certificate validation.

The proxy handles all outgoing HTTP and HTTPS requests made by Jellume on the TV, including LAN requests, library access, artwork, video and HLS segments, subtitle search, AI translation, Trakt, WebDAV and the Google Drive API. If the proxy fails, those requests fail without a direct retry. Only use a trusted proxy, which can read unencrypted HTTP traffic. Local playback between the decoder and Jellume, incoming phone pairing, UDP discovery, system services such as CloudKit and sign-in, and external browsers are outside this setting.

To configure a TV from a paired phone, use **Settings → Network settings** in the browser, save and confirm on the TV. `127.0.0.1` refers to the TV itself. For a proxy on another computer, enter its reachable network address. The proxy type, address and switch are stored in platform secure storage and included in encrypted cloud backups. Restoring an older backup without proxy settings leaves the TV’s current proxy unchanged. The phone and tablet apps do not offer a proxy setting or activate a TV proxy on restore. When they update a shared backup, they preserve any TV proxy settings already in it.

### Encrypted backups

Open **Settings → General → Cloud backup** to preview, back up or restore connections and supported settings. All platforms back up the HTTP connection warning preference. TVs also back up proxy settings.

| Platform | Backup destinations |
| --- | --- |
| iPhone and iPad | iCloud (default), Google Drive, WebDAV |
| Apple TV | iCloud, WebDAV |
| Android and Android TV | Google Drive (default), WebDAV |

Use the same Apple account and passphrase to share an iCloud backup across Apple devices. WebDAV works across platforms. Older connection-only backups preserve local preferences. If a restored token returns HTTP 401, sign in as a local device. For Emby device approval, retry with the same server address and username after approval.

All providers use PBKDF2-SHA256 with 600,000 iterations and AES-256-GCM. iCloud checks private CloudKit record versions. Google Drive saves separate snapshots in `appDataFolder`. WebDAV uses strong ETags and the desktop-compatible `myjellyfinclient-servers-v1.json` file.

## TV setup and controls

### Set up a TV from your phone

1. Connect both devices to a trusted local network. On the TV, open **Settings → Remote configuration** or choose phone setup when adding your first server.
2. Scan the QR code, compare the six-digit codes and approve pairing on the TV. If necessary, switch to a network address the phone can reach.
3. Paste server URLs, test accounts and edit settings in the browser. Review your changes and save them to the TV. Save or discard drafts before using backup or Trakt. Sensitive actions require TV confirmation.

A QR code works once within three minutes. Only one phone can connect. Leaving the page, backgrounding the app or staying idle for ten minutes ends the session. Scan again after updating the TV app.

**Use a trusted LAN.** The initial page loads over HTTP, so an attacker on the network could replace its scripts. The pairing key is in the URL fragment. Configuration requests and responses use authenticated AES-256-GCM encryption. Existing server tokens, device IDs and AI keys stay on the TV. Changing an AI endpoint requires entering the key again.

### Remote controls

Use Left and Right to move between the five top tabs, Select to open one and Down to enter its content. Open a row heading for the full list. Reduced motion disables animated transitions.

With playback controls hidden, press Select to pause or resume, Left or Right to seek and Up or Down to show controls. From Play, press Up to reach the timeline, then Up again to reach Close. Press Back to close menus, hide controls and exit in sequence. Focus returns to the button that opened a menu.

### Android TV

Direct and Google Play builds include the TV interface. Choose ARMv7 for TVs limited to 32-bit apps. Physical TVs prefer direct MediaCodec decoding by default. If video appears corrupted, disable that option under **Settings → Video** and reopen the title. For rendering issues, try Skia compatibility mode and force-stop the app before restarting. Skia leaves video acceleration settings unchanged.

For on-demand video in original quality, Android TV runs the local relay in a separate Dart isolate. The speed indicator measures incoming media bytes, so it can fall to zero while mpv has enough data and stops reading. mpv targets 2.5 seconds of buffered media at startup and 5 seconds after an underrun. In the final 30 seconds, two live samples can reduce the recovery target to 2.5–4.5 seconds when the estimated data shortfall plus a one-second margin allows it. After 5 seconds of startup, the initial target can drop to 1.5 seconds if video parameters are available and two consecutive half-second samples reach at least 125% of the reported source bitrate. Read-ahead uses that bitrate and the configured byte budget, up to 60 seconds or 30 seconds when memory is limited or unknown. These targets can add startup time on slow links. No buffer can sustain playback when the source consistently delivers less than the video needs.

When less than 2 seconds of video remain buffered, the relay can probe the next 512 KiB of a stalled HTTP 206 transfer. It normally waits for 2 seconds without incoming data. During playback the wait falls to 1.25 seconds with less than a second buffered, or 0.75 seconds if a replacement connection worked in the last 20 seconds. It keeps the original transfer open while checking the replacement range. Pauses caused by the player refusing more data do not count toward the timeout. A server-wide outage can still interrupt playback.

On some 4K TVs, Android gives apps a 1080p UI. With hardware decoding and direct MediaCodec enabled, Jellume can send the original video to a separate SurfaceView at its source resolution. This applies to non-rotated HEVC, H.264, VP9 and AV1 files with known dimensions larger than the UI, up to 4096×2160. The TV must support the stream. Controls and subtitles stay at UI resolution.

Text subtitles and common Blu-ray PGS subtitles can overlay the video without reducing its resolution. The PGS overlay reads embedded MKV tracks and external SUP files up to 16 MiB. A TV needs a system file picker for local imports. Server-hosted SUP files require an accessible download URL. Complex PGS compositions, other bitmap formats and failed direct output can switch playback to the texture renderer for the rest of the session. The switch may briefly interrupt playback. This renderer also handles live streams and transcoded video. It fits the picture to the UI, up to 1080p on the test TV.

Starting with Direct 1.34.0, Android TV can use the same dedicated Dolby Vision decoder path as the mobile player. Jellume tries the original stream first and checks the decoder’s advertised profile and level. If the TV cannot open Profile 7, Jellume can retry a verified compatible MKV once as Profile 8.1 in the same session. If dedicated decoding is unavailable, playback can return to mpv, which can also retry in HDR10 after a video failure. To switch manually, open **Playback settings → Try Dolby Vision 8.1 compatibility mode**. Choose **Restore the original Dolby Vision 7 stream** to switch back. Each switch briefly interrupts playback and applies only to the current source.

Profile 7 conversion requires a directly playable MKV with one unencrypted HEVC video track carrying both layers and Profile 7 metadata with HDR10 compatibility ID 6. The TV removes the enhancement layer and uses [libdovi 3.4.0](https://crates.io/crates/dolby_vision/3.4.0) through Dart FFI to convert the dynamic metadata (RPU) for 8.1. It keeps the original 4K base layer, audio and subtitles. HDR10 also drops the RPU. The server only supplies the original file. Neither retry requests transcoding, changes the file or reduces the network bitrate. The extra image detail of a full enhancement layer (FEL) is lost. Profile 8 files need no conversion. Live streams and fixed-bitrate playback bypass this Dolby Vision path.

On a Xiaomi MiTV-MFZP0 running Android 9, Direct 1.30.2 played `03-DV81-Step4s.mkv` as HDR10. Direct 1.34.0 (167) played it in Dolby Vision. Android reported no matching Profile 7 decoder, so `04-DV7-MEL-Step4s.mkv` used 8.1 compatibility mode. Both samples triggered the TV’s Dolby Vision notification and the gray chart changed brightness every four seconds. Jellume detected the RPU header and used `OMX.dolby.vision.dvhe.st.decoder` with a 3840×2160 BT.2020 PQ video layer. The same TV also played a multi-track Profile 7 file in 8.1 mode with FFmpeg decoding TrueHD. Picture and sound were confirmed.

During the first attempt to open `04`, a cancelled read interrupted the next MKV index request before decoding started. Direct 1.34.1 isolates late connection errors from the cancelled request. Actual transfer and authorization failures still surface as errors. After the update, the same TV played the TrueHD title and `04` in Dolby Vision on the first attempt. The sample reached its first frame in 1.35 seconds. A separate loopback test completed 120 transitions from the initial read to the index using the same sample.

In earlier mpv tests, an isolated ARMv7 release build played synthetic clips from a local server on a Xiaomi MiTV-MFZP0. SurfaceFlinger reported a 3840×2160 video layer alongside the 1920×1080 UI. The following figures include startup and use mpv’s video output drop counter.

| Video | Video bitrate | Frame rate | Subtitles | Duration | Dropped / total frames |
| --- | ---: | ---: | --- | ---: | ---: |
| Dolby Vision 7.6 MEL | 60.0 Mbps | 23.976 fps | PGS | 24 s | 0 / 576 |
| Dolby Vision 7.6 MEL | 94.3 Mbps | 23.976 fps | PGS | 24 s | 1 / 576 |
| HEVC Main 10 | 60.1 Mbps | 23.976 fps | PGS | 288 s | 1 / 6,912 |
| HEVC Main 10 | 60.1 Mbps | 23.976 fps | PGS | 96 s | 1 / 2,304 |
| HEVC Main 10 | 60.1 Mbps | 23.976 fps | SRT | 96 s | 1 / 2,304 |
| HEVC Main 10 | 59.9 Mbps | 29.97 fps | PGS | 48 s | 2 / 1,440 |
| HEVC Main 10 | 60.5 Mbps | 59.94 fps | PGS | 48 s | 9 / 2,880 |
| H.264 | 59.9 Mbps | 23.976 fps | ASS | 48 s | 0 / 1,152 |
| VP9 | 63.3 Mbps | 23.976 fps | ASS | 48 s | 0 / 1,151 |
| AV1 | 67.2 Mbps | 23.976 fps | ASS | 48 s | 1 / 1,151 |

The 288 s clip dropped one frame at startup. AV1 took about 0.6 s between the first two frames. Switching repeatedly between PGS and SRT while paused preserved the playback position, though SRT sometimes appeared late.

The HEVC Main 10 clips used BT.2020/PQ and mono DTS. The dual-layer Dolby Vision clips in the table used a minimal enhancement layer (MEL) and a default mono DTS-HD MA track at 48 kHz and 24 bits.

On the same TV, libdovi converted three Profile 7.6 MKVs to 8.1 during playback. The 60.0 and 94.3 Mbps MEL clips and the 67.5 Mbps simulated FEL clip all kept 3840×2160 video and PGS. When each 24 s clip was replayed from the beginning after switching, mpv reported zero decoder and output drops. A separate check with the remote confirmed that switching between the original and 8.1 while paused preserved the position and the current PGS cue.

We also simulated a Profile 7 decoder failure at startup. Automatic 8.1 recovery kept 4K and PGS with zero decoder drops. The 60.0 Mbps clip dropped 1 of 6,912 output frames over 288 s and 2 of 576 in a separate 24 s run. The 94.3 Mbps clip dropped none of 576 frames. Two runs of the simulated FEL clip dropped 8 and 0 of 576 frames. All output drops occurred in the first second. After that, SurfaceFlinger measured a maximum frame interval of 71.0 ms on the long clip.

Forcing two decoder initialization failures triggered both local retries in order. The server received one playback negotiation and only static video requests for that session. The app used `OMX.MTK.VIDEO.DECODER.HEVC` for both the original and converted streams.

In an earlier standalone MediaCodec test, Android reported no matching Dolby Vision Profile 7 decoder. The TV’s `OMX.dolby.vision.dvhe.st.decoder` decoded all 36 frames of a 4K sample converted to 8.1 by the TV client. The HEVC decoder also decoded both versions. That decoder test alone did not check the panel’s display mode. Native Profile 7, commercial FEL reconstruction, lossless audio passthrough and other TV models remain unverified on this path.

### Apple TV

AVPlayer handles compatible MP4, M4V and MOV files. Jellume uses [MPVKit 1.0.0](https://github.com/mpvkit/MPVKit/tree/1.0.0) for ordinary MKV files and as a fallback for incompatible media. It restores the selected version, position, audio and loaded text subtitles. AVPlayer manages its own playback buffer.

#### Dolby Vision and TrueHD on Apple TV

With Jellume 1.35.7, enable **Prefer hardware decoding** and select original quality. For automatic HDMI switching, turn on **Settings → Video and Audio → Match Content → Match Dynamic Range** on Apple TV. To test the switch, start with a 4K SDR menu and check the TV’s own picture mode during playback. A fixed Dolby Vision output can keep the same mode throughout the interface. See [Apple’s Match Content instructions](https://support.apple.com/en-us/102277).

On tvOS 17 or later, Jellume can play a server-identified, indexed Dolby Vision MKV through AVPlayer when hardware HEVC decoding and Dolby Vision are available. It checks the single HEVC track and its RPU data, then repackages the original video on demand as local fragmented MP4 segments. The [HLS playlist](https://developer.apple.com/streaming/hls-authoring-specification-for-apple-devices.html) signals the HDR10 base and Dolby Vision 8.1 together. After confirming the RPU in the first segment, Jellume asks tvOS to [match the display](https://developer.apple.com/documentation/avfoundation/avdisplaycriteria) before AVPlayer opens the playlist. This avoids error `-11868` when the menu is in SDR. The screen may go dark briefly during the HDMI switch. Profile 8.1 retains its RPU. For compatible Profile 7 streams, libdovi converts the RPU to 8.1 and the player removes the enhancement layer. The extra picture information in a full enhancement layer (FEL) is lost. Video is never re-encoded, and the server only serves the original file.

Choose the TrueHD track as usual. Jellume decodes it locally and sends AVPlayer lossless FLAC, preserving the sample rate and channel layout for supported tracks with up to eight channels. If conversion fails or AVPlayer rejects the lossless audio, Jellume can retry once with AAC at up to 5.1 channels. This also covers an explicit rejection of every audio option after video starts. Compatible AAC-LC is copied. TrueHD bitstream passthrough and Atmos object rendering are unavailable on this path. Switching audio can briefly interrupt playback. On this MKV path Jellume reads PGS, SRT, WebVTT, ASS and SSA subtitles directly from the original stream. The subtitle menu keeps their track order without requiring a download URL. PGS displays as graphics. ASS and SSA use the dialogue text and timing. Full ASS styling requires mpv.

**Playback settings → Video decoding** shows the detected RPU and audio path, such as `TrueHD → FLAC`. These describe what Jellume delivers to AVPlayer. Confirm the panel’s response with the TV’s Dolby Vision indicator and the four-second changes in `03-DV81-Step4s.mkv` and `04-DV7-MEL-Step4s.mkv`. The same test can use `05-DV81-L2-Step4s.mkv` and `06-DV7-MEL-L2-Step4s.mkv` to check Level 2 trims. With unsuitable indexes, unsupported streams or playback failures, Jellume can fall back to mpv. Server authorization and connectivity failures remain errors.

On Apple TV, the top-right speed indicator and the loading indicator show the same network rate. Jellume samples incoming media bytes every half second and averages them over about three seconds. Local HLS transfers and disk cache hits do not count. A full buffer can keep playback going while the display reads `0 KB/s`.

In host tests, both 4K clips preserved all 576 base pictures and produced identical 8.1 RPU data. For synthetic 24-second TrueHD 5.1 tracks at 48 and 96 kHz, the FLAC renditions decoded to exactly the same PCM samples as the originals. On both a third-generation Apple TV 4K and the simulator, AVAssetReader returned zero PCM samples for TrueHD in fragmented MP4. It decoded all 1,152,000 samples per channel from the 48 kHz FLAC track and also decoded six-channel AAC. A separate two-hour Profile 7 MKV exposed a timing error at edits. Jellume now uses the original picture timestamps and preserves short gaps in the decoded audio. The host muxer processed all 3,600 segments with continuous audio timestamps for both FLAC and AAC. Separate seek tests covered file offsets beyond 2 GiB. A separate Profile 7 stress test exposed a queue accounting error. Discarded enhancement data continued to count toward the 96 MiB limit. Jellume 1.35.6 counts only retained packets. All segments and seeks then completed with the same base video and decoded audio as the control.

On a third-generation Apple TV 4K running tvOS 27.4, the receiver switched from 4K SDR to Dolby Vision even when the gray levels remained steady. Playing the same HLS stream in a native AVPlayerLayer restored the four-second changes. Starting with 1.35.4, Jellume keeps the platform view at the viewport size in fit mode and prevents the video plugin from attaching an unused 8-bit BGRA output to the layer’s player. The tvOS Podfile makes this change in the local build and leaves the shared plugin cache and texture playback untouched.

With Match Dynamic Range enabled, the receiving TV entered Dolby Vision on HDMI 1 for each of the 03, 04 and 06 runs and returned to SDR after each one. The viewer confirmed visible changes every four seconds in all three clips. The 06 run used a synthetic TrueHD 5.1 track converted to FLAC. These tests were muted.

A separate test with a 4K Profile 7 library MKV and AC-3 5.1 on 1.35.6 found 33 embedded subtitle tracks, including seven PGS tracks. Playback advanced 92 seconds during a three-minute check that included pauses. The receiver stayed in Dolby Vision, AVPlayer reported no stalls or dropped frames, and the viewer confirmed playback and subtitles worked. On 1.35.7, the same subtitle selection was restored and the viewer confirmed the speed indicator updated during downloads. These checks did not cover the entire title or verify TrueHD audio sync by ear.

Place Jellume in the top row of the tvOS Home Screen to see up to eight featured covers in Top Shelf after first loading Home. Switching servers or disabling previews clears previous covers.

### Current limitations

Local file playback, arbitrary network URLs, IPTV, iOS picture-in-picture and alternate server route sync are unavailable. Desktop feature parity is still in progress. Real-device decoding, HDR output, sustained performance, server compatibility, cross-device cloud restores, native WebDAV flows and web playback need further verification. See the Chinese notes for detailed [Android TV](README.zh-CN.md#android-tv-预览) and [Apple TV](README.zh-CN.md#apple-tv-预览) test results.

## Development and builds

Use Flutter 3.50.1 and Dart 3.14.0. iOS requires macOS, Xcode and CocoaPods and targets iOS 15 or later. Android uses SDK 36, JDK 21 and the checked-in Gradle Wrapper.

Android builds and `flutter test` use [rustup](https://rustup.rs/) with stable Rust 1.88 or later. The Flutter build hook compiles libdovi from the versions in `native/dovi/Cargo.lock`. The first build needs access to crates.io. iOS and tvOS skip the Rust build hook. The tvOS target links the existing FFmpeg and Libdovi frameworks supplied by MPVKit.

```sh
rustup toolchain install stable --profile minimal
# For Android builds
rustup target add --toolchain stable armv7-linux-androideabi aarch64-linux-android x86_64-linux-android
```

Clone with `--recurse-submodules` or initialize `packages/liquid_glass_widgets` from the repository root before installing dependencies.

```sh
git submodule update --init --recursive
flutter pub get
flutter devices
```

| Task | Command |
| --- | --- |
| Run on iOS | `flutter run -d IOS_DEVICE_ID` |
| Run on Android | `flutter run --flavor direct -d ANDROID_DEVICE_ID` |
| Analyze and test | `flutter analyze` and `flutter test` |
| Build for the iOS simulator | `flutter build ios --simulator --debug` |

### Sentry configuration

Set the public project DSN in a local, ignored `.env.sentry.json` file as `{"SENTRY_DSN":"<public HTTPS DSN>"}`. Add `--dart-define-from-file=.env.sentry.json` to the run or build command, including `flutter-tvos`. For example, use `flutter run --flavor direct --dart-define-from-file=.env.sentry.json`. Without a valid DSN, recording and prompts stay off. The Direct, Play and unsigned iOS release workflows read the GitHub Actions repository variable `SENTRY_DSN`. Keep account tokens out of the client.

The Dart Sentry SDK sends individually approved error reports and opt-in Android TV stall events. Android records JVM failures and uses Sentry Native with a file transport. iOS and tvOS use PLCrashReporter for local capture. The app records the release as `jellume@version+build` and separates `development`, `profile` and `production`. Retain matching Apple dSYMs, Android native symbols and R8 `mapping.txt` for each build. The app embeds the R8 mapping UUID. Symbol uploads are separate. Stripped third-party binaries such as the bundled Android libmpv may only show addresses. System kills, memory pressure and failures before the recorder starts may leave no stack.

Run `flutter test test/error_reports_test.dart test/report_dialog_test.dart test/tvos_playback_session_test.dart test/player_page_view_test.dart` to check consent, redaction, retries and episode changes. The native test `integration_test/error_reports_native_test.dart` uses a loopback server and a mock Sentry transport. It covers HTTP 403, HTTP 404, a refused connection and three HTTP 200 responses that prevent playback. These return invalid negotiation data, no usable version or an HTML page in place of media.

#### Diagnosing Android TV stalls

Filter by `category=stutter`, then check `symptom`, `phase`, `backend` and `stutter_window.signals`. Concurrent symptoms share an event. The same symptom has a 60-second cooldown during continuous sampling. Each TV app process attempts at most 12 automatic sends in 10 minutes, one at a time. While a send is in progress, up to 12 events can wait in memory. Before sending, the app drops events older than 15 seconds and checks that the same playback is still eligible. Disabling reporting or leaving the foreground clears the queue.

| Observation | What to check |
| --- | --- |
| `startupPending` after 5 s or `slowStart` at 3 s or more | Use `playback_timing` to compare episode lookup, resume checks, player page initialization, previous session teardown, quality selection, PlaybackInfo, cache and surface setup, media open, resume seek and track selection. First progress requires two readings showing an advancing clock. Video parameters and progress cannot establish when the screen presented a frame. |
| `rebuffer`, `slowSeek`, `noProgress`, `slowProgress` | Look for waits of at least 1.25 s, three waits of at least 300 ms within 30 s, a 2.5 s seek or frozen clock, or less than half the expected speed over 4 s. Check `expected_speed_pct` and the last six samples in `stutter_window.recent`. The `mpv_clock` and `audio_clock` fields show only the direction of change. A seek needs progress after the jump. |
| `stallResolved` | Exclude this informational event when counting stalls. During a rebuffer, slow seek, frozen clock or decoder recovery, the initial duration is a lower bound. If sampling continues until the end, compare `stutter_window.initial_ms` and `resolved_ms` for `resolved_symptom`. A concurrent event can carry these fields. Cooldowns, rate limits, cancellation and offline delivery can leave an interval without a closing sample. |
| Slow relay delivery | Compare `media_relay.last_http` with `last_relay_http`. Check connection, headers, first input and output, redirects, retries, cache use and HLS processing. For the oldest live body read, `unpaused_input_wait_ms` excludes observed pauses on the output subscription. Compare `max_input_gap_ms`, `max_unpaused_input_gap_ms` and `max_output_pause_ms`. These measure application streams. Scheduling and local processing can affect them. Connection setup can include DNS, TCP and TLS. |
| `decoderDrops`, `outputDrops`, `presentationDelay`, `videoPending`, `avDrift`, `recovery` | Compare separate [mpv counters](https://mpv.io/manual/stable/#command-interface-decoder-frame-drop-count), A/V offset, source and display rates, bit depth, HDR, decoder changes, Dolby Vision conversion, output surface and subtitle fallback. Three decoder or output drops within 10 s trigger an event. Missing counters remain unknown. Check persistent loss of video parameters or output for 5 s, recovery lasting 3 s, or two A/V offsets of at least 200 ms. |
| `uiJank` or `eventLoopLag` | Compare Flutter build and raster time, delayed polling, overlays, subtitles and danmaku with memory, app CPU load (100% per core), thermal and power state. Flutter slow frames alone cannot establish decoder drops. |

#### Diagnosing playback failures

Filter by `category=playback` or `category=recovered`. Start with `phase`, `backend`, `failure` and `error_kind`. The app saves the failure phase and available player state before teardown. Missing fields indicate unavailable or filtered data.

| Where playback stopped | Evidence to check |
| --- | --- |
| Before opening the player | `backend=preparation` separates episode lookup, resume checks and handover. A cancelled switch, login change or time spent choosing a resume point does not count as a failure. |
| Negotiation or source selection | Compare `requested_source`, `source_rejection`, `server_error` and `network_detail`. In `playback_attempt`, check the bitrate preset decision, `negotiation_step`, HTTP status, response type and the time spent waiting for headers, first data, body completion and parsing. An HTTP 200 response can still contain an HTML login page. |
| Reading media | Check `relay_detail` and `media_relay.issues` for the request method, resource type, step, status and failure sequence. A successful later request can change `last_http`. The `interruptedEnd` signal requires previous clock progress, at least 30 seconds and 10% of the item remaining, and a recent relay failure within 10 seconds. Live streams and HTTP 416 alone are excluded. |
| Decoding or output | Compare `player_detail`, `playback_errors.recent` and `playback_attempt.retries` with `media_source`, `player_state`, `mpv`, `av_player` and `tv_capabilities`. The relay and player histories each keep the first entry and up to five recent entries. Player errors use fixed categories and repeated errors share a count. A later interruption can still be reported after an audio failure. |

#### Android TV startup and download checks

The app writes a short local trace to Android logcat even when automatic reports are off. Start the capture before pressing Play and stop it after playback starts or stalls.

```sh
adb -s ANDROID_DEVICE_ID logcat -v time -s flutter:I | grep JellumeStart
```

Group lines by `attempt`. A long sample continues on `event=detail` lines with the same `elapsed_ms`. `pending` shows the current phase and available mpv state. `negotiation_ms` covers PlaybackInfo. Each `request` shows when it started and how long connection setup, response headers and the first media bytes took. `range` distinguishes the beginning, a small tail read, another offset or a bounded range. Compare `first_media_output_ms`, `first_video_params_ms`, `first_audio_params_ms` and `first_progress_ms`. Progress means the playback clock advanced. The time the TV actually displayed a frame remains unknown. A `late_video_params` line means the clock advanced before video dimensions arrived. `cache_pause`, `demux_cache_ms`, `source_mbps`, `speed_kib_s` and `unpaused_input_wait_ms` help distinguish a buffer wait from a gap in delivery. During original playback, `waiting` flags a sustained buffer wait. If the player clock stops advancing for five half-second intervals without a buffering event, `no_progress` records the same measurements. `wait_end` reports the observed duration. Each attempt records up to eight opening requests, six pending samples and four stalls. It omits titles, positions, request addresses, headers and credentials. Jellume does not upload these lines.

For reproducible tests use a dedicated Android TV emulator. Stop the Node fixture first. Run `python3 tool/tv_buffer_fixture.py` on the host with FFmpeg and libx265 installed. It generates a 24-second synthetic 4K HEVC clip at about 50 Mbps and listens on `127.0.0.1:5277`. The emulator connects via `10.0.2.2`. In a second terminal run the following tests one at a time.

```sh
python3 tool/run_android_test.py ANDROID_DEVICE_ID --target integration_test/android_tv_throughput_native_test.dart --define=DOWNLOAD_ROUNDS=6 --output .tmp/tv_buffer/download.json
python3 tool/run_android_test.py ANDROID_DEVICE_ID --target integration_test/android_tv_buffer_native_test.dart --output .tmp/tv_buffer/playback.json
python3 tool/run_android_test.py ANDROID_DEVICE_ID --target integration_test/android_tv_buffer_native_test.dart --define=BUFFER_CASES=headers,resume,negotiation,body --output .tmp/tv_buffer/startup.json
```

Add `--define=BUFFER_CASES=repeat,slow --define=BUFFER_COMPLETE=true` to the playback test to observe recurring stalls and sustained low bandwidth through 23 seconds of video. The download test bypasses mpv. It compares a direct HTTP reader with relaying on the UI isolate and on a worker. A blocked UI can interrupt delivery even when the average transfer rate looks normal. Playback tests use mpv software decoding with video and audio output disabled by default. Use `--define=BUFFER_CASES=steady --define=BUFFER_RENDER=true` for a separate GPU output check. Stop the Python fixture before restarting the Node server for other tests. Tests measure progress and cache pauses on an emulator. They cannot establish hardware decoder performance, actual first-frame time or the cause of a stall on a physical TV.

Run `flutter test test/playback_health_test.dart test/playback_diagnostic_settings_test.dart test/media_relay_serving_test.dart test/strm_relay_test.dart` for detection and relay checks. With the synthetic video, fixture server and port forwarding in place, run `python3 tool/run_android_test.py ANDROID_DEVICE_ID --mode debug --target integration_test/android_tv_diagnostics_native_test.dart`. The test delays playback negotiation for 6.5 s, interrupts a media response for 7.4 s and captures reports in memory. It also checks pausing and disabling the switch during a retry. Add `--define DIAGNOSTIC_REMOTE=true` for a system remote check. At `DIAGNOSTIC_REMOTE_READY`, press Select, Down six times, Select and Back.

For decoder tests, run `bash tool/generate_truehd_fixture.sh` and start `node tool/fixture_server.cjs`. On a dedicated Android emulator with port 5277 forwarded via `adb reverse`, use `python3 tool/run_android_test.py ANDROID_DEVICE_ID --mode debug --target integration_test/truehd_native_test.dart`. If the emulator cannot create an EGL surface, add `--define EXPECT_VIDEO_OUTPUT_FAILURE=true` to check the failure prompt path. In a separate run, use `--define HEADLESS_AUDIO_TEST=true` to test video decoder retries and audio track failures with video output disabled. These checks leave hardware decoding and display quality for physical devices.

On an Android TV API 34 emulator with a synthetic 4K HEVC file in the download test, a 900 ms UI pause caused a median gap of 913 ms in the original relay and 21 ms with the worker. Both sustained about 66 Mbps across six rate-limited transfers. In a separate GPU test with a 2.5 s response delay per request, opening from the beginning required one media request instead of four. Screen samples first showed motion at about 4.9–5.2 s, down from 12.2–12.5 s. Resuming at 8 s still required three requests, with motion at about 9.2–9.6 s, down from 11.8–12.1 s. These measurements start at `PlaybackSession.open` and cover the texture renderer. Direct MediaCodec output on a physical TV needs separate verification.

### Cloud provider setup

- Associate both Apple Runner IDs with `iCloud.app.altriayu.jellume`, refresh provisioning profiles and deploy the `ServerBackup.snapshot` Asset field to production. Release builds use the production container. See [Apple's CloudKit guidance](https://developer.apple.com/documentation/technotes/tn3164-debugging-the-synchronization-of-nspersistentcloudkitcontainer).
- Enable the Drive API and `drive.appdata` scope in one Google Cloud project. Register both Android package names with their installed signing certificate SHA-1 fingerprints. Set `JELLUME_GOOGLE_IOS_CLIENT_ID` and `JELLUME_GOOGLE_IOS_URL_SCHEME` in `ios/Flutter/GoogleDrive.xcconfig` using the iOS OAuth client ID and reversed scheme. No client secret is required.

### Network and remote configuration tests

The proxy transport tests use the `openssl` command to create temporary certificates for local TLS checks.

`flutter test` uses Node.js and loopback networking to test encryption, rejected pairing, replay protection and idle disconnects. For browser tests, install Playwright and Chrome, set `JELLUME_PLAYWRIGHT` to the absolute path of the `playwright` or `playwright-core` package and run `flutter test test/remote_browser_test.dart`. Install the matching WebKit and set `JELLUME_WEBKIT=1` to exercise WebKit.

The browser assets live in `assets/remote/`. To rebuild `cipher.mjs`, create an entry point containing `export { gcm } from "./aes.js"` in `@noble/ciphers@2.5.0`. Bundle with esbuild 0.27.3 using `--bundle --target=es2020 --format=esm --minify`, retain the original MIT license and rerun communication tests. Ordinary builds need no npm installation.

### GitHub Actions

Pull requests and pushes to `main` run Flutter analysis, unit and widget tests, the iOS simulator build and a dry run of the legal site. Native smoke tests cover iOS WebDAV restore and multilingual layouts nightly or on demand. Android WebDAV and DLNA tests run manually.

The manual Android release workflow checks Direct APKs and Play bundles without signing keys. See the [CI release guide](CI_RELEASE.md) for Play Alpha, site deployment and credentials.

Merges and pushes to `main` publish ARM64 and ARMv7 APKs, an unsigned iOS IPA and SHA-256 checksums in one [GitHub release](https://github.com/eater-altria/Jellume/releases/latest). **Sign the IPA before installation.** iCloud and DLNA discovery depend on the signing entitlements. Review [export compliance](IOS_RELEASE.md#加密出口合规) in App Store Connect for new iOS and tvOS uploads.

### Android releases

Direct and iOS use `app.altriayu.jellume`. Google Play uses `app.altriayu.jellume.play`. Android channels store data separately and require their original signatures for updates.

Create `android/key.properties` locally. Resolve `storeFile` relative to `android/`. Keep the file and keystore out of Git.

```properties
storeFile=../.signing/jellume-release.jks
storePassword=REPLACE_WITH_LOCAL_SECRET
keyAlias=REPLACE_WITH_KEY_ALIAS
keyPassword=REPLACE_WITH_LOCAL_SECRET
```

Build the Direct APK at `build/app/outputs/flutter-apk/app-direct-release.apk`. Before installing or distributing it, compare the ELF build IDs of both the Dart AOT image and the libdovi bridge with the current compilation. **Stop if verification fails.**

```sh
flutter build apk --release --flavor direct --target-platform android-arm64
python3 tool/verify_android_release.py
```

For 32-bit TVs, copy the ARM64 APK elsewhere before building ARMv7. Both builds use the same output path. Include the version and architecture in the delivery name, for example `Jellume-1.3.0-direct-armv7.apk`.

```sh
flutter build apk --release --flavor direct --target-platform android-arm
python3 tool/verify_android_release.py --abi armeabi-v7a
```

Build the Google Play bundle and verify both the Dart AOT image and the libdovi bridge for each architecture.

```sh
flutter build appbundle --release --flavor play --target-platform android-arm,android-arm64
for abi in armeabi-v7a arm64-v8a; do
  python3 tool/verify_android_release.py --flavor play --aab build/app/outputs/bundle/playRelease/app-play-release.aab --abi "$abi"
done
```

### Apple builds

See the [iOS release guide](IOS_RELEASE.md) for signing and submission. For Apple TV, install [flutter-tvos v3.50.1-tvos.1.13.0](https://github.com/fluttertv/flutter-tvos/releases/tag/v3.50.1-tvos.1.13.0), the Xcode tvOS SDK and CocoaPods. Add `flutter-tvos` to your path and run these commands from the repository root.

```sh
flutter-tvos precache
flutter-tvos build tvos --simulator --debug
python3 tool/verify_tvos_privacy.py --app build/tvos/Debug-appletvsimulator/Runner.app
```

[Pair the Apple TV](https://developer.apple.com/support/install-beta) with Xcode on the same network. Configure signing in `tvos/Runner.xcworkspace` and run `flutter-tvos run -d APPLE_TV_ID --release`. The development ID is `app.altriayu.jellume.tvos`.

For distribution alongside iOS in the same App Store Connect app, set `JELLUME_TVOS_BUNDLE_IDENTIFIER=app.altriayu.jellume`, run `flutter-tvos build tvos --release --no-codesign` and archive Runner in Release mode. Associate Runner and `app.altriayu.jellume.top-shelf` with `group.app.altriayu.jellume.tvos`. CloudKit requires the Runner `aps-environment` entitlement. Switching from development to TestFlight requires signing in again or restoring connections.

## Native integration tests

Use a dedicated simulator or test device. Tests can modify secure storage and settings. Run platform builds and native tests serially. After iOS testing, run the full Android release command above. Using `--no-pub` may retain test plugin registrations.

Install Node.js, Python 3, Pillow and FFmpeg with libx264. Some unit tests also require Node.js. Generate synthetic media and start the fixture server from the repository root.

```sh
python3 -m venv .tmp/venv
.tmp/venv/bin/python -m pip install Pillow
.tmp/venv/bin/python tool/generate_fixture.py
node tool/fixture_server.cjs
```

The server listens only on `127.0.0.1:5277` on the development machine. In another terminal on the same Mac, replace `IOS_SIMULATOR_UDID` with the simulator ID. The DLNA test simulates discovery, rescanning, playback rejection, range requests and ending a cast.

```sh
flutter drive --driver=test_driver/integration_test.dart \
  --target=integration_test/dlna_native_test.dart -d IOS_SIMULATOR_UDID
```

For the mobile HLS relay, use `integration_test/default_bitrate_native_test.dart` as the target with the same fixtures. It checks the local URL, video width and progress across segments. See [integration_test/](integration_test/) for more tests.

Use `integration_test/strm_playback_native_test.dart` with the same sample video to check Emby STRM redirects, fallback after HTTP 403, both manual modes, seeking and progress reports for the selected version. The test uses a local proxy to simulate Emby and the source. On Android, forward port 5277 as described below. On the Android TV API 34 emulator, starting the emulator with `-gpu swiftshader -feature GuestAngle` resolved `EGL_BAD_ATTRIBUTE` and enabled video output for this test.

Use `integration_test/network_proxy_native_test.dart` to check that phones and tablets ignore a saved proxy and that TVs use it for playback negotiation, HLS, original quality and progress reports. On an Android TV emulator, run `adb -s DEVICE_ID reverse tcp:5277 tcp:5277` first. If the emulator lacks working video output, add `--dart-define=HEADLESS_VIDEO_TEST=true` to check decoding and progress without testing the picture. For Apple TV, also run `python3 tool/generate_tvos_fixture.py` and use `flutter-tvos drive` with the same target. The default fixture port is `5277`. To change it, pass the same `JELLUME_FIXTURE_PORT` to the server and to the app with `--dart-define`.

Remote-control checks on the Android TV API 34 and tvOS 27.2 simulators covered proxy selection, keyboard dismissal, switching the proxy on and off, and focus restoration. Both simulators sent HLS, original media and progress reports through a local test proxy. The Android TV emulator reported `EGL_BAD_ATTRIBUTE` with the proxy both on and off, so its playback checks used headless mode. Video output on physical TVs remains unverified.

### tvOS playback tests

Run `flutter test test/tvos_playback_test.dart test/tvos_playback_session_test.dart test/tvos_dolby_hls_test.dart` for quality negotiation, track selection, subtitle restoration, cleanup and cancellation. With FFmpeg and ffprobe installed, start a separate fixture server.

```sh
python3 tool/generate_tvos_fixture.py
bash tool/generate_truehd_fixture.sh
JELLUME_FIXTURE_PORT=5279 node tool/fixture_server.cjs
```

In another terminal, run `flutter-tvos drive --driver=test_driver/integration_test.dart --target=integration_test/tvos_avplayer_native_test.dart -d SIMULATOR_ID`. The test checks native error propagation with an intentional 404, then verifies fMP4 HLS dimensions and resume progress. Pass `--uhd` to the tvOS fixture generator for an additional HDR10 sample.

Run the same drive command with `--target=integration_test/tvos_dolby_native_test.dart` to check the actual HEVC and Dolby configuration records, RPU payload, six-channel FLAC and AAC, and fragment requests through the original relay. Regenerate the fixtures to include `dolby-edit.mkv`. The test checks video and audio timestamps across a 35 ms edit and after seeking, reads SubRip and ASS cues and decodes an embedded PGS image. An SDR simulator can verify the generated segments. Use a physical device and a compatible TV to test display matching.

On macOS with the FFmpeg 8 development libraries and `pkg-config`, run `bash tool/test_tvos_dolby_queue.sh` after Xcode resolves MPVKit. Set `LIBDOVI_FRAMEWORK_DIR` if the folder containing the macOS `Libdovi.framework` is outside the default DerivedData location. The test discards 144 MiB of synthetic enhancement data across 576 packets and checks that the 96 MiB limit still applies to queued packets.

### Android device performance

Replace `ANDROID_DEVICE_ID` with your device ID. Use the dedicated runner to verify and install the separate test package. Running ordinary `flutter drive` on a personal phone may uninstall the release app and delete its data.

```sh
adb -s ANDROID_DEVICE_ID reverse tcp:5277 tcp:5277
python3 tool/run_android_test.py ANDROID_DEVICE_ID --output .tmp/performance/run.json
python3 tool/performance_report.py .tmp/performance/run.json
adb -s ANDROID_DEVICE_ID reverse --remove tcp:5277
```

To test Android casting, keep the port mapping active and use `--mode debug --target integration_test/dlna_native_test.dart` with the runner. Measure simulator and hardware performance separately. See [performance notes](PERFORMANCE.md) for methodology and data.

## Project guide

[API and state](lib/core/) · [UI and glass components](lib/ui/) · [Player and casting](lib/player/) · [Encrypted sync](lib/sync/) · [Localization](lib/l10n/) · [Maintenance](AGENTS.md) · [Legal site](legal-site/README.md)

## License

Jellume is available under the [MIT license](LICENSE). Third-party dependencies and Git submodules retain their own licenses.
