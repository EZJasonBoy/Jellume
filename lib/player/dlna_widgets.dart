import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:http/http.dart' as http;

import '../l10n/strings.dart';
import '../ui/components.dart';
import 'dlna.dart';
import 'dlna_relay.dart';
import 'dlna_progress.dart';
import '../core/models.dart';
import '../core/network_proxy.dart';
import 'session.dart';

class DlnaPicker extends StatefulWidget {
  final DlnaDiscovery Function() discovery;
  const DlnaPicker({super.key, required this.discovery});

  @override
  State<DlnaPicker> createState() => _DlnaPickerState();
}

class _DlnaPickerState extends State<DlnaPicker> with WidgetsBindingObserver {
  final _devices = <DlnaRenderer>[];
  DlnaDiscovery? _search;
  bool _busy = true, _failed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scan();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _search?.close();
      _search = null;
    } else if (state == AppLifecycleState.resumed && _search == null) {
      _scan();
    }
  }

  Future<void> _scan() async {
    _search?.close();
    final search = _search = widget.discovery();
    setState(() {
      _devices.clear();
      _busy = true;
      _failed = false;
    });
    try {
      await search.search((device) {
        if (mounted && _search == search) setState(() => _devices.add(device));
      });
    } catch (_) {
      if (mounted && _search == search) _failed = true;
    } finally {
      search.close();
      if (mounted && _search == search) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _search?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      SheetHeader(context.tr('DLNA 投屏')),
      Flexible(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final tv in _devices)
              ListTile(
                leading: const Icon(Icons.tv),
                title: Text(tv.name),
                subtitle: Text(tv.control.host),
                onTap: () => Navigator.pop(context, tv),
              ),
            if (_busy)
              ListTile(
                leading: const SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                title: Text(context.tr('正在搜索局域网内的电视…')),
              ),
            if (!_busy && _devices.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Text(
                  context.tr(
                    _failed
                        ? '搜索失败，请检查 Wi-Fi 和本地网络权限。'
                        : '未找到电视。请连接同一 Wi-Fi，并在电视上开启 DLNA。',
                  ),
                ),
              ),
            if (!_busy)
              TextButton(onPressed: _scan, child: Text(context.tr('重新搜索'))),
          ],
        ),
      ),
    ],
  );
}

class DlnaPlayback extends StatefulWidget {
  final PlaybackSession session;
  final DlnaRenderer renderer;
  final VoidCallback onEnd;
  const DlnaPlayback({
    super.key,
    required this.session,
    required this.renderer,
    required this.onEnd,
  });
  @override
  State<DlnaPlayback> createState() => DlnaPlaybackState();
}

class DlnaPlaybackState extends State<DlnaPlayback> {
  final _client = AppNetwork.client();
  late final _relay = DlnaRelay(
    widget.session.app.api(widget.session.server),
    widget.renderer,
    widget.session.item.id,
    widget.session.source!,
    onDiagnostic: _trace,
  );
  final _elapsed = Stopwatch()..start();
  String _stage = 'relay', _failure = '';
  void _trace(String event) =>
      debugPrint('[Jellume-DLNA] ${_elapsed.elapsedMilliseconds}ms $event');
  bool _playing = false, _failed = false, _issuedPlay = false, _ended = false;
  DlnaTimeline? _timeline;
  Timer? _poll;
  Duration? _remotePosition, _target;
  bool _closing = false;
  Future<void>? _finishJob, _stopping;
  late final _initialActive = widget.session.app.activeId;
  bool get _current =>
      mounted && !_ended && !_closing && !widget.session.closed;

  @override
  void initState() {
    super.initState();
    _checkAccount();
    widget.session.app.addListener(_checkAccount);
    if (!_ended) _start();
  }

