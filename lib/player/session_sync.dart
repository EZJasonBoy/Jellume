part of 'session.dart';

class SubtitleSyncPreview {
  final _SyncTarget _target;
  final RequestScope _work;
  final SyncResult _result;
  final Uint8List? _rewritten;
  final String referenceLabel;

  SubtitleSyncPreview._(
    this._target,
    this._work,
    this._result,
    this._rewritten,
    this.referenceLabel,
  );

  int get offsetMs => _result.offsetMs;
  double get scale => _result.scale;
  int get segmentCount => _result.segmentCount;
  double get confidence => _result.confidence;
}

// mpv assigns a numeric ID after sub-add. Both it and the submitted URI
// identify the same track, and every recalibration starts from the original.
class _SyncSource {
  final SubtitleTrack original;
  final File? file;
  final int? index;
  final (SubtitleTrack, File)? correction;
  bool get adjusted => correction != null;
  File? get activeFile => correction?.$2 ?? file;
  String get originalId => file?.uri.toString() ?? original.id;
  const _SyncSource(this.original, this.file, this.index, {this.correction});

  _SyncSource corrected(SubtitleTrack track, File rewritten) =>
      _SyncSource(original, file, index, correction: (track, rewritten));
}

typedef _SyncTarget = ({
  String label,
  int slot,
  CaptionTrack? overlay,
  _SyncSource? native,
  String id,
  int? index,
  bool adjusted,
});

List<(int, int)> _intervals(List<CaptionLine> lines) => [
  for (final line in lines) (line.start, line.end),
];

List<(int, int)> _readIntervals(String text) => _intervals(parseCaptions(text));

Uint8List _rewrite((String, SyncResult) input) =>
    utf8.encode(rewriteSubtitle(input.$1, input.$2.mapMs));

extension _SubtitleSync on PlaybackSession {
  SubtitleTrack? _cachedServerSubtitle(int? index) {
    if (index == null) return null;
    // After a reload the correction can precede the original added by undo.
    // Keep both IDs associated with the server, but prefer the original.
    SubtitleTrack? correction;
    for (final track in player.state.tracks.subtitle) {
      if (serverSubtitleIndices[track.id] != index) continue;
      if (_syncSources[track.id]?.adjusted != true) return track;
      correction ??= track;
    }
    return correction;
  }

  void _rememberSyncSource(SubtitleTrack track, File file, _SyncSource source) {
    _syncSources[track.id] = _syncSources[file.uri.toString()] = source;
    if (source.index case final index?) serverSubtitleIndices[track.id] = index;
  }

  Future<bool> _reattachSubtitle(
    SubtitleTrack track,
    _SyncSource cached,
    bool Function() current,
  ) async {
    final added = await _applySubtitleTrack(track, current: current);
    if (added == null || !current()) return false;
    final file = cached.activeFile!;
    _rememberSyncSource(
      added,
      file,
      cached.adjusted
          ? cached.corrected(added, file)
          : _SyncSource(added, file, cached.index),
    );
    selectedServerSubtitle = cached.index;
    return true;
  }

  Future<void> _restoreOriginalSubtitle(
    _SyncSource native,
    bool Function() current,
  ) async {
    final original = native.original;
    final loaded = native.file == null
        ? original
        : _syncSources[native.originalId]?.original;
    if (loaded != null) {
      await _applySubtitleTrack(loaded);
      return;
    }
    // A video reload only reattached the correction. The original's old ID
    // might now select the correction itself, so load the original by URI.
    final restored = await _reattachSubtitle(
      SubtitleTrack.uri(
        native.originalId,
        title: original.title,
        language: original.language,
      ),
      _SyncSource(original, native.file, native.index),
      current,
    );
    if (!restored && current()) throw const FormatException('字幕加载失败，请重试');
  }

  RequestScope _beginSync() {
    cancelSync();
    _syncMedia = source;
    app.addListener(_checkSyncAccount);
    return _syncScope = RequestScope();
  }

  List<_SyncTarget> get _targets {
    if (!ready ||
        !_sameAccount ||
        _syncWrite != null ||
        _subtitleScope?.cancelled == false) {
      return [];
    }
    final tracks = captions?.tracks;
    if (tracks != null) {
      final result = <_SyncTarget>[];
      for (final (slot, track) in tracks.indexed) {
        if (track == null) continue;
        final choice = captionChoices[slot];
        final source = _captionSources.elementAtOrNull(choice.source);
        result.add((
          label: [
            strings.text('字幕 {0}', [slot + 1]),
            source?.title ?? '',
            track.target ?? '',
          ].where((s) => s.isNotEmpty).join(' · '),
          slot: slot,
          overlay: track,
          native: null,
          id: '',
          index: source?.index,
          adjusted: track.adjusted,
        ));
      }
      return result;
    }
    if (_diagnostic.recovering) return [];
    final current = player.state.track.subtitle;
    if (current.id == 'no' ||
        current.id == 'auto' ||
        isBitmapSubtitleCodec(current.codec)) {
      return [];
    }
    var source = _syncSources[current.id];
    if (source == null) {
      final embedded = embeddedSubtitleStream(current);
      final index = embedded?['Index'];
      if (index is! int ||
          isBitmapSubtitleCodec(string(embedded?['Codec'])) ||
          !textSources.any((s) => s.index == index)) {
        return [];
      }
      source = _SyncSource(current, null, index);
    }
    final original = source.original;
    return [
      (
        label: original.title ?? original.language ?? strings.text('字幕'),
        slot: 0,
        overlay: null,
        native: source,
        id: current.id,
        index: source.index,
        adjusted: source.adjusted,
      ),
    ];
  }

