part of 'media_relay.dart';

enum TvRelayDemand { normal, lowBuffer, critical }

// Don't send MediaApi, application callbacks or the full media item to an
// isolate. The player only needs this session's local URL and aggregate stats.
typedef _TvRelayConfig = ({
  SendPort events,
  Server server,
  Map<String, String> identity,
  NetworkProxy proxy,
  Uri source,
  String container,
  StrmPlayback? strm,
  bool pgs,
  bool dolby,
  Duration idleTimeout,
  int startMs,
  Stopwatch elapsed,
});

final class _RelaySample implements RelayStats {
  _RelaySample(RelayMetrics source)
    : bytes = source.bytes,
      sampledAtMs = source.sampledAtMs,
      _activity = source.activity(),
      _snapshot = source.snapshot();

  @override
  final ({int input, int output}) bytes;
  @override
  final int sampledAtMs;
  final Map<String, Object> _activity, _snapshot;
  @override
  Map<String, Object> activity() => _activity;
  @override
  Map<String, Object> snapshot() => _snapshot;
}

typedef _TvStatus = ({
  _RelaySample stats,
  int gets,
  int heads,
  int denied,
  int? http,
  String? transport,
  StrmRoute? route,
  StrmFailure? failure,
  int? directStatus,
  bool started,
});

final class _TvRelayWorker {
  _TvRelayWorker(this.owner, this.captions);

  final MediaRelay owner;
  final MatroskaPgs? captions;
  final _ready = Completer<Uri>();
  final _events = ReceivePort();
  SendPort? _commands;
  Isolate? _isolate;
  _RelaySample? sample;
  Completer<void>? _change;
  TvRelayDemand _demand = TvRelayDemand.normal;
  bool _closed = false;

  Future<Uri> open() {
    final identity = owner.api.identity;
    final config = (
      events: _events.sendPort,
      server: owner.api.server,
      identity: {
        customUserAgentSetting: identity.userAgent,
        customClientSetting: identity.client,
        customDeviceSetting: identity.device,
        customVersionSetting: identity.version,
      },
      proxy: AppNetwork.registerMediaWorker(owner.close),
      source: owner.source,
      container: owner.extension,
      strm: owner._strm?.plan,
      pgs: captions != null,
      dolby: owner._dolby != null,
      idleTimeout: owner._rangeIdleTimeout,
      startMs: owner._metrics?.now() ?? 0,
      elapsed: Stopwatch()..start(),
    );
    _events.listen(_receive);
    unawaited(_spawn(config));
    return _ready.future;
  }

  Future<void> _spawn(_TvRelayConfig config) async {
    try {
      final isolate = await Isolate.spawn(
        _runTvRelay,
        config,
        debugName: 'Jellume TV media',
        onExit: config.events,
        onError: config.events,
      );
      if (_closed) {
        isolate.kill(priority: Isolate.immediate);
      } else {
        _isolate = isolate;
      }
    } catch (_) {
      _failed();
    }
  }

  void setDemand(TvRelayDemand value) {
    if (value == _demand) return;
    _demand = value;
    _commands?.send(value);
  }

  Future<void> syncDolbyVision() async {
    final stream = owner._dolby;
    if (stream == null) return;
    if (_closed || _commands == null) throw const Cancelled();
    final change = _change = Completer<void>();
    _commands!.send(stream.mode);
    await change.future.timeout(const Duration(seconds: 2));
  }

