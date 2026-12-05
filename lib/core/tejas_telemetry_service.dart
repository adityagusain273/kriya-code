import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'crash_reporter.dart';

class _TelemetryTarget {
  final Uri uri;
  final bool isSupabaseRpc;

  const _TelemetryTarget({
    required this.uri,
    required this.isSupabaseRpc,
  });
}

class TejasTelemetryService {
  static const String _envUrl = String.fromEnvironment('TEJAS_TELEMETRY_URL');
  static const String _envToken = String.fromEnvironment('TEJAS_TELEMETRY_TOKEN');
  static const String _envSupabaseAnonKey =
      String.fromEnvironment('TEJAS_SUPABASE_ANON_KEY');

  static const Duration defaultTimeout = Duration(seconds: 3);
  static const Set<String> _validSeverities = {
    'debug',
    'info',
    'warn',
    'error',
    'fatal',
  };

  static final RegExp _authHeaderPattern = RegExp(
    r'Authorization:\s*(?:Bearer|Basic|Token)\s+[^\s,;]+',
    caseSensitive: false,
  );
  static final RegExp _bearerPattern = RegExp(
    r'Bearer\s+[A-Za-z0-9\-._~+/]+=*',
    caseSensitive: false,
  );
  static final RegExp _basicPattern = RegExp(
    r'Basic\s+[A-Za-z0-9+/=]{8,}',
    caseSensitive: false,
  );
  static final RegExp _jwtPattern = RegExp(
    r'eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]{5,}',
  );
  static final RegExp _githubFinePattern = RegExp(
    r'github_pat_[A-Za-z0-9_]{20,}',
    caseSensitive: false,
  );
  static final RegExp _githubClassicPattern = RegExp(
    r'gh[opsur]_[A-Za-z0-9]{20,}',
    caseSensitive: false,
  );
  static final RegExp _googleKeyPattern = RegExp(r'\bAIza[A-Za-z0-9_\-]{20,}');
  static final RegExp _groqKeyPattern = RegExp(r'\bgsk_[A-Za-z0-9_\-]{20,}');
  static final RegExp _skKeyPattern = RegExp(
    r'\bsk-(?:ant-|proj-|live-|test-)?[A-Za-z0-9_\-]{16,}',
  );
  static final RegExp _supabaseKeyPattern = RegExp(
    r'\bsb_(?:publishable|secret)_[A-Za-z0-9_\-]{16,}',
  );
  static final RegExp _razorpayKeyPattern = RegExp(
    r'\brzp_(?:live|test)_[A-Za-z0-9]{10,}',
  );
  static final RegExp _querySecretPattern = RegExp(
    r'([?&](?:key|api[_-]?key|token|access_token|refresh_token|secret|client_secret|password)=)[^&\s]+',
    caseSensitive: false,
  );
  static final RegExp _kvSecretPattern = RegExp(
    r'''((?:x-goog-api-key|x-api-key|apikey|api[_-]?key|access_token|refresh_token|client_secret|ingest_token)["']?\s*[:=]\s*["']?)[^"'\s,&}]+''',
    caseSensitive: false,
  );
  static final RegExp _emailPattern = RegExp(
    r'\b[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}\b',
  );
  static final RegExp _formattedPhonePattern = RegExp(
    r'(?<!\d)(?:\+\d{1,3}[-\s]?)?(?:\(\d{3}\)[-\s]?|\d{3}[-\s])\d{3}[-\s]\d{4}(?!\d)',
  );
  static final RegExp _indianPhonePattern = RegExp(
    r'(?<!\d)(?:\+\d{1,3}[-\s]?)?[6-9]\d{9}(?!\d)',
  );
  static final RegExp _intlPhonePattern = RegExp(
    r'(?<!\d)\+\d{1,3}[-\s]?\d{7,12}(?!\d)',
  );

  static StreamSubscription<CrashEvent>? _crashSubscription;

  final String _telemetryUrl;
  final String _telemetryToken;
  final String _supabaseAnonKey;
  final String _projectName;
  final String _serviceName;
  final String _environment;
  final Duration _timeout;
  final http.Client? _client;

