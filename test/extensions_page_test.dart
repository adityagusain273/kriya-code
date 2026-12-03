import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kriya_code/core/di.dart';
import 'package:kriya_code/plugins/host/extension_install_store.dart';
import 'package:kriya_code/plugins/packages/extension_installer.dart';
import 'package:kriya_code/plugins/packages/extension_manifest.dart';
import 'package:kriya_code/plugins/packages/extension_source.dart';
import 'package:kriya_code/plugins/ui/extensions_page.dart';
import 'package:kriya_code/execution/runtime_download_service.dart';
import 'package:kriya_code/monetization/ad_service.dart';
import 'package:kriya_code/monetization/entitlement_service.dart';
import 'package:kriya_code/monetization/license_service.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/test_license.dart';

class _StubResolver {
  static Future<String> root() async => '/tmp/bcode_ext_test_runtimes';
}

void main() {
  tearDown(sl.reset);

  testWidgets(
      'installing a language extension triggers download and shows error on failure',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    sl.registerSingleton<ExtensionInstallStore>(ExtensionInstallStore(prefs));

    final downloads = RuntimeDownloadService(
      client: _ThrowingClient(),
      prefs: prefs,
      runtimesRootResolver: _StubResolver.root,
      extractor: (_) async => true,
    );
    sl.registerSingleton<RuntimeDownloadService>(downloads);

    await tester
        .pumpWidget(const MaterialApp(home: Scaffold(body: ExtensionsPage())));
    await tester.pump();

    expect(find.byTooltip('Install'), findsWidgets);

    await tester.tap(find.byTooltip('Install').first);
    await tester.pump();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }

    // RuntimeDownloadService.download() catches its own errors and records them
    // on the state object, so the page reports via state rather than by
    // rethrowing. The snackbar therefore comes from the non-installed branch.
    expect(find.textContaining('Download failed'), findsOneWidget);

    // Extension NOT marked installed because download failed
    expect(
        sl<ExtensionInstallStore>().isInstalled('bcode.lang.python'), isFalse);
  });

  testWidgets('non-language extensions install without popup', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    sl.registerSingleton<ExtensionInstallStore>(ExtensionInstallStore(prefs));
    sl.registerSingleton<RuntimeDownloadService>(RuntimeDownloadService(
      client: _ThrowingClient(),
      prefs: prefs,
      runtimesRootResolver: _StubResolver.root,
      extractor: (_) async => true,
    ));

    await tester
        .pumpWidget(const MaterialApp(home: Scaffold(body: ExtensionsPage())));
    await tester.pump();

    await tester.scrollUntilVisible(
      find.text('GitHub'),
      200,
      scrollable: find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.pump();
    final githubCard =
        find.ancestor(of: find.text('GitHub'), matching: find.byType(ListTile));
    await tester.tap(
        find.descendant(of: githubCard, matching: find.byTooltip('Install')));
    await tester.pump();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }

    expect(find.text('Run GitHub offline?'), findsNothing);
    expect(sl<ExtensionInstallStore>().isInstalled('bcode.github'), isTrue);
  });

  testWidgets('installs a community extension from a source', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    sl.registerSingleton<ExtensionInstallStore>(ExtensionInstallStore(prefs));
    sl.registerSingleton<RuntimeDownloadService>(RuntimeDownloadService(
      client: _ThrowingClient(),
      prefs: prefs,
      runtimesRootResolver: _StubResolver.root,
      extractor: (_) async => true,
    ));
    final installer = _FakeInstaller();
    sl.registerSingleton<ExtensionInstaller>(installer);
    sl.registerSingleton<ExtensionSourceService>(_FakeSource(prefs));

    await tester
        .pumpWidget(const MaterialApp(home: Scaffold(body: ExtensionsPage())));
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('Explore'), findsOneWidget);
    expect(find.text('Rust'), findsOneWidget);
    final rustRow =
        find.ancestor(of: find.text('Rust'), matching: find.byType(ListTile));
    await tester
        .tap(find.descendant(of: rustRow, matching: find.byTooltip('Install')));
    await tester.pump();

    expect(find.byType(AlertDialog), findsOneWidget);
    expect(
        find.descendant(
            of: find.byType(AlertDialog),
            matching: find.textContaining('Rust highlighting')),
        findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pump();

    expect(installer.cancelled, isTrue);
    expect(installer.committed, isEmpty);
    expect(find.text('Remove'), findsNothing);

    await tester
        .tap(find.descendant(of: rustRow, matching: find.byTooltip('Install')));
    await tester.pump();
    await tester.tap(find.descendant(
      of: find.byType(AlertDialog),
      matching: find.widgetWithText(FilledButton, 'Install'),
    ));
    await tester.pump();

    expect(installer.committed, hasLength(1));

    await tester.scrollUntilVisible(
      find.text('Installed'),
      300,
      scrollable: find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.pump();
    final installedRow =
        find.ancestor(of: find.text('Rust'), matching: find.byType(ListTile));
    expect(installedRow, findsOneWidget);
    await tester.tap(find.descendant(
        of: installedRow, matching: find.byTooltip('Extension actions')));
    await tester.pumpAndSettle();
    expect(find.text('Remove'), findsOneWidget);
  });

  testWidgets('free user sees mission banner and unlock button on explore extensions', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    sl.registerSingleton<ExtensionInstallStore>(ExtensionInstallStore(prefs));
    sl.registerSingleton<RuntimeDownloadService>(RuntimeDownloadService(
      client: _ThrowingClient(),
      prefs: prefs,
      runtimesRootResolver: _StubResolver.root,
      extractor: (_) async => true,
    ));
    sl.registerSingleton<EntitlementService>(LocalEntitlementService(prefs));
    sl.registerSingleton<AdService>(AdMobAdService());

    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: ExtensionsPage())));
    await tester.pump();

    // Mission banner is visible for free users
    expect(find.text('Advertising helps keep Kriya free 🥺'), findsOneWidget);
    expect(find.text('GO AD FREE'), findsOneWidget);

    // Locked extensions in Explore show Unlock button
    expect(find.text('Unlock'), findsWidgets);
    expect(find.byIcon(Icons.lock_open_rounded), findsWidgets);
  });

  testWidgets('pro user does not see mission banner and explore extensions show install', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    sl.registerSingleton<ExtensionInstallStore>(ExtensionInstallStore(prefs));
    sl.registerSingleton<RuntimeDownloadService>(RuntimeDownloadService(
      client: _ThrowingClient(),
      prefs: prefs,
      runtimesRootResolver: _StubResolver.root,
      extractor: (_) async => true,
    ));
    final entitlements = LocalEntitlementService(prefs);
    // Real plugin channels do not resolve under the test binding's fake clock,
    // so activation must run in a real async zone.
    await tester.runAsync(() => entitlements.activateWithLicenseKey(validTestLicense));
    sl.registerSingleton<EntitlementService>(entitlements);
    sl.registerSingleton<AdService>(AdMobAdService());

    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: ExtensionsPage())));
    await tester.pump();

    // Mission banner is hidden for Pro users
    expect(find.text('Advertising helps keep Kriya free 🥺'), findsNothing);

    // Pro users have all extensions unlocked, so no 'Unlock' buttons
    expect(find.text('Unlock'), findsNothing);
    expect(find.byTooltip('Install'), findsWidgets);
  });

  testWidgets(
      'expired 6-month subscription restores mission banner and unlock buttons while keeping ad-unlocked extensions',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    sl.registerSingleton<ExtensionInstallStore>(ExtensionInstallStore(prefs));
    sl.registerSingleton<RuntimeDownloadService>(RuntimeDownloadService(
      client: _ThrowingClient(),
      prefs: prefs,
      runtimesRootResolver: _StubResolver.root,
      extractor: (_) async => true,
    ));

    var fakeNow =
        DateTime.fromMillisecondsSinceEpoch(1893455990 * 1000, isUtc: true);
    final entitlements = LocalEntitlementService(
      prefs,
      verifier: _ExpiryTestVerifier(),
      clock: () => fakeNow,
    );
    await tester.runAsync(() async {
      await entitlements.unlockExtension('bcode.lang.python');
      final payload = base64Url
          .encode('pro:BCODE-DEV-LOCAL:1893456000'.codeUnits)
          .replaceAll('=', '');
      final semesterKey =
          'KRIYA.$payload.${base64Url.encode(List.filled(256, 1)).replaceAll('=', '')}';
      await entitlements.activateWithLicenseKey(semesterKey);
    });
    sl.registerSingleton<EntitlementService>(entitlements);
    sl.registerSingleton<AdService>(AdMobAdService());

    await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: ExtensionsPage())));
    await tester.pump();

    expect(find.text('Advertising helps keep Kriya free 🥺'), findsNothing);
    expect(find.text('Unlock'), findsNothing);

    fakeNow =
        DateTime.fromMillisecondsSinceEpoch(1893456005 * 1000, isUtc: true);
    expect(entitlements.isPro, isFalse);
    await tester.pumpAndSettle();

    expect(find.text('Advertising helps keep Kriya free 🥺'), findsOneWidget);
    expect(find.text('Unlock'), findsWidgets);

    final pythonTile = find.ancestor(
      of: find.text('Python'),
      matching: find.byType(ListTile),
    );
    expect(
      find.descendant(of: pythonTile, matching: find.byTooltip('Install')),
      findsOneWidget,
    );

    final javaTile = find.ancestor(
      of: find.text('Java'),
      matching: find.byType(ListTile),
    );
    expect(
      find.descendant(of: javaTile, matching: find.text('Unlock')),
      findsOneWidget,
    );
  });
}

