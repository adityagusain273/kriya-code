import 'dart:convert';
import 'package:kriya_code/core/update_service.dart';
import 'package:kriya_code/settings/settings_page.dart';
import 'package:kriya_code/settings/settings_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('UpdateService.isNewerVersion', () {
    test('detects newer semantic versions', () {
      expect(UpdateService.isNewerVersion('1.0.0', '1.0.1'), isTrue);
      expect(UpdateService.isNewerVersion('1.0.0', 'v1.1.0'), isTrue);
      expect(UpdateService.isNewerVersion('1.0.0', 'V2.0.0'), isTrue);
    });

    test('detects older or equal versions', () {
      expect(UpdateService.isNewerVersion('1.0.1', '1.0.0'), isFalse);
      expect(UpdateService.isNewerVersion('1.0.0', '1.0.0'), isFalse);
      expect(UpdateService.isNewerVersion('1.0.0', 'v1.0.0'), isFalse);
    });

    test('handles build numbers correctly', () {
      expect(UpdateService.isNewerVersion('1.0.0+10', 'v1.0.0+11'), isTrue);
      expect(UpdateService.isNewerVersion('1.0.0+10', '1.0.0+10'), isFalse);
      expect(UpdateService.isNewerVersion('1.0.0+10', '1.0.0+9'), isFalse);
      expect(UpdateService.isNewerVersion('1.0.0+10', '1.0.1'), isTrue);
      expect(UpdateService.isNewerVersion('1.0.0', '1.0.0+1'), isTrue);
    });

    test('handles empty or malformed inputs safely', () {
      expect(UpdateService.isNewerVersion('', '1.0.0'), isFalse);
      expect(UpdateService.isNewerVersion('1.0.0', ''), isFalse);
    });
  });

  group('UpdateService.checkForUpdates', () {
    test('returns UpdateInfo with hasUpdate: true when release is newer',
        () async {
      final mockClient = MockClient((request) async {
        expect(request.url.toString(), UpdateService.latestReleaseEndpoint);
        expect(request.headers['User-Agent'], 'Kriya-Editor');
        return http.Response(
          jsonEncode({
            'tag_name': 'v1.1.0',
            'html_url':
                'https://github.com/adityagusain273/kriya-code/releases/tag/v1.1.0',
          }),
          200,
        );
      });

      final service = UpdateService(client: mockClient);
      final info = await service.checkForUpdates(currentVersion: '1.0.0+10');

      expect(info, isNotNull);
      expect(info!.hasUpdate, isTrue);
      expect(info.latestVersion, 'v1.1.0');
      expect(info.releaseUrl,
          'https://github.com/adityagusain273/kriya-code/releases/tag/v1.1.0');
    });

    test('returns UpdateInfo with hasUpdate: false when already up to date',
        () async {
      final mockClient = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'tag_name': 'v1.0.0+10',
            'html_url':
                'https://github.com/adityagusain273/kriya-code/releases/tag/v1.0.0+10',
          }),
          200,
        );
      });

      final service = UpdateService(client: mockClient);
      final info = await service.checkForUpdates(currentVersion: '1.0.0+10');

      expect(info, isNotNull);
      expect(info!.hasUpdate, isFalse);
    });

    test('returns null when GitHub API fails', () async {
      final mockClient = MockClient((request) async {
        return http.Response('Not Found', 404);
      });

      final service = UpdateService(client: mockClient);
      final info = await service.checkForUpdates(currentVersion: '1.0.0+10');

      expect(info, isNull);
    });
  });

  group('UpdateService.showUpdateDialog', () {
    testWidgets('shows lightweight update dialog with correct text and buttons',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () {
                    const UpdateService().showUpdateDialog(
                      context,
                      releaseUrl:
                          'https://github.com/advaiti/b_code/releases/latest',
                      latestVersion: 'v1.1.0',
                    );
                  },
                  child: const Text('Show Dialog'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Show Dialog'));
      await tester.pumpAndSettle();

      expect(find.text('Update Available'), findsOneWidget);
      expect(
        find.text(
            'New Kriya update available! Tap to download the latest compilers and fixes.'),
        findsOneWidget,
      );
      expect(find.text('Later'), findsOneWidget);
      expect(find.text('Download'), findsOneWidget);

      await tester.tap(find.text('Later'));
      await tester.pumpAndSettle();
      expect(find.text('Update Available'), findsNothing);
    });
  });

  group('UpdateService release URL trust', () {
    test('keeps a GitHub release URL', () async {
      final mockClient = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'tag_name': 'v1.0.1',
            'html_url':
                'https://github.com/adityagusain273/kriya-code/releases/tag/v1.0.1',
          }),
          200,
        );
      });

      final info = await UpdateService(client: mockClient)
          .checkForUpdates(currentVersion: '1.0.0+1');

      expect(info?.releaseUrl, startsWith('https://github.com/'));
    });

    test('replaces a release URL that does not point at GitHub', () async {
      final mockClient = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'tag_name': 'v1.0.1',
            'html_url': 'https://evil.example/app.apk',
          }),
          200,
        );
      });

      final info = await UpdateService(client: mockClient)
          .checkForUpdates(currentVersion: '1.0.0+1');

      expect(
        info?.releaseUrl,
        'https://github.com/adityagusain273/kriya-code/releases/latest',
      );
    });
  });

  group('UpdateService.latestUpdate notifier & SettingsPage badges', () {
    tearDown(() {
      UpdateService.latestUpdate.value = null;
    });

    test('checkForUpdates updates UpdateService.latestUpdate', () async {
      final mockClient = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'tag_name': 'v2.0.0',
            'html_url':
                'https://github.com/adityagusain273/kriya-code/releases/tag/v2.0.0',
          }),
          200,
        );
      });

      await UpdateService(client: mockClient)
          .checkForUpdates(currentVersion: '1.0.0');

      expect(UpdateService.latestUpdate.value?.hasUpdate, isTrue);
      expect(UpdateService.latestUpdate.value?.latestVersion, 'v2.0.0');
    });

    testWidgets(
        'SettingsPage shows update dots in About tab and Check for Updates tile when update is available',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = SettingsStore(prefs);

      UpdateService.latestUpdate.value = const UpdateInfo(
        hasUpdate: false,
        currentVersion: '1.0.0',
        latestVersion: '1.0.0',
        releaseUrl:
            'https://github.com/adityagusain273/kriya-code/releases/latest',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SettingsPage(store: store),
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(const Key('about_update_dot')), findsNothing);
      expect(find.byKey(const Key('check_update_dot')), findsNothing);

      UpdateService.latestUpdate.value = const UpdateInfo(
        hasUpdate: true,
        currentVersion: '1.0.0',
        latestVersion: 'v1.1.0',
        releaseUrl:
            'https://github.com/adityagusain273/kriya-code/releases/tag/v1.1.0',
      );
      await tester.pump();

      // About tab shows the red dot
      expect(find.byKey(const Key('about_update_dot')), findsOneWidget);

      await tester.tap(find.text('About'));
      await tester.pumpAndSettle();

      // Both About tab and Check for Updates tile show the red dot
      expect(find.byKey(const Key('about_update_dot')), findsOneWidget);
      expect(find.byKey(const Key('check_update_dot')), findsOneWidget);
      expect(
        find.text('Update v1.1.0 available — tap to update'),
        findsOneWidget,
      );
    });
  });
}