  TejasTelemetryService({
    String telemetryUrl = _envUrl,
    String telemetryToken = _envToken,
    String supabaseAnonKey = _envSupabaseAnonKey,
    String projectName = 'kriya_code',
    String serviceName = 'kriya_mobile',
    String? environment,
    Duration timeout = defaultTimeout,
    http.Client? client,
  })  : _telemetryUrl = telemetryUrl.trim(),
        _telemetryToken = telemetryToken.trim(),
        _supabaseAnonKey = supabaseAnonKey.trim(),
        _projectName = projectName,
        _serviceName = serviceName,
        _environment = environment ?? (kReleaseMode ? 'production' : 'dev'),
        _timeout = timeout,
        _client = client;

  bool get isConfigured =>
      _telemetryToken.isNotEmpty && _resolveTarget() != null;

  @visibleForTesting
  Uri? get resolvedEndpoint => _resolveTarget()?.uri;

  @visibleForTesting
  bool get usesSupabaseRpc => _resolveTarget()?.isSupabaseRpc ?? false;

  _TelemetryTarget? _resolveTarget() {
    if (_telemetryUrl.isEmpty) return null;
    final uri = Uri.tryParse(_telemetryUrl);
    if (uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        uri.host.isEmpty) {
      return null;
    }

    final host = uri.host.toLowerCase();
    final path = uri.path.endsWith('/')
        ? uri.path.substring(0, uri.path.length - 1)
        : uri.path;

    final isSupabase = host.endsWith('.supabase.co') ||
        host.endsWith('.supabase.in') ||
        path.contains('/rest/v1') ||
        path.endsWith('/ingest_ecosystem_telemetry');

    if (isSupabase) {
      final Uri endpoint;
      if (path.endsWith('/ingest_ecosystem_telemetry')) {
        endpoint = uri;
      } else if (path.endsWith('/rest/v1')) {
        endpoint = uri.replace(path: '$path/rpc/ingest_ecosystem_telemetry');
      } else if (path.endsWith('/rest/v1/rpc')) {
        endpoint = uri.replace(path: '$path/ingest_ecosystem_telemetry');
      } else {
        endpoint = uri.replace(
          path: '$path/rest/v1/rpc/ingest_ecosystem_telemetry',
        );
      }
      return _TelemetryTarget(uri: endpoint, isSupabaseRpc: true);
    }

    final endpoint = path.endsWith('/api/v1/telemetry/ingest')
        ? uri
        : uri.replace(path: '$path/api/v1/telemetry/ingest');
    return _TelemetryTarget(uri: endpoint, isSupabaseRpc: false);
  }

  static void attachToCrashReporter({
    TejasTelemetryService? service,
    bool enabled = true,
  }) {
    try {
      _crashSubscription?.cancel();
      _crashSubscription = null;
      if (!enabled) return;
      final target = service ?? TejasTelemetryService();
      if (!target.isConfigured) return;
      _crashSubscription = CrashReporter.onError.listen(
        (event) => unawaited(target.reportCrashEvent(event)),
        onError: (_) {},
      );
    } catch (_) {}
  }

  @visibleForTesting
  static Future<void> detachFromCrashReporter() async {
    await _crashSubscription?.cancel();
    _crashSubscription = null;
  }

  static String scrubPii(String input) {
    if (input.isEmpty) return '';
    var result = input;
    result = result.replaceAll(_authHeaderPattern, 'Authorization: [REDACTED]');
    result = result.replaceAll(_bearerPattern, 'Bearer [REDACTED]');
    result = result.replaceAll(_basicPattern, 'Basic [REDACTED]');
    result = result.replaceAll(_jwtPattern, '[REDACTED]');
    result = result.replaceAll(_githubFinePattern, '[REDACTED]');
    result = result.replaceAll(_githubClassicPattern, '[REDACTED]');
    result = result.replaceAll(_googleKeyPattern, '[REDACTED]');
    result = result.replaceAll(_groqKeyPattern, '[REDACTED]');
    result = result.replaceAll(_skKeyPattern, '[REDACTED]');
    result = result.replaceAll(_supabaseKeyPattern, '[REDACTED]');
    result = result.replaceAll(_razorpayKeyPattern, '[REDACTED]');
    result = result.replaceAllMapped(
      _querySecretPattern,
      (m) => '${m.group(1)}[REDACTED]',
    );
    result = result.replaceAllMapped(
      _kvSecretPattern,
      (m) => '${m.group(1)}[REDACTED]',
    );
    result = result.replaceAll(_emailPattern, '[EMAIL_REDACTED]');
    result = result.replaceAll(_formattedPhonePattern, '[PHONE_REDACTED]');
    result = result.replaceAll(_indianPhonePattern, '[PHONE_REDACTED]');
    result = result.replaceAll(_intlPhonePattern, '[PHONE_REDACTED]');
    return result;
  }

