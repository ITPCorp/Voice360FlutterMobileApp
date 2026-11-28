import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// The long-lived device token that keeps this phone signed in (CRM
/// migration 302, `/portal/crm/auth/device-session`).
///
/// The portal JWT lasts 24 h. Before this, a phone left alone for a day came
/// back to "Your session expired", and SSO users had no saved password to
/// fall back on. The device token lasts 90 days from its last use and is
/// swapped for a new one on every refresh, so it lives in the platform secure
/// store (iOS Keychain, Android Keystore), never in SharedPreferences.
class DeviceSessionStore {
  DeviceSessionStore({FlutterSecureStorage? storage})
      : _storage = storage ??
            const FlutterSecureStorage(
              // Readable after the first unlock, so a push that wakes the
              // app in the background can still renew the session.
              iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock),
            );

  final FlutterSecureStorage _storage;

  static const String _kToken = 'v360_device_session_token';

  Future<String?> read() async {
    try {
      final t = await _storage.read(key: _kToken);
      return (t == null || t.isEmpty) ? null : t;
    } catch (_) {
      return null;
    }
  }

  Future<void> write(String token) async {
    await _storage.write(key: _kToken, value: token);
  }

  Future<void> clear() async {
    try {
      await _storage.delete(key: _kToken);
    } catch (_) {}
  }
}

/// Seconds until a JWT's `exp`, or null when it cannot be read. Only used to
/// decide whether the stored token is still good enough to open the app
/// without waiting for a refresh; the server stays the judge.
int? jwtSecondsLeft(String? token, {DateTime? now}) {
  if (token == null) return null;
  final parts = token.split('.');
  if (parts.length != 3) return null;
  try {
    final payload = json.decode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))));
    final exp = payload is Map ? payload['exp'] : null;
    if (exp is! num) return null;
    final nowSec = (now ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000;
    return exp.toInt() - nowSec;
  } catch (_) {
    return null;
  }
}
