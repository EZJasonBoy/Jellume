import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:sentry/sentry.dart';
import 'package:stack_trace/stack_trace.dart';

enum ReportKind { crash, unhandled, framework, playback, recovered, stutter }

/// A snapshot, never a raw exception, log or media object. The preview and
/// any later offline retry use the same event ID, release and stack.
final class DiagnosticReport {
  final ReportKind kind;
  final String _snapshot;
  final String id;

  DiagnosticReport._(this.kind, SentryEvent event)
    : _snapshot = jsonEncode(event.toJson()),
      id = event.eventId.toString();

  String get encoded => _snapshot;
  SentryEvent toEvent() => SentryEvent.fromJson(jsonDecode(_snapshot));

  factory DiagnosticReport.restore(String data) {
    final event = SentryEvent.fromJson(jsonDecode(data));
    final kind = ReportKind.values.byName(event.tags!['category']!);
    // Automatic TV samples can never be restored, prompted or retried.
    if (kind == ReportKind.stutter) throw const FormatException();
    return DiagnosticReport._(kind, event);
  }

  static final _identifier = RegExp(r'^[a-zA-Z0-9_.$<>-]{1,180}$');
  static final _name = RegExp(r'^[a-zA-Z0-9_.+-]{1,100}$');
  static final _address = RegExp(r'^0x[0-9a-fA-F]{1,16}$');
  static final _buildId = RegExp(r'^[0-9a-fA-F-]{8,80}$');
  static final _source = RegExp(r'^(package:|dart:)[a-zA-Z0-9_./-]+\.dart$');

  static String? _checked(Object? value, RegExp pattern) =>
      value is String && pattern.hasMatch(value) ? value : null;

  static String? _module(Object? value) =>
      value is String ? _checked(value.split('/').last, _name) : null;

  static int? _positive(Object? value) =>
      value is int && value > 0 && value <= 0xffffffff ? value : null;

  static List<SentryStackFrame> _dartFrames(StackTrace? stack) {
    if (stack == null) return const [];
    final frames = <SentryStackFrame>[];
    for (final frame in Trace.from(stack).frames.take(64)) {
      final file = _checked(frame.uri.toString(), _source);
      if (file == null) continue;
      frames.add(
        SentryStackFrame(
          fileName: file,
          function: _checked(frame.member, _identifier),
          lineNo: _positive(frame.line),
          colNo: _positive(frame.column),
          inApp: file.startsWith('package:jellume/'),
        ),
      );
    }
    return frames.reversed.toList();
  }

  factory DiagnosticReport.dart({
    required String device,
    required Object error,
    required StackTrace? stack,
    required bool framework,
  }) {
    // Even the message of a SocketException or FormatException can contain
    // a signed URL. Retain only the static error class and code locations.
    return DiagnosticReport._build(
      framework ? ReportKind.framework : ReportKind.unhandled,
      device: device,
      type: _checked(error.runtimeType.toString(), _identifier) ?? 'DartError',
      value: framework ? 'Flutter framework error' : 'Unhandled Dart exception',
      frames: _dartFrames(stack),
    );
  }

