import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../core/di.dart';
import '../core/security/obfuscated_strings.dart';
import 'device_id_provider.dart';
import 'entitlement_service.dart';
import 'license_service.dart';

/// Optional online license revocation check against the activation bot.
///
/// Fails open on offline networks, Render sleep timeouts, or malformed replies
/// so legitimate offline students are never locked out. Only an explicit,
/// RSA-verified `revoked: true` response revokes local Pro state.
class LicenseStatusService {
  static String get defaultEndpoint {
    const envUrl = String.fromEnvironment('KRIYA_BOT_URL');
    return envUrl.isNotEmpty ? envUrl : SecurityStrings.defaultBotUrl;
  }

  final String baseUrl;
  final http.Client? _client;
  final LicenseVerifier _verifier;
  DateTime? _lastSyncAt;

  LicenseStatusService({
    String? baseUrl,
    http.Client? client,
    LicenseVerifier? verifier,
  })  : baseUrl = baseUrl ?? defaultEndpoint,
        _client = client,
        _verifier = verifier ?? LicenseVerifier();

  Future<bool?> checkRevoked(
    String deviceId, {
    Duration timeout = const Duration(seconds: 4),
    DateTime? now,
  }) async {
    final normalized = deviceId.trim().toUpperCase();
    if (normalized.isEmpty ||
        (!normalized.startsWith('KRIYA-') && !normalized.startsWith('BCODE-'))) {
      return null;
    }
    if (Platform.environment.containsKey('FLUTTER_TEST') && _client == null) {
      return null;
    }

    final client = _client ?? http.Client();
    final shouldClose = _client == null;
    try {
      final uri = Uri.parse('${baseUrl.replaceAll(RegExp(r'/+$'), '')}/api/license/status');
      final response = await client
          .post(
            uri,
            headers: const {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: jsonEncode({'device_id': normalized}),
          )
          .timeout(timeout);

      if (response.statusCode != 200) return null;

      final data = jsonDecode(response.body);
      if (data is! Map<String, dynamic>) return null;

      final revoked = data['revoked'];
      final ts = (data['ts'] as num?)?.toInt();
      final signature = data['signature'] as String?;
      if (revoked is! bool || ts == null || signature == null || signature.isEmpty) {
        return null;
      }

      final verifiedPayload = _verifier.verifySignedPayload(signature);
      final expectedPayload = 'status:$normalized:${revoked ? 1 : 0}:$ts';
      if (verifiedPayload != expectedPayload) return null;

      final refNow = now ??
          (sl.isRegistered<EntitlementService>()
              ? sl<EntitlementService>().effectiveNow
              : DateTime.now().toUtc());
      final refEpoch = refNow.toUtc().millisecondsSinceEpoch ~/ 1000;
      if ((refEpoch - ts).abs() > 86400) return null;

      return revoked;
    } catch (_) {
      return null;
    } finally {
      if (shouldClose) client.close();
    }
  }

  Future<bool> syncRevocationIfNeeded(
    EntitlementService entitlements, {
    bool force = false,
    Duration cooldown = const Duration(hours: 6),
  }) async {
    if (!entitlements.isPro) return false;
    final currentTime = DateTime.now();
    if (!force &&
        _lastSyncAt != null &&
        currentTime.difference(_lastSyncAt!) < cooldown) {
      return false;
    }
    _lastSyncAt = currentTime;

    final deviceId = await DeviceIdProvider.getDeviceId();
    final revoked = await checkRevoked(deviceId);
    if (revoked == true) {
      await entitlements.setProTier(false);
      return true;
    }
    return false;
  }

  static Future<void> syncIfRegistered({VoidCallback? onRevoked}) async {
    try {
      if (!sl.isRegistered<EntitlementService>() ||
          !sl.isRegistered<LicenseStatusService>()) {
        return;
      }
      final entitlements = sl<EntitlementService>();
      if (!entitlements.isPro) return;
      final revoked = await sl<LicenseStatusService>().syncRevocationIfNeeded(
        entitlements,
      );
      if (revoked && onRevoked != null) {
        onRevoked();
      }
    } catch (_) {}
  }
}
