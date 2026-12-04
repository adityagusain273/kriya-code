import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kriya_code/app.dart';
import 'package:kriya_code/core/crash_reporter.dart';
import 'package:kriya_code/settings/settings_page.dart';
import 'package:kriya_code/settings/settings_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('kriya_crash_popup_test_');
    CrashReporter.useLogFileForTesting(File('${tempDir.path}/crash.log'));
    await CrashReporter.init(enabled: true);
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('CrashReporter.onError stream', () {
    test('emits redacted CrashEvent for zone errors', () async {
      final events = <CrashEvent>[];
      final sub = CrashReporter.onError.listen(events.add);
      addTearDown(sub.cancel);

      CrashReporter.recordZoneError(
        StateError('failed with ghp_1234567890abcdefghijklmnop'),
        StackTrace.current,
      );
      await pumpEventQueue();

      expect(events, hasLength(1));
      expect(events.single.type, 'ZONE ERROR');
      expect(events.single.summary, contains('[REDACTED]'));
      expect(events.single.summary, isNot(contains('ghp_')));
      expect(events.single.details, isNot(contains('ghp_')));
    });

    test('deduplicates identical render errors within 500ms', () async {
      final events = <CrashEvent>[];
      final sub = CrashReporter.onError.listen(events.add);
      addTearDown(sub.cancel);

      final details = FlutterErrorDetails(
        exception: StateError('RenderBox was not laid out'),
        stack: StackTrace.current,
      );
      CrashReporter.recordRenderError(details);
      CrashReporter.recordRenderError(details);
      await pumpEventQueue();

      expect(events, hasLength(1));
      expect(events.single.type, 'RENDER ERROR');
    });
  });

  group('BCodeApp crash popup', () {
    Future<SettingsStore> createSettings() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      return SettingsStore(prefs);
    }

    testWidgets('shows popup on error and guards against re-entrancy',
        (tester) async {
      final settings = await createSettings();

      await tester.pumpWidget(
        BCodeApp(
          settings: settings,
          home: const Scaffold(body: Text('Home')),
        ),
      );
      await tester.pump();

      CrashReporter.recordZoneError(
        StateError('First crash'),
        StackTrace.current,
      );
      CrashReporter.recordZoneError(
        StateError('Second crash while open'),
        StackTrace.current,
      );
      CrashReporter.recordZoneError(
        StateError('Third crash while open'),
        StackTrace.current,
      );
      await tester.pumpAndSettle();

      expect(find.text('Unexpected Error'), findsOneWidget);
      expect(find.text('Take Screenshot'), findsOneWidget);
      expect(find.text('Dismiss'), findsOneWidget);
      expect(find.text('Report a Bug'), findsOneWidget);

      await tester.tap(find.text('Dismiss'));
      await tester.pumpAndSettle();

      expect(find.text('Unexpected Error'), findsNothing);

      // Cooldown blocks immediate re-popup on cascading error.
      CrashReporter.recordZoneError(
        StateError('Cascading error during cooldown'),
        StackTrace.current,
      );
      await tester.pumpAndSettle();
      expect(find.text('Unexpected Error'), findsNothing);
    });

    testWidgets('shows crash popup only once per session even with zero cooldown',
        (tester) async {
      final settings = await createSettings();

      await tester.pumpWidget(
        BCodeApp(
          settings: settings,
          crashDialogCooldown: Duration.zero,
          home: const Scaffold(body: Text('Home')),
        ),
      );
      await tester.pump();

      CrashReporter.recordZoneError(
        StateError('First crash'),
        StackTrace.current,
      );
      await tester.pumpAndSettle();
      expect(find.text('Unexpected Error'), findsOneWidget);

      await tester.tap(find.text('Dismiss'));
      await tester.pumpAndSettle();
      expect(find.text('Unexpected Error'), findsNothing);

      CrashReporter.recordZoneError(
        StateError('Later crash after dismiss'),
        StackTrace.current,
      );
      await tester.pumpAndSettle();
      expect(find.text('Unexpected Error'), findsNothing);
    });

    testWidgets('captures screenshot and redirects to pre-filled bug report',
        (tester) async {
      final settings = await createSettings();
      var captureCalls = 0;

      await tester.pumpWidget(
        BCodeApp(
          settings: settings,
          crashDialogCooldown: Duration.zero,
          captureScreenshot: (_) async {
            captureCalls++;
            return '${tempDir.path}/kriya_crash_test.png';
          },
          home: const Scaffold(body: Text('Home')),
        ),
      );
      await tester.pump();

      CrashReporter.recordZoneError(
        StateError('Boom in editor'),
        StackTrace.current,
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Take Screenshot'));
      await tester.pumpAndSettle();

      expect(captureCalls, 1);
      expect(
        find.text('Screenshot attached: kriya_crash_test.png'),
        findsOneWidget,
      );

      await tester.tap(find.text('Report a Bug'));
      await tester.pumpAndSettle();

      expect(find.text('Report a Bug / Feedback'), findsOneWidget);
      expect(find.textContaining('Boom in editor'), findsWidgets);
      expect(
        find.text('${tempDir.path}/kriya_crash_test.png'),
        findsOneWidget,
      );

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(find.text('Report a Bug / Feedback'), findsNothing);
    });
  });

  testWidgets('showBugReportDialog disposes controller safely after close',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showBugReportDialog(
                context,
                initialMessage: 'Initial bug details',
              ),
              child: const Text('Open Bug Report'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open Bug Report'));
    await tester.pumpAndSettle();

    expect(find.text('Report a Bug / Feedback'), findsOneWidget);
    expect(find.text('Initial bug details'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(find.text('Report a Bug / Feedback'), findsNothing);
  });
}
