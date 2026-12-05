import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kriya_code/core/crash_reporter.dart';
import 'package:kriya_code/core/tejas_telemetry_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() async {
    await TejasTelemetryService.detachFromCrashReporter();
  });

  group('TejasTelemetryService configuration & fail-open', () {
    test('is a no-op when TEJAS_TELEMETRY_URL or token is unset', () async {
      var called = false;
      final client = MockClient((_) async {
        called = true;
        return http.Response('ok', 200);
      });

      final unsetUrl = TejasTelemetryService(
        telemetryUrl: '',
        telemetryToken: 'tok-123',
        client: client,
      );
      expect(unsetUrl.isConfigured, isFalse);
      expect(
        await unsetUrl.report(
          errorType: 'StateError',
          errorMessage: 'boom',
        ),
        isFalse,
      );

      final unsetToken = TejasTelemetryService(
        telemetryUrl: 'https://tejas.example.com',
        telemetryToken: '',
        client: client,
      );
      expect(unsetToken.isConfigured, isFalse);
      expect(
        await unsetToken.report(
          errorType: 'StateError',
          errorMessage: 'boom',
        ),
        isFalse,
      );
      expect(called, isFalse);
    });

    test('fails open on non-2xx responses, socket exceptions, and timeouts',
        () async {
      final serverErrorService = TejasTelemetryService(
        telemetryUrl: 'https://tejas.example.com',
        telemetryToken: 'tok-123',
        client: MockClient((_) async => http.Response('bad gateway', 502)),
      );
      expect(
        await serverErrorService.report(
          errorType: 'StateError',
          errorMessage: 'server 502',
        ),
        isFalse,
      );

      final socketErrorService = TejasTelemetryService(
        telemetryUrl: 'https://tejas.example.com',
        telemetryToken: 'tok-123',
        client: MockClient((_) async => throw const SocketException('offline')),
      );
      expect(
        await socketErrorService.report(
          errorType: 'StateError',
          errorMessage: 'offline',
        ),
        isFalse,
      );

      final timeoutService = TejasTelemetryService(
        telemetryUrl: 'https://tejas.example.com',
        telemetryToken: 'tok-123',
        timeout: const Duration(milliseconds: 20),
        client: MockClient((_) async {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          return http.Response('late', 200);
        }),
      );
      expect(
        await timeoutService.report(
          errorType: 'StateError',
          errorMessage: 'timed out',
        ),
        isFalse,
      );
    });
  });

  group('TejasTelemetryService PII scrubbing', () {
    test('scrubs Bearer, JWT, API keys, emails, and phone numbers', () {
      const jwt = 'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.'
          'SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJVadQssw5c';
      const raw = 'Authorization: Bearer secret-token-999 '
          'jwt=$jwt '
          'gkey=AIzaSyDummyKeyMaterialForTesting1234567890 '
          'groq=gsk_abcdefghijklmnopqrstuvwxyz123456 '
          'openai=sk-proj-abcdefghijklmnopqrstuvwxyz1234 '
          'gh=ghp_a1b2c3d4e5f6g7h8i9j0k1l2m3n4o5p6q7r8 '
          'email=student.test@example.com '
          'phone1=+91-9876543210 phone2=9876543210 phone3=+1 650 555 0199 '
          'url=https://api.example.com/v1?api_key=supersecret&ok=1';

      final scrubbed = TejasTelemetryService.scrubPii(raw);
      expect(scrubbed, isNot(contains('secret-token-999')));
      expect(scrubbed, isNot(contains('eyJhbGciOiJIUzI1NiJ9')));
      expect(scrubbed, isNot(contains('AIzaSyDummy')));
      expect(scrubbed, isNot(contains('gsk_abcdefgh')));
      expect(scrubbed, isNot(contains('sk-proj-abcdefgh')));
      expect(scrubbed, isNot(contains('ghp_a1b2c3')));
      expect(scrubbed, isNot(contains('student.test@example.com')));
      expect(scrubbed, isNot(contains('9876543210')));
      expect(scrubbed, isNot(contains('650 555 0199')));
      expect(scrubbed, isNot(contains('supersecret')));
      expect(scrubbed, contains('[EMAIL_REDACTED]'));
      expect(scrubbed, contains('[PHONE_REDACTED]'));
      expect(scrubbed, contains('[REDACTED]'));
      expect(scrubbed, contains('&ok=1'));
    });

    test('preserves normal stack lines and timestamps', () {
      const trace =
          '#0 main (package:kriya_code/main.dart:42:5) at 2026-12-05T10:00:00Z';
      expect(TejasTelemetryService.scrubPii(trace), trace);
    });
  });

  group('TejasTelemetryService endpoints & CrashReporter hook', () {
    test('posts scrubbed telemetry to Tejas /api/v1/telemetry/ingest', () async {
      late http.Request captured;
      final service = TejasTelemetryService(
        telemetryUrl: 'https://tejas.example.com/',
        telemetryToken: 'ingest-tok-123',
        environment: 'production',
        client: MockClient((request) async {
          captured = request;
          return http.Response('{"ok":true}', 200);
        }),
      );

      expect(service.usesSupabaseRpc, isFalse);
      expect(
        service.resolvedEndpoint.toString(),
        'https://tejas.example.com/api/v1/telemetry/ingest',
      );

      final ok = await service.report(
        errorType: 'StateError',
        errorMessage: 'Failed for user@example.com with Bearer secret-abc',
        stackTrace: 'at lib/editor.dart:10 (phone +91 9876543210)',
        severity: 'warning',
        deviceContext: {'user_email': 'alice@example.com'},
      );

      expect(ok, isTrue);
      expect(captured.headers['Authorization'], 'Bearer ingest-tok-123');
      expect(captured.headers['X-Ingest-Token'], 'ingest-tok-123');

      final body = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(body['project_name'], 'kriya_code');
      expect(body['service_name'], 'kriya_mobile');
      expect(body['severity'], 'warn');
      expect(body['environment'], 'production');
      expect(body['error_message'], isNot(contains('user@example.com')));
      expect(body['error_message'], isNot(contains('secret-abc')));
      expect(body['stack_trace'], isNot(contains('9876543210')));
      expect(
        (body['device_context'] as Map<String, dynamic>)['user_email'],
        '[EMAIL_REDACTED]',
      );
    });

    test('posts scrubbed RPC payload to Supabase ingest_ecosystem_telemetry',
        () async {
      late http.Request captured;
      final service = TejasTelemetryService(
        telemetryUrl: 'https://demo.supabase.co',
        telemetryToken: 'ingest-tok-456',
        supabaseAnonKey: 'sb_publishable_demo_anon_key_123456',
        environment: 'dev',
        client: MockClient((request) async {
          captured = request;
          return http.Response('{"ticket_id":"123"}', 200);
        }),
      );

      expect(service.usesSupabaseRpc, isTrue);
      expect(
        service.resolvedEndpoint.toString(),
        'https://demo.supabase.co/rest/v1/rpc/ingest_ecosystem_telemetry',
      );

      final ok = await service.report(
        errorType: 'RenderError',
        errorMessage: 'Bad layout for dev@example.com',
        severity: 'fatal',
      );

      expect(ok, isTrue);
      expect(captured.headers['apikey'], 'sb_publishable_demo_anon_key_123456');
      expect(
        captured.headers['Authorization'],
        'Bearer sb_publishable_demo_anon_key_123456',
      );

      final body = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(body['p_project_name'], 'kriya_code');
      expect(body['p_ingest_token'], 'ingest-tok-456');
      expect(body['p_service_name'], 'kriya_mobile');
      expect(body['p_severity'], 'fatal');
      expect(body['p_error_type'], 'RenderError');
      expect(body['p_error_message'], contains('[EMAIL_REDACTED]'));
      expect(body['p_environment'], 'dev');
    });

    test('attachToCrashReporter forwards CrashReporter.onError events',
        () async {
      final dir = await Directory.systemTemp.createTemp('kriya_telem_crash');
      addTearDown(() => dir.delete(recursive: true));
      CrashReporter.useLogFileForTesting(File('${dir.path}/crash.log'));
      await CrashReporter.init(enabled: true);

      final completer = Completer<Map<String, dynamic>>();
      final service = TejasTelemetryService(
        telemetryUrl: 'https://tejas.example.com',
        telemetryToken: 'ingest-tok-789',
        client: MockClient((request) async {
          if (!completer.isCompleted) {
            completer.complete(
              jsonDecode(request.body) as Map<String, dynamic>,
            );
          }
          return http.Response('{"ok":true}', 200);
        }),
      );

      TejasTelemetryService.attachToCrashReporter(service: service);
      CrashReporter.recordZoneError(
        StateError('Crash for owner@example.com'),
        StackTrace.current,
      );

      final sent = await completer.future.timeout(const Duration(seconds: 2));
      expect(sent['error_type'], 'ZONE ERROR');
      expect(sent['severity'], 'fatal');
      expect(sent['error_message'], contains('[EMAIL_REDACTED]'));
      expect(sent['error_message'], isNot(contains('owner@example.com')));
    });

    test('attachToCrashReporter does not forward when disabled', () async {
      final dir = await Directory.systemTemp.createTemp('kriya_telem_disabled');
      addTearDown(() => dir.delete(recursive: true));
      CrashReporter.useLogFileForTesting(File('${dir.path}/crash.log'));
      await CrashReporter.init(enabled: true);

      var called = false;
      final service = TejasTelemetryService(
        telemetryUrl: 'https://tejas.example.com',
        telemetryToken: 'ingest-tok-789',
        client: MockClient((_) async {
          called = true;
          return http.Response('ok', 200);
        }),
      );

      TejasTelemetryService.attachToCrashReporter(
        service: service,
        enabled: false,
      );
      CrashReporter.recordZoneError(StateError('ignored'), StackTrace.current);
      await pumpEventQueue();

      expect(called, isFalse);
    });
  });
}
