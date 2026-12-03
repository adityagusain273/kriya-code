import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kriya_code/core/di.dart';
import 'package:kriya_code/monetization/pro_paywall_sheet.dart';
import 'package:kriya_code/servers/server_monitor.dart';
import 'package:kriya_code/servers/server_panel.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestServerMonitor extends ServerMonitor {
  _TestServerMonitor(super.prefs);

  @override
  Future<void> refresh() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ServerMonitor monitor;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    sl.reset();
    monitor = _TestServerMonitor(prefs);
    sl.registerSingleton<ServerMonitor>(monitor);
  });

  tearDown(() {
    monitor.dispose();
    sl.reset();
  });

  testWidgets('ServerPanel Add Dev Server Cancel does not crash during route animation',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: ServerPanel()),
      ),
    );
    await tester.pump();

    await tester.tap(find.byIcon(Icons.add_circle_outline_rounded));
    await tester.pumpAndSettle();

    expect(find.text('Add Dev Server'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(find.text('Add Dev Server'), findsNothing);
    expect(monitor.servers, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('ServerPanel Add Dev Server Add adds server without crashing',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: ServerPanel()),
      ),
    );
    await tester.pump();

    await tester.tap(find.byIcon(Icons.add_circle_outline_rounded));
    await tester.pumpAndSettle();

    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), '3000');
    await tester.enterText(fields.at(1), 'API');
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();

    expect(find.text('Add Dev Server'), findsNothing);
    expect(monitor.servers.any((s) => s.port == 3000 && s.name == 'API'), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('showLicenseInputDialog Cancel does not crash during route animation',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showLicenseInputDialog(context),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.text('Enter License Key'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(find.text('Enter License Key'), findsNothing);
  });
}
