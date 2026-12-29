import '../core/http_transport.dart';
import '../core/models.dart';
import '../core/tvos_playback.dart';
import 'playback_timing.dart';

/// One PlaybackInfo request. Its callbacks always write to this instance,
/// even if a transport finishes after a retry has replaced the request.
final class PlaybackNegotiation {
  PlaybackNegotiation(this.timing);
  final PlaybackTiming timing;
  int? _headersAt, _firstByte, _bodyReady, _done;
  int? _status, _versions;
  HttpContentKind? _contentKind;
  String? _response, _serverError, _rejection;
  bool? _selected, _session, _transcode;
  String? get serverError => _serverError;
  String? get rejection => _rejection;
  bool get parsing => _bodyReady != null && _done == null;

  ResponseObserver get observer => (
    headers: headers,
    firstByte: () => _firstByte = timing.now,
    complete: () => _bodyReady = timing.now,
  );

  void headers(int status, [HttpContentKind? kind]) {
    if (status >= 100 && status <= 599) _status = status;
    _contentKind = kind;
    _headersAt = timing.now;
  }

  /// Return the matching source for immediate projection only. The original
  /// object, IDs, server messages and transcoding URLs are never retained.
  Json? response(Json result, String? selectedId, {required bool transcode}) {
    _done = timing.now;
    final raw = result['MediaSources'];
    _response = raw is List
        ? 'sources'
        : result.isEmpty
        ? 'empty'
        : 'missingSources';
    _serverError = switch (result['ErrorCode']) {
      'NotAllowed' => 'notAllowed',
      'NoCompatibleStream' => 'noCompatibleStream',
      'RateLimitExceeded' => 'rateLimitExceeded',
      null || '' => null,
      _ => 'other',
    };
    final candidates = raw is List ? raw.whereType<Json>() : const <Json>[];
    final selected = candidates
        .where((s) => selectedId == null || s['Id'] == selectedId)
        .firstOrNull;
    _versions = candidates.length;
    _selected = selected != null;
    _session = string(result['PlaySessionId']).trim().isNotEmpty;
    _transcode =
        selected?['SupportsTranscoding'] == true &&
        string(selected?['TranscodingUrl']).isNotEmpty;
    if (selected == null) {
      _rejection = _versions == 0 ? 'noSources' : 'versionMismatch';
    } else if (transcode) {
      if (_session != true) {
        _rejection = 'missingSession';
      } else if (selected['SupportsTranscoding'] != true) {
        _rejection = 'transcodeDisabled';
      } else if (_transcode != true) {
        _rejection = 'missingTranscodeUrl';
      }
    } else if (string(selected['Id']).isEmpty) {
      _rejection = 'missingVersionId';
    } else if (selected['SupportsDirectPlay'] == false) {
      _rejection = 'directDisabled';
    }
    return selected;
  }

  void transcodeRejected(TvTranscodeRejection reason) =>
      _rejection = reason.name;

  String get _step {
    if (_headersAt == null) return 'headers';
    if ((_status ?? 0) >= 300) return 'rejected';
    if (parsing) return 'parse';
    return _firstByte == null ? 'firstByte' : 'body';
  }

  Map<String, Object> snapshot({required bool started}) => {
    'negotiation_http': ?_status,
    'negotiation_type': ?_contentKind?.name,
    'negotiation_headers_at_ms': ?_headersAt,
    'negotiation_first_byte_at_ms': ?_firstByte,
    if (_bodyReady != null && _headersAt != null)
      'negotiation_body_ms': _bodyReady! - _headersAt!,
    if (_bodyReady != null && _done != null)
      'negotiation_parse_ms': _done! - _bodyReady!,
    'negotiation_done_at_ms': ?_done,
    if (started && _done == null) 'negotiation_step': _step,
    'negotiation_response': ?_response,
    'server_error': ?_serverError,
    'versions': ?_versions,
    'selected_source_found': ?_selected,
    'session_returned': ?_session,
    'transcode_offered': ?_transcode,
  };
}
