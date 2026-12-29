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

class _View {
  const _View(this.status, [this.help, this.restart]);
  final AppMessage status;
  final String? help, restart;

  static const starting = _View(AppMessage('正在启动…'));
  static const ended = _View(
    AppMessage('远程配置已结束'),
    '需要继续配置时，请重新生成二维码。',
    '重新连接',
  );
  static const unavailable = _View(
    AppMessage('无法连接局域网'),
    '请检查电视的 Wi-Fi 或网线连接，然后重试。',
    '重新连接',
  );
  static const connected = _View(
    AppMessage('手机已连接'),
    '在手机上保存后，设置会应用到这台电视。退出此页或闲置 10 分钟后将断开。',
  );
}

class _Pairing extends _View {
  _Pairing(this.host)
    : super(const AppMessage('用手机扫码配置'), '请在可信的同一局域网内扫码。二维码 3 分钟内有效。', '刷新二维码');
  final RemoteHost host;
}

class _Prompt extends _View {
  _Prompt(AppMessage question, this.code)
    : super(question, code == null ? '此操作由已配对的手机发起。' : '配对码一致时才允许连接。');
  final String? code;
  final reply = Completer<bool>();
}

typedef _BindHost = Future<RemoteHost> Function(
  InternetAddress, {
  required RemoteHandler handle,
  required Future<bool> Function(String) approve,
  required VoidCallback onConnected,
  required VoidCallback onClosed,
});

class RemoteConfigurationPage extends StatefulWidget {
  const RemoteConfigurationPage({
    super.key,
    this.addresses = RemoteHost.addresses,
  }) : _bind = RemoteHost.bind;

  @visibleForTesting
  const RemoteConfigurationPage.withHost(
    this._bind, {
    super.key,
    required this.addresses,
  });
  final Future<List<InternetAddress>> Function() addresses;
  final _BindHost _bind;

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
  final _nodes = <String, FocusNode>{};
  FocusNode? _primary;
  int _generation = 0;
  _View _idle = _View.starting;
  List<InternetAddress> _addresses = [];
  int _index = 0;
  RemoteHost? _host;
  RemoteConfiguration? _configuration;
  _Prompt? _pending;

  _View get _view =>
      _pending ??
      switch (_host) {
        RemoteHost(connected: true) => _View.connected,
        final host? => _Pairing(host),
        null => _idle,
      };

