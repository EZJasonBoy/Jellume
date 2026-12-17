import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/artwork_cache.dart';
import '../core/models.dart';
import '../core/remote/configuration.dart';
import '../core/remote/host.dart';
import '../l10n/strings.dart';
import '../player/translated_subtitles.dart';
import 'components.dart';
import 'link_qr.dart';
import 'page_visibility.dart';
import 'theme.dart';
import 'tv_mode.dart';

class RemoteConfigurationPage extends StatefulWidget {
  const RemoteConfigurationPage({
    super.key,
    this.addresses = RemoteHost.addresses,
  });
  final Future<List<InternetAddress>> Function() addresses;

  static Future<void> open(BuildContext context) async {
    if (!TvMode.isTelevision(context)) return;
    final focus = FocusManager.instance.primaryFocus;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => const RemoteConfigurationPage()),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (context.mounted &&
          focus?.context != null &&
          focus!.canRequestFocus &&
          ModalRoute.isCurrentOf(context) == true) {
        tvRequestFocus(focus);
      }
    });
  }

  @override
  State<RemoteConfigurationPage> createState() =>
      _RemoteConfigurationPageState();
}

class _RemoteConfigurationPageState extends State<RemoteConfigurationPage>
    with PageVisibility<RemoteConfigurationPage> {
  static const _device = MethodChannel('app.altriayu.jellume/device');
  final _scroll = ScrollController();
  // Keep one node per button. Reusing a node while the old button is still
  // mounted can leave focus on End or lose it during the pairing prompt.
  final _actions = <String, FocusNode>{};
  FocusNode? _primary;
  int _generation = 0;
  bool _loading = true;
  String _status = '远程配置已结束';
  List<InternetAddress> _addresses = [];
  int _index = 0;
  RemoteHost? _host;
  RemoteConfiguration? _configuration;
  Completer<bool>? _pending;
  String? _code;
  String? _question;

  @override
  void visibilityChanged(bool active) {
    if (!active) {
      _stop();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !isPageActive) return;
        if (_generation == 0) {
          if (TvMode.isTelevision(context)) _start();
        } else {
          setState(() => _loading = false);
          _focus();
        }
      });
    }
  }

  void _focus() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final node = _primary;
      if (mounted && isPageActive && node != null && node.context != null) {
        tvRequestFocus(node);
      }
    });
  }

  void _stop() {
    _generation++;
    _pending?.complete(false);
    _pending = null;
    _code = _question = null;
    _host?.close();
    _host = null;
    _configuration?.close();
    _configuration = null;
    _status = '远程配置已结束';
  }

  @override
  void dispose() {
    _stop();
    for (final node in _actions.values) {
      node.dispose();
    }
    _scroll.dispose();
    super.dispose();
  }

  Future<Json> _cache(String? clear) async {
    final artwork = ArtworkCache.instance;
    if (clear == 'images') {
      await artwork.clear();
      PaintingBinding.instance.imageCache.clear();
    }
    if (clear == 'translations') await TranslationCache.size(clear: true);
    final stats = await artwork.stats();
    return {
      'images': stats.bytes,
      'count': stats.count,
      'translations': await TranslationCache.size(),
    };
  }

  Future<bool> _ask(String question, {String? code}) {
    if (!mounted || !isPageActive || _pending != null) {
      return Future.value(false);
    }
    final pending = Completer<bool>();
    setState(() {
      _code = code;
      _question = question;
      _pending = pending;
    });
    _focus();
    return pending.future;
  }

  void _answer(bool allowed) {
    final pending = _pending;
    if (pending == null) return;
    setState(() {
      _pending = null;
      _code = _question = null;
    });
    pending.complete(allowed);
    _focus();
  }

  Future<void> _start({bool next = false}) async {
    if (!TvMode.isTelevision(context) || !isPageActive) return;
    _stop();
    final generation = _generation;
    final app = AppScope.read(context);
    final apple = TvMode.isAppleTv(context);
    setState(() => _loading = true);
    bool valid() => mounted && isPageActive && generation == _generation;
    try {
      final addresses = await widget.addresses();
      if (!valid()) return;
      if (addresses.isEmpty) throw const SocketException('lan');
      _index = next ? (_index + 1) % addresses.length : 0;
      _addresses = addresses;
      Map<String, String>? info;
      try {
        info = await _device.invokeMapMethod<String, String>('appInfo');
      } on MissingPluginException {
        // Metadata is optional on older hosts.
      } on PlatformException {
        // Configuration is available even when the OS hides the device name.
      }
      if (!valid()) return;
      final configuration = _configuration = RemoteConfiguration(
        app,
        appleTv: apple,
        device: info ?? {},
        cache: _cache,
        confirm: (message, arguments) async =>
            valid() && await _ask(context.tr(message, arguments)),
      );
      final host = await RemoteHost.bind(
        addresses[_index],
        handle: configuration.handle,
        approve: (code) async =>
            valid() && await _ask(context.tr('核对手机上的配对码'), code: code),
        onConnected: () {
          if (valid()) {
            setState(() {});
            _focus();
          }
        },
        onClosed: () {
          if (!valid()) return;
          _stop();
          setState(() => _loading = false);
          _focus();
        },
      );
      if (!valid()) {
        host.close();
        return;
      }
      setState(() {
        _host = host;
        _loading = false;
      });
    } catch (_) {
      if (!valid()) return;
      _stop();
      setState(() {
        _loading = false;
        _status = '无法连接局域网';
      });
    }
    _focus();
  }

  // tvOS lays out a full-size TV at 1920 logical pixels. Scale this route's
  // type and controls together without overriding the user's text scaling.
  double get _scale => TvMode.isAppleTv(context)
      ? (MediaQuery.sizeOf(context).width / 1152).clamp(1.0, 1.35)
      : 1.0;

  Widget _button(String title, VoidCallback action, {bool primary = false}) {
    final scale = _scale;
    final node = _actions.putIfAbsent(
      title,
      () => FocusNode(debugLabel: title),
    );
    if (primary) _primary = node;
    return FilledButton.tonal(
      key: ValueKey(title),
      focusNode: node,
      autofocus: primary && !_loading,
      style: ButtonStyle(
        minimumSize: WidgetStatePropertyAll(const Size(132, 52) * scale),
        textStyle: scale > 1
            ? WidgetStatePropertyAll(
                Theme.of(context).textTheme.labelLarge
                    ?.apply(fontSizeFactor: scale),
              )
            : null,
        padding: scale > 1
            ? WidgetStatePropertyAll(
                const EdgeInsets.symmetric(horizontal: 24, vertical: 14) *
                    scale,
              )
            : null,
        side: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.focused)
              ? BorderSide(
                  color: tvFocusColor(Theme.of(context)),
                  width: 3 * scale,
                )
              : null,
        ),
      ),
      onPressed: action,
      child: Text(context.tr(title)),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!TvMode.isTelevision(context)) return const SizedBox.shrink();
    final host = _host;
    final waiting = _pending != null;
    final connected = host?.connected == true;
    final pairing = host != null && !waiting && !connected;
    final theme = Theme.of(context);
    final scale = _scale;
    final text = theme.textTheme.apply(fontSizeFactor: scale);
    final title = context.tr('远程配置');
    final status = waiting
        ? _question!
        : context.tr(
            _loading
                ? '正在启动…'
                : connected
                ? '手机已连接'
                : pairing
                ? '用手机扫码配置'
                : _status,
          );
    final help = context.tr(
      waiting
          ? (_code != null ? '配对码一致时才允许连接。' : '此操作由已配对的手机发起。')
          : connected
          ? '在手机上保存后，设置会应用到这台电视。退出此页或闲置 10 分钟后将断开。'
          : pairing
          ? '请在可信的同一局域网内扫码。二维码 3 分钟内有效。'
          : _status == '无法连接局域网'
          ? '请检查电视的 Wi-Fi 或网线连接，然后重试。'
          : '需要继续配置时，请重新生成二维码。',
    );
    return PopScope<void>(
      canPop: !waiting,
      onPopInvokedWithResult: (popped, _) {
        if (popped) {
          _stop();
        } else if (_pending != null) {
          _answer(false);
        }
      },
      child: Scaffold(
        body: Ambient(
          settingsBackground: true,
          child: SafeArea(
            child: LayoutBuilder(
              builder: (context, bounds) {
                final side = math
                    .min(
                      bounds.maxHeight * (scale > 1 ? .64 : .54),
                      bounds.maxWidth * (scale > 1 ? .36 : .32),
                    )
                    .clamp(164.0, 456 * scale);
                final artwork = switch ((_loading, pairing, _code)) {
                  (true, _, _) => const CircularProgressIndicator(),
                  (_, true, _) => Semantics(
                    label: title,
                    image: true,
                    child: CustomPaint(
                      size: Size.square(side),
                      painter: LinkQr(host!.link.toString()),
                    ),
                  ),
                  (_, _, final String code) => FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      '${code.substring(0, 3)} ${code.substring(3)}',
                      style: text.displayLarge?.copyWith(
                        fontWeight: FontWeight.bold,
                        letterSpacing: 3 * scale,
                      ),
                    ),
                  ),
                  _ => Icon(
                    waiting
                        ? Icons.verified_user_outlined
                        : connected
                        ? Icons.phone_android
                        : Icons.qr_code_2,
                    size: side * .54,
                    color: theme.colorScheme.primary,
                  ),
                };
                final panel = Glass(
                  radius: 30 * scale,
                  effect: GlassEffect.surface,
                  padding: EdgeInsets.all(22 * scale),
                  child: artwork,
                );
                final narrow = bounds.maxWidth < 650;
                final detail = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    FadingRailTitle(
                      scroll: _scroll,
                      child: Semantics(
                        header: true,
                        namesRoute: true,
                        child: Text(
                          title,
                          style: text.headlineLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                    SizedBox(height: 16 * scale),
                    Semantics(
                      liveRegion: true,
                      child: Text(status, style: text.titleLarge),
                    ),
                    if (!_loading) ...[
                      SizedBox(height: 12 * scale),
                      Text(
                        help,
                        style: text.bodyLarge?.copyWith(
                          color: secondaryText(context),
                          height: 1.4,
                        ),
                      ),
                    ],
                    if (pairing) ...[
                      SizedBox(height: 12 * scale),
                      Text(host.address.authority, style: text.bodyLarge),
                    ],
                    if (narrow)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        child: Center(child: panel),
                      ),
                    SizedBox(height: 22 * scale),
                    Wrap(
                      spacing: 14 * scale,
                      runSpacing: 12 * scale,
                      children: [
                        if (waiting) ...[
                          _button('拒绝', () => _answer(false), primary: true),
                          _button('允许', () => _answer(true)),
                        ] else ...[
                          if (!connected && !_loading)
                            _button(
                              pairing ? '刷新二维码' : '重新连接',
                              _start,
                              primary: true,
                            ),
                          if (!connected && !_loading && _addresses.length > 1)
                            _button('切换网络地址', () => _start(next: true)),
                          _button(
                            '结束远程配置',
                            () => Navigator.pop(context),
                            primary: connected || _loading,
                          ),
                        ],
                      ],
                    ),
                  ],
                );
                return Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: 1420 * scale),
                    child: SingleChildScrollView(
                      controller: _scroll,
                      padding: EdgeInsets.symmetric(
                        horizontal: bounds.maxWidth * .065,
                        vertical: 28,
                      ),
                      child: narrow
                          ? detail
                          : Row(
                              children: [
                                Expanded(flex: 6, child: detail),
                                SizedBox(width: 36 * scale),
                                Expanded(
                                  flex: 5,
                                  child: Center(
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      child: panel,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
