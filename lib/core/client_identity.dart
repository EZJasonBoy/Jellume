import 'package:flutter/services.dart' show appBuildName;

import 'models.dart';

/// A blank override always follows the current build, including after restore.
/// DeviceId, account IDs and tokens are never sourced from these settings.
enum IdentityField {
  userAgent(
    customUserAgentSetting,
    '自定义 UA',
    ClientIdentity.defaultUserAgent,
    1024,
  ),
  client(customClientSetting, '客户端名称（Client）', ClientIdentity.name, 128),
  device(customDeviceSetting, '设备名称（Device）', ClientIdentity.name, 128),
  version(
    customVersionSetting,
    '客户端版本（Version）',
    ClientIdentity.buildVersion,
    128,
  );

  const IdentityField(this.key, this.label, this.fallback, this.maxLength);
  final String key, label, fallback;
  final int maxLength;

  static final byKey = {for (final field in values) field.key: field};

  String? normalize(Object? value) {
    if (value is! String || value.length > maxLength) return null;
    // UA is a raw HTTP header. MediaBrowser fields support Unicode through
    // percent encoding. Reject control characters before trimming either.
    if (this == userAgent
        ? value.codeUnits.any((c) => c < 0x20 || c > 0x7e)
        : _control.hasMatch(value)) {
      return null;
    }
    return value.trim();
  }

  static final _control = RegExp(r'[\x00-\x1f\x7f-\x9f\u2028\u2029]');
}

/// Read on demand so existing connections also see a saved edit or reset.
final class ClientIdentity {
  static const name = 'Jellume';
  static const buildVersion = appBuildName ?? '0.0.0';
  static const defaultUserAgent = '$name/$buildVersion';

  const ClientIdentity([this._read]);
  final Object? Function(String key)? _read;

  String _value(IdentityField field) {
    final value = field.normalize(_read?.call(field.key));
    return value == null || value.isEmpty ? field.fallback : value;
  }

  String get userAgent => _value(IdentityField.userAgent);
  String get client => _value(IdentityField.client);
  String get device => _value(IdentityField.device);
  String get version => _value(IdentityField.version);
}