  @override
  void visibilityChanged(bool active) {
    if (!active) return _stop();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !isPageActive) return;
      if (_generation == 0) {
        _start();
      } else {
        _refresh();
      }
    });
  }

  void _refresh() {
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final node = _primary;
      if (mounted && isPageActive && node != null && node.context != null) {
        tvRequestFocus(node);
      }
    });
  }

  void _stop() {
    _generation++;
    _pending?.reply.complete(false);
    _pending = null;
    _host?.close();
    _host = null;
    _configuration?.close();
    _configuration = null;
    _idle = _View.ended;
  }

  @override
  void dispose() {
    _stop();
    for (final node in _nodes.values) {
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

  void _answer(_Prompt prompt, bool allowed) {
    if (prompt != _pending) return;
    _pending = null;
    prompt.reply.complete(allowed);
    _refresh();
  }

  Future<void> _start({bool next = false}) async {
    if (!TvMode.isTelevision(context) || !isPageActive) return;
    _stop();
    final generation = _generation;
    final app = AppScope.read(context);
    final apple = TvMode.isAppleTv(context);
    setState(() => _idle = _View.starting);
    bool valid() => mounted && isPageActive && generation == _generation;
    Future<bool> ask(AppMessage question, {String? code}) {
      if (!valid() || _pending != null) return Future.value(false);
      final prompt = _pending = _Prompt(question, code);
      _refresh();
      return prompt.reply.future;
    }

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
        confirm: (message, arguments) => ask(AppMessage(message, arguments)),
      );
      final host = await widget._bind(
        addresses[_index],
        handle: configuration.handle,
        approve: (code) => ask(const AppMessage('核对手机上的配对码'), code: code),
        onConnected: () {
          if (valid()) _refresh();
        },
        onClosed: () {
          if (!valid()) return;
          _stop();
          _refresh();
        },
      );
      if (!valid()) {
        host.close();
        return;
      }
      _host = host;
    } catch (_) {
      if (!valid()) return;
      _stop();
      _idle = _View.unavailable;
    }
    _refresh();
  }

  // tvOS lays out a full-size TV at 1920 logical pixels. Scale this route's
  // type and controls together without overriding the user's text scaling.
  double get _scale => TvMode.isAppleTv(context)
      ? (MediaQuery.sizeOf(context).width / 1152).clamp(1.0, 1.35)
      : 1.0;

  Widget _buttons(_View view) {
    final actions = <(String, VoidCallback)>[
      if (view is _Prompt) ...[
        ('拒绝', () => _answer(view, false)),
        ('允许', () => _answer(view, true)),
      ] else ...[
        if (view.restart case final restart?) ...[
          (restart, _start),
          if (_addresses.length > 1) ('切换网络地址', () => _start(next: true)),
        ],
        ('结束远程配置', () => Navigator.pop(context)),
      ],
    ];
    FocusNode node(String title) =>
        _nodes.putIfAbsent(title, () => FocusNode(debugLabel: title));
    final primary = actions.first.$1;
    _primary = node(primary);
    final scale = _scale;
    final theme = Theme.of(context);
    final style = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(const Size(132, 52) * scale),
      textStyle: scale > 1
          ? WidgetStatePropertyAll(
              theme.textTheme.labelLarge?.apply(fontSizeFactor: scale),
            )
          : null,
      padding: scale > 1
          ? WidgetStatePropertyAll(
              const EdgeInsets.symmetric(horizontal: 24, vertical: 14) * scale,
            )
          : null,
      side: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.focused)
            ? BorderSide(color: tvFocusColor(theme), width: 3 * scale)
            : null,
      ),
    );
    return Wrap(
      spacing: 14 * scale,
      runSpacing: 12 * scale,
      children: [
        for (final (title, action) in actions)
          FilledButton.tonal(
            key: ValueKey(title),
            focusNode: node(title),
            autofocus: view != _View.starting && title == primary,
            style: style,
            onPressed: action,
            child: Text(context.tr(title)),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!TvMode.isTelevision(context)) return const SizedBox.shrink();
    final view = _view;
    return PopScope<void>(
      canPop: view is! _Prompt,
      onPopInvokedWithResult: (popped, _) {
        if (popped) {
          _stop();
        } else if (view is _Prompt) {
          _answer(view, false);
        }
      },
      child: Scaffold(
        body: Ambient(
          settingsBackground: true,
          child: SafeArea(
            child: LayoutBuilder(
              builder: (context, bounds) => _content(context, bounds, view),
            ),
          ),
        ),
      ),
    );
  }

  Widget _content(BuildContext context, BoxConstraints bounds, _View view) {
    final theme = Theme.of(context);
    final scale = _scale;
    final text = theme.textTheme.apply(fontSizeFactor: scale);
    final title = context.tr('远程配置');
    final side = math
        .min(
          bounds.maxHeight * (scale > 1 ? .64 : .54),
          bounds.maxWidth * (scale > 1 ? .36 : .32),
        )
        .clamp(164.0, 456 * scale);
    Icon icon(IconData data) =>
        Icon(data, size: side * .54, color: theme.colorScheme.primary);
    final artwork = switch (view) {
      _View.starting => const CircularProgressIndicator(),
      _Pairing(:final host) => Semantics(
        label: title,
        image: true,
        child: CustomPaint(
          size: Size.square(side),
          painter: LinkQr(host.link.toString()),
        ),
      ),
      _Prompt(code: final code?) => FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          '${code.substring(0, 3)} ${code.substring(3)}',
          style: text.displayLarge?.copyWith(
            fontWeight: FontWeight.bold,
            letterSpacing: 3 * scale,
          ),
        ),
      ),
      _Prompt() => icon(Icons.verified_user_outlined),
      _View.connected => icon(Icons.phone_android),
      _ => icon(Icons.qr_code_2),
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
              style: text.headlineLarge?.copyWith(fontWeight: FontWeight.w700),
            ),
          ),
        ),
        SizedBox(height: 16 * scale),
        Semantics(
          liveRegion: true,
          child: Text(
            view.status.resolve(context.strings),
            style: text.titleLarge,
          ),
        ),
        if (view.help case final help?) ...[
          SizedBox(height: 12 * scale),
          Text(
            context.tr(help),
            style: text.bodyLarge?.copyWith(
              color: secondaryText(context),
              height: 1.4,
            ),
          ),
        ],
        if (view is _Pairing) ...[
          SizedBox(height: 12 * scale),
          Text(view.host.address.authority, style: text.bodyLarge),
        ],
        if (narrow)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Center(child: panel),
          ),
        SizedBox(height: 22 * scale),
        _buttons(view),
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
                        child: FittedBox(fit: BoxFit.scaleDown, child: panel),
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}