  void _receive(Object? event) {
    if (_closed) return;
    switch (event) {
      case (final Uri url, final SendPort commands):
        _commands = commands;
        if (_demand != TvRelayDemand.normal) commands.send(_demand);
        _ready.complete(url);
      case final RelayOpening opening:
        owner._metrics?.onOpening?.call(opening);
      case final _TvStatus state:
        sample = state.stats;
        owner._gets = state.gets;
        owner._heads = state.heads;
        owner._denied = state.denied;
        owner._httpStatus = state.http;
        owner._transportError = state.transport;
        if (state.route case final route?) {
          owner._strm!
            ..route = route
            ..failure = state.failure
            ..directStatus = state.directStatus;
        }
        if (state.started && !owner.firstRead.isCompleted) {
          owner.firstRead.complete();
        }
      case (pgsOverflow: true):
        captions!.fail();
      case final PgsUpdate update:
        update.apply(captions!);
        _commands!.send((received: update.bytes));
      case final DolbyVisionTrack track:
        owner._dolby!.found(track);
      case (invalid: final int revision):
        owner._dolby!.invalid(revision);
      case (selected: final int revision):
        if (owner._dolby?.revision == revision) {
          _change?.complete();
          _change = null;
        }
      default:
        // Never forward an isolate exception, stack or URL to diagnostics.
        _failed();
    }
  }

  void _failed() {
    if (_closed) return;
    owner._transportError = 'socket';
    if (!_ready.isCompleted) {
      _ready.completeError(const SocketException('media'));
    }
    owner.close();
  }

  void close() {
    if (_closed) return;
    _closed = true;
    AppNetwork.unregisterMediaWorker(owner.close);
    if (!_ready.isCompleted) _ready.completeError(const Cancelled());
    _change?.completeError(const Cancelled());
    _events.close();
    if (_commands == null) {
      _isolate?.kill(priority: Isolate.immediate);
    } else {
      _commands!.send(null);
    }
  }
}

Future<void> _runTvRelay(_TvRelayConfig config) async {
  AppNetwork.configure(config.proxy);
  final api = MediaApi(
    config.server,
    identity: ClientIdentity((key) => config.identity[key]),
  );
  final events = config.events;
  final commands = ReceivePort();
  final stats = RelayMetrics(
    () => config.startMs + config.elapsed.elapsedMilliseconds,
    onOpening: events.send,
  );
  final captions = config.pgs ? MatroskaPgs() : null;
  final dolby = config.dolby ? MatroskaDolbyVision() : null;
  final relay = MediaRelay.local(
    api,
    config.source,
    {'Container': config.container},
    strm: config.strm,
    metrics: stats,
    rangeIdleTimeout: config.idleTimeout,
    inspectRange: captions?.range,
    dolbyVision: dolby,
  );
  void publish() {
    if (relay._closed) return;
    events.send((
      stats: _RelaySample(stats),
      gets: relay._gets,
      heads: relay._heads,
      denied: relay._denied,
      http: relay._httpStatus,
      transport: relay._transportError,
      route: relay.strmRoute,
      failure: relay.strmFailure,
      directStatus: relay.strmHttpStatus,
      started: relay.firstRead.isCompleted,
    ));
  }

  // Bound unacknowledged subtitle data even if Flutter is busy. On overflow
  // use the existing bitmap fallback instead of retaining an unbounded queue.
  var pendingBytes = 0, pendingUpdates = 0;
  captions?.forward = (update) {
    pendingBytes += update.bytes;
    if (++pendingUpdates > 2048 || pendingBytes > 8 * 1024 * 1024) {
      captions.dispose();
      events.send((pgsOverflow: true));
      return;
    }
    events.send(update);
  };
  dolby?.onTrack = events.send;
  dolby?.onInvalid = (_) => events.send((invalid: dolby.revision));
  relay._publish = publish;
  stats.onOutputResumed = publish;
  final url = await relay.open();
  events.send((url, commands.sendPort));
  final timer = Timer.periodic(const Duration(milliseconds: 250), (_) {
    if (relay._clients.isNotEmpty) publish();
  });
  await for (final command in commands) {
    switch (command) {
      case null:
        timer.cancel();
        relay.close();
        api.close();
        commands.close();
        return;
      case final TvRelayDemand demand:
        relay._demand = demand;
      case final DolbyVisionMode mode:
        dolby!.select(mode);
        events.send((selected: dolby.revision));
      case (received: final int bytes):
        pendingUpdates--;
        pendingBytes -= bytes;
    }
  }
}