  factory DiagnosticReport.native(String device, String data) {
    final raw = jsonDecode(data) as Map<String, dynamic>;
    final platform = raw['platform'] as String;
    if (!const {'cocoa', 'native', 'java'}.contains(platform)) {
      throw const FormatException();
    }
    final frames = <SentryStackFrame>[];
    final addresses = <int>[];
    for (final item
        in (raw['frames'] as List? ?? const []).whereType<Map>().take(64)) {
      if (platform == 'java') {
        final method = _checked(item['function'], _identifier);
        final module = _checked(item['module'], _identifier);
        if (method == null || module == null) continue;
        frames.add(
          SentryStackFrame(
            module: module,
            function: method,
            fileName: _module(item['filename']),
            lineNo: _positive(item['lineno']),
            inApp: module.startsWith('app.altriayu.jellume.'),
          ),
        );
      } else {
        final pc = _checked(item['instruction_addr'], _address);
        if (pc == null) continue;
        addresses.add(int.parse(pc));
        frames.add(
          SentryStackFrame(
            instructionAddr: pc,
            imageAddr: _checked(item['image_addr'], _address),
            package: _module(item['package']),
          ),
        );
      }
    }

    // Retain only binary images referenced by the crashing thread.
    final images = <DebugImage>[];
    final mapping = _checked(raw['mapping_id'], _buildId);
    if (platform == 'java' && mapping != null) {
      images.add(DebugImage(type: 'proguard', uuid: mapping));
    }
    for (final image in (raw['images'] as List? ?? const []).whereType<Map>()) {
      final base = _checked(image['image_addr'], _address);
      final size = _positive(image['image_size']);
      final debugId = _checked(image['debug_id'], _buildId);
      if (base == null || size == null || debugId == null) continue;
      final start = int.parse(base);
      if (!addresses.any((pc) => pc >= start && pc - start < size)) continue;
      images.add(
        DebugImage(
          type: platform == 'cocoa' ? 'macho' : 'elf',
          codeFile: _module(image['code_file']),
          imageAddr: base,
          imageSize: size,
          imageVmAddr: _checked(image['image_vmaddr'], _address),
          debugId: debugId,
          codeId: _checked(image['code_id'], _buildId),
        ),
      );
      if (images.length >= 64) break;
    }
    final occurredAt = switch (raw['timestamp']) {
      int ms when ms > 0 && ms < 8640000000000000 =>
        DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true),
      String time => DateTime.tryParse(time)?.toUtc(),
      _ => null,
    };
    return DiagnosticReport._build(
      ReportKind.crash,
      occurredAt: occurredAt,
      device: device,
      type: _checked(raw['type'], _identifier) ?? 'NativeCrash',
      value: 'Unexpected application exit',
      platform: platform,
      version: _checked(raw['release'], RegExp(r'^\d+\.\d+\.\d+$')),
      build: _checked(raw['dist'], RegExp(r'^\d{1,12}$')),
      frames: frames,
      images: images,
    );
  }

  /// [tags] comes from PlaybackDiagnostics' fixed vocabulary only.
  factory DiagnosticReport.playback({
    required String device,
    required bool recovered,
    required Map<String, String> tags,
    Map<String, Map<String, Object>> contexts = const {},
    DateTime? occurredAt,
    StackTrace? stack,
  }) => DiagnosticReport._build(
    recovered ? ReportKind.recovered : ReportKind.playback,
    occurredAt: occurredAt,
    device: device,
    type: recovered ? 'PlaybackRecovered' : 'PlaybackFailure',
    value: tags['failure']!,
    frames: _dartFrames(stack),
    tags: tags,
    contexts: contexts,
    fingerprint: [
      'jellume-playback',
      tags['failure']!,
      tags['backend']!,
      tags['decoder']!,
      ?tags['phase'],
      if (recovered) 'recovered',
      ?tags['http'],
      ?tags['mpv'],
      ?tags['stage'],
      ?tags['server_error'],
      ?tags['source_rejection'],
      ?tags['network_detail'],
      ?tags['relay_detail'],
      if (tags['failure'] == 'playback' || tags['failure'] == 'negotiation')
        ?tags['player_detail'] ?? tags['error_kind'],
    ],
  );

  /// Produced only from the fixed playback vocabulary. No raw player data,
  /// error messages, stacks or playback/session identifiers on this path.
  factory DiagnosticReport.stutter({
    required Map<String, String> tags,
    required Map<String, Map<String, Object>> contexts,
    DateTime? occurredAt,
  }) => DiagnosticReport._build(
    ReportKind.stutter,
    occurredAt: occurredAt,
    device: 'Android TV',
    type: tags['symptom'] == 'stallResolved'
        ? 'PlaybackStallResolved'
        : 'PlaybackStutter',
    value: tags['symptom']!,
    frames: const [],
    tags: tags,
    contexts: contexts,
    fingerprint: ['jellume-stutter', tags['symptom']!, tags['backend']!],
  );

  factory DiagnosticReport._build(
    ReportKind kind, {
    required String device,
    required String type,
    required String value,
    required List<SentryStackFrame> frames,
    List<DebugImage> images = const [],
    DateTime? occurredAt,
    String platform = 'dart',
    String? version,
    String? build,
    Map<String, String> tags = const {},
    Map<String, Map<String, Object>> contexts = const {},
    List<String>? fingerprint,
  }) {
    final dist = build ?? appBuildNumber;
    final release = version ?? appBuildName ?? '0.0.0';
    return DiagnosticReport._(
      kind,
      SentryEvent(
        timestamp: occurredAt,
        platform: platform,
        release: 'jellume@$release${dist == null ? '' : '+$dist'}',
        dist: dist,
        environment: kReleaseMode
            ? 'production'
            : kProfileMode
            ? 'profile'
            : 'development',
        level: switch (kind) {
          ReportKind.crash => SentryLevel.fatal,
          ReportKind.stutter when value == 'stallResolved' => SentryLevel.info,
          ReportKind.recovered || ReportKind.stutter => SentryLevel.warning,
          _ => SentryLevel.error,
        },
        tags: {
          ...tags,
          'category': kind.name,
          'device': device,
          'channel': appFlavor ?? 'apple',
        },
        contexts: Contexts()..addAll(contexts),
        fingerprint: fingerprint,
        debugMeta: images.isEmpty ? null : DebugMeta(images: images),
        exceptions: [
          SentryException(
            type: type,
            value: value,
            mechanism: Mechanism(
              type: kind.name,
              handled: kind != ReportKind.crash && kind != ReportKind.unhandled,
            ),
            stackTrace: frames.isEmpty
                ? null
                : SentryStackTrace(frames: frames),
          ),
        ],
      ),
    );
  }
}