class _FakeInstaller extends ExtensionInstaller {
  _FakeInstaller() : super(rootDir: '/tmp/bcode_fake_extensions');

  static const _manifest = ExtensionManifest(
    manifestVersion: 1,
    id: 'com.example.rust',
    name: 'Rust',
    version: '1.0.0',
    description: 'Rust highlighting',
    author: 'Example',
  );

  List<InstalledExtension> _installed = const [];
  bool cancelled = false;
  int staged = 0;
  final List<String> committed = [];

  @override
  Future<List<InstalledExtension>> installed() async => _installed;

  @override
  Future<StagedExtension> stageUrl(String url) async {
    staged++;
    return const StagedExtension(
      manifest: _manifest,
      directory: '/tmp/bcode_fake_extensions/.incoming',
      container: '/tmp/bcode_fake_extensions/.incoming',
      readme: 'Rust for B Code.',
    );
  }

  @override
  Future<InstalledExtension> commit(StagedExtension staged) async {
    cancelled = false;
    final extension = InstalledExtension(
      staged.manifest,
      '/tmp/bcode_fake_extensions/${staged.manifest.id}',
    );
    _installed = [extension];
    committed.add(staged.manifest.id);
    return extension;
  }

  @override
  Future<void> discard(StagedExtension staged) async {
    cancelled = true;
  }

