import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/di.dart';
import 'device_id_provider.dart';
import 'license_service.dart';
import 'license_status_service.dart';

class Entitlements {
  final bool proTier;
  final Set<String> unlockedRuntimes;
  final Set<String> unlockedExtensions;

  const Entitlements({
    required this.proTier,
    this.unlockedRuntimes = const {},
    this.unlockedExtensions = const {},
  });

  static const free = Entitlements(proTier: false);
}

abstract class EntitlementService {
  /// Re-derives the Pro tier from the stored license key. Must run before the
  /// first frame, because [isRuntimeUnlocked] is synchronous.
  Future<void> restore();

  bool get isPro;
  DateTime? get proExpiryDate;
  DateTime get effectiveNow;

  Future<Entitlements> current();
  bool isRuntimeUnlocked(String runtimeId);
  Future<void> unlockRuntime(String runtimeId);
  bool isExtensionUnlocked(String extensionId);
  Future<void> unlockExtension(String extensionId);
  Future<void> setProTier(bool isPro);
  Future<LicenseValidationResult> activateWithLicenseKey(String licenseKey);
}

class LocalEntitlementService with ChangeNotifier implements EntitlementService {
  static const _unlockedRuntimesKey = 'bcode_unlocked_runtimes';
  static const _unlockedExtensionsKey = 'bcode_unlocked_extensions';
  static const _licenseKeyPref = 'bcode_license_key';
  static const _unlockSecretKey = 'bcode_unlock_secret_v1';
  static const _signedUnlocksKey = 'bcode_unlocks_v1';
  static const _lastSeenEpochKey = 'bcode_last_seen_epoch_v1';

  /// Written by releases up to 1.0.0+10, which trusted this flag as proof of
  /// purchase. Deleted on restore; it is never read.
  static const _legacyProTierKey = 'bcode_pro_tier';

  final SharedPreferences _prefs;
  final FlutterSecureStorage _secureStorage;
  final LicenseVerifier _verifier;
  final LicenseStatusService? _statusService;
  final bool enforceSecureUnlocks;
  final DateTime Function() _clock;
  final bool _enableExpiryTimer;
  final Set<String> _unlockedRuntimes;
  final Set<String> _unlockedExtensions;
  bool _isPro = false;
  DateTime? _proExpiryDate;
  Timer? _expiryTimer;
  bool _disposed = false;
  int _lastSeenEpoch;
  Future<void>? _restore;

  LocalEntitlementService(
    this._prefs, {
    FlutterSecureStorage? secureStorage,
    LicenseVerifier? verifier,
    LicenseStatusService? statusService,
    bool? enforceSecureUnlocks,
    DateTime Function()? clock,
    bool? enableExpiryTimer,
  })  : _secureStorage = secureStorage ?? const FlutterSecureStorage(),
        _verifier = verifier ?? LicenseVerifier(),
        _statusService = statusService,
        enforceSecureUnlocks = enforceSecureUnlocks ??
            !Platform.environment.containsKey('FLUTTER_TEST'),
        _clock = clock ?? DateTime.now,
        _enableExpiryTimer = enableExpiryTimer ??
            !Platform.environment.containsKey('FLUTTER_TEST'),
        _lastSeenEpoch = _prefs.getInt(_lastSeenEpochKey) ?? 0,
        _unlockedRuntimes = (enforceSecureUnlocks ??
                !Platform.environment.containsKey('FLUTTER_TEST'))
            ? <String>{}
            : (_prefs.getStringList(_unlockedRuntimesKey) ?? <String>[]).toSet(),
        _unlockedExtensions = (enforceSecureUnlocks ??
                !Platform.environment.containsKey('FLUTTER_TEST'))
            ? <String>{}
            : (_prefs.getStringList(_unlockedExtensionsKey) ?? <String>[])
                .toSet();

  @override
  void dispose() {
    _disposed = true;
    _expiryTimer?.cancel();
    _expiryTimer = null;
    super.dispose();
  }

  void _scheduleExpiryTimer() {
    _expiryTimer?.cancel();
    _expiryTimer = null;
    if (!_enableExpiryTimer || _disposed || !_isPro) return;
    final expiry = _proExpiryDate;
    if (expiry == null) return;

    final now = effectiveNow;
    if (now.isAfter(expiry)) {
      _handleProExpired();
      return;
    }

    final remaining = expiry.difference(now) + const Duration(seconds: 1);
    const maxChunk = Duration(days: 7);
    final delay = remaining > maxChunk ? maxChunk : remaining;
    _expiryTimer = Timer(delay, () {
      if (_disposed) return;
      if (isPro) {
        _scheduleExpiryTimer();
      }
    });
  }

  void _handleProExpired() {
    if (!_isPro) return;
    _isPro = false;
    _proExpiryDate = null;
    _expiryTimer?.cancel();
    _expiryTimer = null;
    scheduleMicrotask(() {
      if (!_disposed) notifyListeners();
    });
  }

