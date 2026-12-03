import 'dart:io' show Platform;
import 'dart:math' show Random;

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../core/security/obfuscated_strings.dart';

class DeviceIdProvider {
  static final _channel = MethodChannel(SecurityStrings.integrityChannel);
  static const _fallbackKey = 'bcode_device_fallback_id_v1';
  static String? _cachedId;

  static Future<String> getDeviceId({
    FlutterSecureStorage? secureStorage,
    bool? isTestEnv,
  }) async {
    if (_cachedId != null) return _cachedId!;
    final inTest =
        isTestEnv ?? Platform.environment.containsKey('FLUTTER_TEST');
    if (inTest) {
      return 'KRIYA-DEV-LOCAL';
    }
    try {
      final id =
          await _channel.invokeMethod<String>(SecurityStrings.methodDeviceId);
      if (id != null && id.isNotEmpty) {
        _cachedId = id;
        return id;
      }
    } catch (_) {}

    try {
      final storage = secureStorage ?? const FlutterSecureStorage();
      final existing = await storage.read(key: _fallbackKey);
      if (existing != null && existing.isNotEmpty) {
        _cachedId = existing;
        return existing;
      }
      final rng = Random.secure();
      final entropy = List<int>.generate(16, (_) => rng.nextInt(256));
      final hash =
          sha256.convert(entropy).toString().substring(0, 8).toUpperCase();
      final generated = 'KRIYA-$hash';
      await storage.write(key: _fallbackKey, value: generated);
      _cachedId = generated;
      return generated;
    } catch (_) {}

    return '';
  }

  static void setMockDeviceId(String? id) {
    _cachedId = id;
  }
}