  static String _normalizeSeverity(String severity) {
    final normalized = severity.trim().toLowerCase();
    if (_validSeverities.contains(normalized)) return normalized;
    if (normalized == 'warning') return 'warn';
    if (normalized == 'critical') return 'fatal';
    return 'error';
  }

  static String _truncate(String value, int maxLength) {
    if (value.length <= maxLength) return value;
    return value.substring(0, maxLength);
  }

  static dynamic _sanitizeValue(dynamic value) {
    if (value == null || value is num || value is bool) return value;
    if (value is String) return scrubPii(value);
    if (value is Map) {
      return {
        for (final entry in value.entries)
          scrubPii(entry.key.toString()): _sanitizeValue(entry.value),
      };
    }
    if (value is Iterable) {
      return value.map(_sanitizeValue).toList();
    }
    return scrubPii(value.toString());
  }

  static Map<String, dynamic> _buildDeviceContext(
    Map<String, dynamic>? extra,
  ) {
    final context = <String, dynamic>{
      'platform': Platform.operatingSystem,
      'os_version': scrubPii(Platform.operatingSystemVersion),
    };
    if (extra != null) {
      for (final entry in extra.entries) {
        context[scrubPii(entry.key)] = _sanitizeValue(entry.value);
      }
    }
    return context;
  }

  Future<bool> reportCrashEvent(
    CrashEvent event, {
    Map<String, dynamic>? deviceContext,
  }) {
    final severity =
        event.type == 'ZONE ERROR' || event.type == 'PLATFORM ERROR'
            ? 'fatal'
            : 'error';
    return report(
      errorType: event.type,
      errorMessage: event.summary,
      stackTrace: event.details,
      severity: severity,
      deviceContext: {
        'event_timestamp': event.timestamp.toUtc().toIso8601String(),
        ...?deviceContext,
      },
    );
  }

  Future<bool> report({
    required String errorType,
    required String errorMessage,
    String stackTrace = '',
    String severity = 'error',
    Map<String, dynamic>? deviceContext,
  }) async {
    try {
      if (_telemetryToken.isEmpty) return false;
      final target = _resolveTarget();
      if (target == null) return false;

      final safeType = _truncate(scrubPii(errorType).trim(), 200);
      final safeMessage = _truncate(scrubPii(errorMessage).trim(), 2000);
      final safeStack = _truncate(scrubPii(stackTrace), 16384);
      final safeSeverity = _normalizeSeverity(severity);
      final safeContext = _buildDeviceContext(deviceContext);

      final Map<String, String> headers;
      final Map<String, dynamic> payload;

      if (target.isSupabaseRpc) {
        headers = {
          'Content-Type': 'application/json',
          if (_supabaseAnonKey.isNotEmpty) ...{
            'apikey': _supabaseAnonKey,
            'Authorization': 'Bearer $_supabaseAnonKey',
          },
        };
        payload = {
          'p_project_name': _projectName,
          'p_ingest_token': _telemetryToken,
          'p_service_name': _serviceName,
          'p_severity': safeSeverity,
          'p_error_type': safeType.isEmpty ? 'Error' : safeType,
          'p_error_message':
              safeMessage.isEmpty ? 'Unexpected error' : safeMessage,
          'p_stack_trace': safeStack,
          'p_device_context': safeContext,
          'p_environment': _environment,
        };
      } else {
        headers = {
          'Content-Type': 'application/json',
          'Authorization': 'Bearer $_telemetryToken',
          'X-Ingest-Token': _telemetryToken,
        };
        payload = {
          'project_name': _projectName,
          'ingest_token': _telemetryToken,
          'service_name': _serviceName,
          'severity': safeSeverity,
          'error_type': safeType.isEmpty ? 'Error' : safeType,
          'error_message':
              safeMessage.isEmpty ? 'Unexpected error' : safeMessage,
          'stack_trace': safeStack,
          'device_context': safeContext,
          'environment': _environment,
        };
      }

      final client = _client ?? http.Client();
      try {
        final response = await client
            .post(
              target.uri,
              headers: headers,
              body: jsonEncode(payload),
            )
            .timeout(_timeout);
        return response.statusCode >= 200 && response.statusCode < 300;
      } finally {
        if (_client == null) {
          client.close();
        }
      }
    } catch (_) {
      return false;
    }
  }
}