  void _setProState(bool active, {DateTime? expiryDate, bool notify = true}) {
    final nextExpiry = active ? expiryDate : null;
    final changed = _isPro != active || _proExpiryDate != nextExpiry;
    _isPro = active;
    _proExpiryDate = nextExpiry;
    _scheduleExpiryTimer();
    if (notify && changed && !_disposed) {
      notifyListeners();
    }
  }

  @override
  DateTime? get proExpiryDate => isPro ? _proExpiryDate : null;

  @override
  bool get isPro {
    if (!_isPro) return false;
    final expiry = _proExpiryDate;
    if (expiry != null && effectiveNow.isAfter(expiry)) {
      _handleProExpired();
      return false;
    }
    return true;
  }

  @override
  DateTime get effectiveNow {
    final sysEpoch = _clock().toUtc().millisecondsSinceEpoch ~/ 1000;
    if (sysEpoch > _lastSeenEpoch + 60) {
      unawaited(_ratchetClock(sysEpoch));
    }
    final best = max(sysEpoch, _lastSeenEpoch);
    return DateTime.fromMillisecondsSinceEpoch(best * 1000, isUtc: true);
  }

  Future<void> _ratchetClock(int candidateEpoch) async {
    final sysEpoch = _clock().toUtc().millisecondsSinceEpoch ~/ 1000;
    var secureEpoch = 0;
    if (enforceSecureUnlocks) {
      try {
        final raw = await _secureStorage.read(key: _lastSeenEpochKey);
        secureEpoch = int.tryParse(raw ?? '') ?? 0;
      } catch (_) {}
    }
    final prefsEpoch = _prefs.getInt(_lastSeenEpochKey) ?? 0;
    final next = max(max(_lastSeenEpoch, candidateEpoch), max(sysEpoch, max(secureEpoch, prefsEpoch)));
    if (next > _lastSeenEpoch) {
      _lastSeenEpoch = next;
      await _prefs.setInt(_lastSeenEpochKey, next);
      if (enforceSecureUnlocks) {
        try {
          await _secureStorage.write(key: _lastSeenEpochKey, value: '$next');
        } catch (_) {}
      }
    }
  }

  Future<List<int>> _getOrCreateUnlockSecret({bool create = false}) async {
    String? hex;
    try {
      hex = await _secureStorage.read(key: _unlockSecretKey);
    } catch (_) {}
    if (hex != null && hex.length == 64) {
      final out = <int>[];
      var valid = true;
      for (var i = 0; i < 64; i += 2) {
        final b = int.tryParse(hex.substring(i, i + 2), radix: 16);
        if (b == null) {
          valid = false;
          break;
        }
        out.add(b);
      }
      if (valid) return out;
    }
    if (!create) return const [];
    final rng = Random.secure();
    final secret = List<int>.generate(32, (_) => rng.nextInt(256));
    final encoded =
        secret.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    await _secureStorage.write(key: _unlockSecretKey, value: encoded);
    return secret;
  }