  bool _matchesTarget(_SyncTarget target) {
    if (!identical(source, _syncMedia)) return false;
    final overlay = target.overlay;
    if (overlay != null) {
      return identical(captions?.tracks.elementAtOrNull(target.slot), overlay);
    }
    final id = player.state.track.subtitle.id;
    return captions == null &&
        (id == target.id || identical(_syncSources[id], target.native));
  }

  Future<SubtitleSyncPreview?> _preview(int position, bool allowAudio) async {
    if (_syncWrite != null || !_sameAccount || position < 0) return null;
    final work = _beginSync();
    bool retained = false;
    try {
      final target = _targets.elementAtOrNull(position);
      bool valid() =>
          target != null &&
          !work.cancelled &&
          ready &&
          _sameAccount &&
          _matchesTarget(target);
      if (target == null) return null;
      String? original;
      final List<(int, int)> intervals;
      final overlay = target.overlay;
      if (overlay != null) {
        intervals = _intervals(overlay.originalLines);
      } else {
        final file = target.native!.file;
        if (file != null && await file.length() > 16 * 1024 * 1024) return null;
        if (!valid()) return null;
        original = file == null
            ? utf8.decode(
                await app
                    .api(server)
                    .subtitleBytes(
                      textSources
                          .firstWhere((s) => s.index == target.index)
                          .uri,
                      work,
                    ),
              )
            : await file.readAsString();
        if (!valid()) return null;
        intervals = await compute(_readIntervals, original);
      }
      if (!valid()) return null;
      final match = await subtitleMatcher(
        this,
        intervals,
        target.index,
        work,
        allowAudio: allowAudio,
      );
      if (match == null || !valid()) return null;
      final bytes = original == null
          ? null
          : await compute(_rewrite, (original, match.result));
      if (!valid()) return null;
      retained = true;
      return SubtitleSyncPreview._(
        target,
        work,
        match.result,
        bytes,
        match.referenceLabel,
      );
    } on Cancelled {
      return null;
    } on FormatException {
      return null;
    } catch (_) {
      if (work.cancelled) return null;
      rethrow;
    } finally {
      if (!retained && identical(_syncScope, work)) cancelSync();
    }
  }

  Future<void> _changeSync(
    _SyncTarget target,
    SubtitleSyncPreview? preview,
  ) async {
    final work = preview?._work ?? _beginSync();
    if (_syncWrite != null ||
        !identical(_syncScope, work) ||
        work.cancelled ||
        !_sameAccount ||
        !ready ||
        !_matchesTarget(target)) {
      if (_syncWrite == null && identical(_syncScope, work)) cancelSync();
      throw const Cancelled();
    }
    final overlay = target.overlay;
    if (overlay != null) {
      final tracks = captions!.tracks;
      final track = tracks.where((t) => identical(t, overlay)).length > 1
          ? CaptionTrack.separateTiming(overlay)
          : overlay;
      try {
        track.setTiming(preview?._result.mapMs);
        tracks[target.slot] = track;
      } finally {
        cancelSync();
      }
      _notifyPlaybackChanged();
      return;
    }
    final job = _writeSync(target, work, preview?._rewritten);
    _syncWrite = job.catchError((Object _) {});
    try {
      await job;
    } finally {
      _syncWrite = null;
      if (identical(_syncScope, work)) cancelSync();
      if (!closed) _notifyPlaybackChanged();
    }
  }

  Future<void> _writeSync(
    _SyncTarget target,
    RequestScope work,
    Uint8List? bytes,
  ) async {
    final generation = _generation;
    final media = source;
    final native = target.native!;
    final previous = player.state.track.subtitle;
    bool current() =>
        !work.cancelled &&
        ready &&
        _sameAccount &&
        generation == _generation &&
        identical(media, source);
    try {
      final original = native.original;
      if (bytes == null) {
        await _restoreOriginalSubtitle(native, current);
        if (!current()) throw const Cancelled();
        if (appleTvPlayer != null) _tvSubtitle = original;
      } else {
        // Identical retries and undo/reapply reuse the installed track.
        for (final candidate in _syncSources.values.toSet()) {
          final correction = candidate.correction;
          if (candidate.originalId != native.originalId || correction == null) {
            continue;
          }
          final (track, file) = correction;
          if (!player.state.tracks.subtitle.contains(track) ||
              !await file.exists() ||
              await file.length() != bytes.length ||
              !listEquals(await file.readAsBytes(), bytes)) {
            continue;
          }
          if (!current()) throw const Cancelled();
          if (!identical(_syncSources[previous.id], candidate)) {
            await _applySubtitleTrack(track);
            if (!current()) throw const Cancelled();
          }
          if (appleTvPlayer != null) _tvSubtitle = track;
          selectedServerSubtitle = native.index;
          return;
        }
        if (!current()) throw const Cancelled();
        final (added, file) = await _installSubtitle(
          bytes,
          '${target.label} ✓',
          original.language ?? '',
          current,
        );
        if (!current()) throw const Cancelled();
        _rememberSyncSource(added, file, native.corrected(added, file));
        if (appleTvPlayer != null) _tvSubtitle = added;
      }
      selectedServerSubtitle = native.index;
    } catch (_) {
      // A platform call may have selected the new track before failing.
      if (!closed &&
          ready &&
          generation == _generation &&
          player.state.track.subtitle.id != previous.id) {
        await _applySubtitleTrack(previous);
      }
      rethrow;
    }
  }
}