  @override
  Future<void> uninstall(String id) async {
    _installed = const [];
  }
}

class _FakeSource extends ExtensionSourceService {
  _FakeSource(SharedPreferences prefs) : super(prefs: prefs);

  @override
  List<String> get sources => const ['https://example.com/index.json'];

  @override
  Future<ExtensionBrowseResult> browse() async => const ExtensionBrowseResult(
        [
          ExtensionCatalogEntry(
            id: 'com.example.rust',
            name: 'Rust',
            version: '1.0.0',
            description: 'Rust highlighting',
            author: 'Example',
            download: 'https://example.com/rust.bcext',
            homepage: '',
            source: 'https://example.com/index.json',
          ),
        ],
        {},
      );
}

class _ThrowingClient implements http.Client {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('network disabled in test');
}

class _ExpiryTestVerifier extends LicenseVerifier {
  @override
  LicenseValidationResult validate(
    String keyString, {
    String? currentDeviceId,
    int? minClockEpoch,
    DateTime? now,
  }) {
    final expiry =
        DateTime.fromMillisecondsSinceEpoch(1893456000 * 1000, isUtc: true);
    final ref = (now ?? DateTime.now()).toUtc();
    if (ref.isAfter(expiry)) {
      return LicenseValidationResult(
        isValid: false,
        deviceId: currentDeviceId,
        expiryDate: expiry,
        errorMessage: 'expired',
      );
    }
    return LicenseValidationResult(
      isValid: true,
      deviceId: currentDeviceId,
      expiryDate: expiry,
    );
  }
}