  String _signPayload(List<int> secret, String deviceId, String payloadB64) {
    final mac = Hmac(sha256, secret)
        .convert(utf8.encode('$deviceId|$payloadB64'))
        .bytes;
    return mac.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  Future<void> _restoreSecureUnlocks(String currentDevice) async {
    await _prefs.remove(_unlockedRuntimesKey);
    await _prefs.remove(_unlockedExtensionsKey);
    try {
      final secret = await _getOrCreateUnlockSecret();
      if (secret.isEmpty) return;
      final token = await _secureStorage.read(key: _signedUnlocksKey);
      if (token == null || !token.contains('.')) return;
      final dot = token.indexOf('.');
      final payloadB64 = token.substring(0, dot);
      final sigHex = token.substring(dot + 1);
      final expectedHex = _signPayload(secret, currentDevice, payloadB64);
      if (!_constantTimeEquals(sigHex, expectedHex)) return;

      final decoded = jsonDecode(
        utf8.decode(base64Url.decode(base64.normalize(payloadB64))),
      );
      if (decoded is! Map<String, dynamic>) return;
      final r = decoded['r'];
      final e = decoded['e'];
      if (r is List) {
        _unlockedRuntimes
          ..clear()
          ..addAll(r.whereType<String>().where((s) => s.isNotEmpty));
      }
      if (e is List) {
        _unlockedExtensions
          ..clear()
          ..addAll(e.whereType<String>().where((s) => s.isNotEmpty));
      }
    } catch (_) {}
  }

  Future<void> _persistSecureUnlocks() async {
    try {
      final currentDevice = await DeviceIdProvider.getDeviceId();
      final secret = await _getOrCreateUnlockSecret(create: true);
      final runtimes = _unlockedRuntimes.toList()..sort();
      final extensions = _unlockedExtensions.toList()..sort();
      final payloadJson = jsonEncode({'r': runtimes, 'e': extensions});
      final payloadB64 = base64Url.encode(utf8.encode(payloadJson));
      final sigHex = _signPayload(secret, currentDevice, payloadB64);
      await _secureStorage.write(
        key: _signedUnlocksKey,
        value: '$payloadB64.$sigHex',
      );
    } catch (_) {}
  }

  /// Pro is a property of a signature this app can check, never of a stored
  /// boolean: anyone who can edit app data could otherwise flip a preference
  /// and own every paid feature. The key lands in secure storage, and its
  /// signature is re-verified here on every launch.
  @override
  Future<void> restore() => _restore ??= _doRestore();

  Future<void> _doRestore() async {
    await _prefs.remove(_legacyProTierKey);
    final sysEpoch = _clock().toUtc().millisecondsSinceEpoch ~/ 1000;
    await _ratchetClock(sysEpoch);

    final currentDevice = await DeviceIdProvider.getDeviceId();
    if (enforceSecureUnlocks) {
      await _restoreSecureUnlocks(currentDevice);
    }

    String? key;
    try {
      key = await _secureStorage.read(key: _licenseKeyPref);
    } catch (_) {
      // Secure storage unavailable (tests, or a device whose keystore was
      // reset); fall through to the legacy plaintext copy below.
    }
    final legacy = _prefs.getString(_licenseKeyPref);
    if (legacy != null && legacy.isNotEmpty) {
      if (key == null) {
        key = legacy;
      } else {
        // The secure copy won; drop the plaintext one.
        await _prefs.remove(_licenseKeyPref);
      }
    }
    if (key == null || key.isEmpty) return;

    final result = _verifier.validate(
      key,
      currentDeviceId: currentDevice,
      minClockEpoch: _lastSeenEpoch,
      now: _clock(),
    );
    _setProState(result.isValid, expiryDate: result.expiryDate, notify: false);
  }

  @override
  Future<Entitlements> current() async {
    await restore();
    return Entitlements(
      proTier: isPro,
      unlockedRuntimes: Set.unmodifiable(_unlockedRuntimes),
      unlockedExtensions: Set.unmodifiable(_unlockedExtensions),
    );
  }

  @override
  bool isRuntimeUnlocked(String runtimeId) {
    if (isPro) return true;
    if (runtimeId.isEmpty) return false;
    return _unlockedRuntimes.contains(runtimeId);
  }

  @override
  Future<void> unlockRuntime(String runtimeId) async {
    if (runtimeId.isEmpty) return;
    if (_unlockedRuntimes.add(runtimeId)) {
      if (enforceSecureUnlocks) {
        await _persistSecureUnlocks();
      } else {
        await _prefs.setStringList(
          _unlockedRuntimesKey,
          _unlockedRuntimes.toList(),
        );
      }
    }
  }

  @override
  bool isExtensionUnlocked(String extensionId) {
    if (isPro) return true;
    if (extensionId.isEmpty) return false;
    return _unlockedExtensions.contains(extensionId);
  }

  @override
  Future<void> unlockExtension(String extensionId) async {
    if (extensionId.isEmpty) return;
    if (_unlockedExtensions.add(extensionId)) {
      if (enforceSecureUnlocks) {
        await _persistSecureUnlocks();
      } else {
        await _prefs.setStringList(
          _unlockedExtensionsKey,
          _unlockedExtensions.toList(),
        );
      }
    }
  }

  @override
  Future<void> setProTier(bool isPro) async {
    // Granting Pro is only possible through [activateWithLicenseKey]; accepting
    // it from a caller would put the gate back in client-controlled hands.
    if (isPro) return;
    _setProState(false, expiryDate: null, notify: true);
    await _prefs.remove(_licenseKeyPref);
    await _prefs.remove(_legacyProTierKey);
    try {
      await _secureStorage.delete(key: _licenseKeyPref);
    } catch (_) {}
  }

  @override
  Future<LicenseValidationResult> activateWithLicenseKey(String licenseKey) async {
    final sysEpoch = _clock().toUtc().millisecondsSinceEpoch ~/ 1000;
    await _ratchetClock(sysEpoch);
    final currentDevice = await DeviceIdProvider.getDeviceId();
    final result = _verifier.validate(
      licenseKey,
      currentDeviceId: currentDevice,
      minClockEpoch: _lastSeenEpoch,
      now: _clock(),
    );
    if (!result.isValid) return result;

    final boundId = result.deviceId;
    if (boundId != null &&
        (boundId.startsWith('KRIYA-') || boundId.startsWith('BCODE-'))) {
      final checker = _statusService ??
          (sl.isRegistered<LicenseStatusService>()
              ? sl<LicenseStatusService>()
              : null);
      if (checker != null) {
        final revoked = await checker.checkRevoked(
          boundId,
          timeout: const Duration(seconds: 3),
        );
        if (revoked == true) {
          return const LicenseValidationResult(
            isValid: false,
            errorMessage: 'This license key has been revoked.',
          );
        }
      }
    }

    final clean = licenseKey.trim();
    _setProState(true, expiryDate: result.expiryDate, notify: true);
    await _prefs.remove(_legacyProTierKey);
    try {
      await _secureStorage.write(key: _licenseKeyPref, value: clean);
      await _prefs.remove(_licenseKeyPref);
    } catch (_) {
      // No keystore on this device: keep the key in prefs so a paid licence
      // still survives a restart. The signature is what unlocks Pro.
      await _prefs.setString(_licenseKeyPref, clean);
    }
    return result;
  }
}