  void _checkAccount() {
    final session = widget.session, server = session.server;
    if (_ended ||
        (session.app.activeId == _initialActive &&
            session.app.servers.any(
              (s) =>
                  s.id == server.id &&
                  s.token == server.token &&
                  s.userId == server.userId &&
                  s.address == server.address,
            ))) {
      return;
    }
    _close();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onEnd();
    });
  }

  Future<void> _start() async {
    final tv = widget.renderer, session = widget.session;
    try {
      _trace('start');
      final url = await _relay.open();
      final timeline = _timeline = DlnaTimeline(tv, url);
      if (!_current) return;
      _stage = 'SetAVTransportURI';
      _trace('send $_stage');
      await tv.action(_client, 'SetAVTransportURI', {
        'CurrentURI': url.toString(),
        'CurrentURIMetaData': dlnaMetadata(
          session.item.localizedDisplayTitle(session.strings),
          url,
          _relay.mime,
          duration: session.player.state.duration,
        ),
      });
      if (!_current) return;
      _stage = 'Play';
      _trace('send $_stage');
      _issuedPlay = true;
      await tv.action(_client, 'Play', {'Speed': '1'});
      if (!_current) return;
      _stage = 'video-read';
      _trace('wait $_stage');
      await _relay.firstRead.future.timeout(const Duration(seconds: 40));
      if (!_current) return;
      _stage = 'handoff';
      _trace('handoff ${_relay.diagnostic}');
      final position = await session.pauseForCast();
      if (!_current) return;
      Duration confirmed = Duration.zero;
      if (position.inSeconds > 0) {
        _stage = 'resume';
        setState(() => _target = position);
        final result = await timeline.resume(_client, position, () => _current);
        if (!_current) return;
        if (result == null) throw const FormatException('unconfirmed seek');
        confirmed = result;
      }
      _record(confirmed, paused: false);
      session.reportProgress();
      setState(() {
        _playing = true;
        _target = null;
      });
      _schedulePoll();
    } catch (error) {
      if (_current) {
        final reason = switch (error) {
          DlnaActionError() => error.toString(),
          TimeoutException() => 'timeout',
          SocketException() || http.ClientException() => 'connection',
          FormatException() => 'response-format',
          _ => 'unexpected-response',
        };
        _failure = '$_stage / $reason · ${_relay.diagnostic}';
        _trace('failed $_failure');
        _close();
        setState(() => _failed = true);
      }
    }
  }

  void _record(Duration position, {required bool paused}) {
    final session = widget.session;
    session.recordRemotePosition(position, paused: paused);
    _remotePosition = session.lastPosition;
  }

  void _schedulePoll() {
    if (!_current) return;
    _poll = Timer(const Duration(seconds: 3), () async {
      try {
        final reading = await _timeline!.read(_client);
        if (!_current) return;
        if (reading.otherTrack ||
            reading.state == 'STOPPED' ||
            reading.state == 'NO_MEDIA_PRESENT') {
          if (!reading.otherTrack &&
              reading.position != null &&
              reading.position! > Duration.zero) {
            _record(reading.position!, paused: true);
          }
          _issuedPlay = false;
          await finish(readFinal: false);
          return;
        }
        if (reading.position != null && reading.state != 'TRANSITIONING') {
          _record(
            reading.position!,
            paused: reading.state == 'PAUSED_PLAYBACK',
          );
          setState(() {});
        }
      } catch (_) {
        // Keep the last confirmed position through temporary network loss.
      }
      _schedulePoll();
    });
  }

  Future<void> finish({bool readFinal = true}) =>
      _finishJob ??= _finish(readFinal);

  Future<void> _finish(bool readFinal) async {
    if (!_ended && mounted) setState(() => _closing = true);
    _poll?.cancel();
    _client.close();
    if (_playing && readFinal && !_ended) {
      final client = AppNetwork.client();
      try {
        // Query before Stop: many TVs return 00:00:00 once stopped.
        final reading = await _timeline!.read(client);
        if (!mounted || _ended || widget.session.closed) return;
        if (reading.otherTrack) _issuedPlay = false;
        final position = reading.position;
        if (position != null &&
            reading.state != 'TRANSITIONING' &&
            (position > Duration.zero ||
                reading.state == 'PLAYING' ||
                reading.state == 'PAUSED_PLAYBACK')) {
          _record(position, paused: true);
        }
      } catch (_) {
        // A disconnected TV can no longer report a final timestamp.
      } finally {
        client.close();
      }
    }
    if (!mounted || widget.session.closed) return;
    _close();
    if (_playing) {
      try {
        await widget.session.returnFromCast();
      } catch (_) {
        if (mounted) toast(context, context.tr('手机播放器未能跳到电视进度'));
      }
    }
    await _stopping;
    if (mounted) widget.onEnd();
  }

  void _close() {
    if (_ended) return;
    _ended = true;
    _poll?.cancel();
    _client.close();
    _relay.close();
    if (_issuedPlay) _stopping = _timeline?.stopIfOwned();
  }

  @override
  void dispose() {
    widget.session.app.removeListener(_checkAccount);
    widget.session.releaseCastPosition();
    _close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: Colors.black87,
    child: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_playing || _failed)
                Icon(
                  _failed ? Icons.error_outline : Icons.cast_connected,
                  size: 40,
                  color: Colors.white,
                )
              else
                const CircularProgressIndicator(color: Colors.white),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  _failed
                      ? context.tr(
                          _stage == 'resume'
                              ? '电视未确认续播位置，已保留手机进度'
                              : '投屏失败，请检查电视连接及影片格式。',
                        )
                      : _closing
                      ? context.tr('正在同步电视进度…')
                      : _target != null
                      ? context.tr('正在跳到 {0}', [clockTime(_target!)])
                      : context.tr(_playing ? '正在投屏到 {0}' : '正在连接 {0}…', [
                          widget.renderer.name,
                        ]),
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white),
                ),
              ),
              if (_playing && _remotePosition != null)
                Text(
                  clockTime(_remotePosition!),
                  style: const TextStyle(color: Colors.white),
                ),
              if (_failed)
                Text(
                  _failure,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white),
                ),
              TextButton(
                onPressed: _closing ? null : () => finish(),
                style: TextButton.styleFrom(foregroundColor: Colors.white),
                child: Text(
                  context.tr(
                    _failed
                        ? '返回播放器'
                        : _playing
                        ? '结束投屏'
                        : '取消',
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
