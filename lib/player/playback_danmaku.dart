import 'package:flutter/foundation.dart';

import '../core/api.dart';
import '../core/models.dart';
import '../core/state.dart';
import 'danmaku.dart';

/// Owns the current video's comments and the source menu's pending request.
class PlaybackDanmaku extends ChangeNotifier {
  PlaybackDanmaku(
    this._app,
    this._server,
    this._item, {
    required this.canStart,
    required this.confirmHttp,
    required this.onTrackChanged,
    this.createService = DanmakuService.new,
  });

  final AppState _app;
  final Server _server;
  MediaItem _item;
  final bool Function() canStart;
  final Future<bool> Function(String, bool Function()) confirmHttp;
  final VoidCallback onTrackChanged;
  final DanmakuService Function() createService;
  String? _approvedAddress;
  DanmakuService? _service;
  RequestScope _scope = RequestScope();
  bool _autoLoadPending = false;
  int _settingWrites = 0;
  int _nextRequest = 0, _lastSelection = 0;

  List<DanmakuComment> comments = const [];
  List<Json> choices = const [];
  Json? selectedChoice;
  Object? error;
  bool loading = false;

  bool _current(RequestScope work) =>
      !work.cancelled && _server.sameLogin(_app.active);

  void _cancel({required bool closeService}) {
    _scope.cancel();
    _autoLoadPending = false;
    // The custom API has its own HTTP client and does not take a RequestScope.
    if (loading || closeService) {
      _service?.close();
      _service = null;
    }
    loading = false;
  }

  void stop() => _cancel(closeService: true);

  RequestScope _replaceWork({bool newItem = false}) {
    _cancel(closeService: newItem);
    error = null;
    return _scope = RequestScope();
  }

  void _setTrack(List<DanmakuComment> track, [Json? choice]) {
    comments = track;
    selectedChoice = choice;
    onTrackChanged();
  }

  // Only switch once the replacement player has taken ownership. HTTP
  // consent for the same address lasts for the lifetime of the player page.
  void select(MediaItem item) {
    _lastSelection = ++_nextRequest;
    _replaceWork(newItem: true);
    _item = item;
    choices = const [];
    _setTrack(const []);
    notifyListeners();
  }

  Future<void> setEnabled(bool enabled) =>
      _writeEnabled(enabled, loadFor: _scope);

  Future<void> _writeEnabled(bool enabled, {RequestScope? loadFor}) async {
    if (!_current(_scope)) return;
    _settingWrites++;
    try {
      await _app.setSetting('danmakuEnabled', enabled);
      if (loadFor != null && _current(loadFor)) _autoLoadPending = true;
    } finally {
      _settingWrites--;
      await resumeDeferredLoad();
    }
  }

  Future<void> loadIfEnabled() {
    _autoLoadPending = true;
    return resumeDeferredLoad();
  }

  Future<void> resumeDeferredLoad() async {
    // The next episode must see the committed value of both toggles and imports.
    if (!_autoLoadPending || _settingWrites != 0) return;
    // Starting work consumes the pending load in _replaceWork, even if the
    // request later fails or returns an empty track.
    _autoLoadPending =
        _current(_scope) &&
        _app.flag('danmakuEnabled') &&
        comments.isEmpty &&
        !loading;
    if (_autoLoadPending && canStart()) await _loadSource();
  }

  Future<void> load({Json? choice, bool search = false}) async {
    if (!_current(_scope) || !canStart()) return;
    // Manual loads supersede open pickers. Automatic loads can run alongside them.
    _lastSelection = ++_nextRequest;
    await _loadSource(choice: choice, search: search);
  }

  Future<void> _loadSource({Json? choice, bool search = false}) async {
    final work = _replaceWork();
    final source = search || choice != null ? null : _app.text('danmakuSource');
    final base = source == 'server' ? null : _app.text('danmakuApiUrl');
    bool current() =>
        _current(work) &&
        (source == null || _app.text('danmakuSource') == source) &&
        (base == null || _app.text('danmakuApiUrl') == base);
    loading = true;
    notifyListeners();
    try {
      if (base == null) {
        final xml = await _app
            .api(_server)
            .request(
              'GET',
              '/api/danmu/${Uri.encodeComponent(_item.id)}/raw',
              scope: work,
              redirects: false,
              maxBytes: 16 * 1024 * 1024,
            );
        if (!current()) return;
        final parsed = await parseBoundedDanmaku(xml);
        if (current()) _setTrack(parsed);
      } else {
        await _loadApi(base, current, choice, search);
      }
    } catch (e) {
      if (current()) error = e;
    } finally {
      if (!work.cancelled) {
        loading = false;
        notifyListeners();
      }
    }
  }

  Future<void> _loadApi(
    String base,
    bool Function() current,
    Json? choice,
    bool search,
  ) async {
    if (base.isEmpty) throw const FormatException('请先在设置 → 弹幕中填写 API 地址');
    final endpoint = normalizeAddress(base);
    if (_app.flag(networkSetting) &&
        endpoint.scheme == 'http' &&
        _approvedAddress != base) {
      final accepted = await confirmHttp(endpoint.origin, current);
      if (!current() || !accepted) throw const Cancelled();
      _approvedAddress = base;
    }
    final service = _service ??= createService();
    final selected =
        choice ?? (search ? null : await service.match(base, _item));
    if (!current()) return;
    if (selected == null) {
      final found = await service.search(
        base,
        _item.seriesName.isEmpty
            ? string(_item.data['Name'])
            : _item.seriesName,
      );
      if (current()) choices = found;
    } else {
      final parsed = await service.load(base, string(selected['id']));
      if (current()) _setTrack(parsed, selected);
    }
  }

  Future<void> importFile(
    Future<Uint8List?> Function() pick, {
    required bool Function() menuCurrent,
  }) async {
    // Opening the picker reserves an order but cancellation changes nothing.
    final request = ++_nextRequest;
    bool current() =>
        request >= _lastSelection &&
        _current(_scope) &&
        canStart() &&
        menuCurrent();
    if (!current()) return;
    try {
      final bytes = await pick();
      if (bytes == null || !current()) return;
      // Supersede older files now. Keep the network load until parsing succeeds.
      _lastSelection = request;
      final parsed = await parseDanmakuFile(bytes);
      if (!current()) return;
      _replaceWork();
      // Register the write before a track listener can switch episodes.
      final enabling = _writeEnabled(true);
      _setTrack(parsed);
      notifyListeners();
      await enabling;
    } catch (e) {
      if (!current()) return;
      error = e;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    stop();
    super.dispose();
  }
}
