import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:kriya_code/core/di.dart';
import 'package:kriya_code/monetization/entitlement_service.dart';
import 'package:kriya_code/monetization/ad_service.dart';
import 'package:kriya_code/monetization/license_service.dart';
import 'package:kriya_code/monetization/pro_paywall_sheet.dart';
import 'package:kriya_code/monetization/runtime_unlock_flow.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/test_license.dart';

void main() {
  tearDown(sl.reset);

  group('LocalEntitlementService', () {
    test('initializes with empty set and locks runtimes by default', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final service = LocalEntitlementService(prefs);

      expect(service.isRuntimeUnlocked('cpython'), isFalse);
      expect(service.isRuntimeUnlocked('clang'), isFalse);

      final entitlements = await service.current();
      expect(entitlements.proTier, isFalse);
      expect(entitlements.unlockedRuntimes, isEmpty);
    });

    test('unlocking a runtime persists across instances', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final service1 = LocalEntitlementService(prefs);

      await service1.unlockRuntime('cpython');
      expect(service1.isRuntimeUnlocked('cpython'), isTrue);
      expect(service1.isRuntimeUnlocked('clang'), isFalse);

      // Verify persistent re-read from SharedPreferences
      final service2 = LocalEntitlementService(prefs);
      expect(service2.isRuntimeUnlocked('cpython'), isTrue);
      expect(service2.isRuntimeUnlocked('clang'), isFalse);
    });

    test('pro tier unlocks all runtimes and extensions automatically', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final service = LocalEntitlementService(prefs);

      expect(service.isRuntimeUnlocked('clang'), isFalse);
      expect(service.isExtensionUnlocked('bcode.lang.rust'), isFalse);
      await service.activateWithLicenseKey(validTestLicense);
      expect(service.isRuntimeUnlocked('clang'), isTrue);
      expect(service.isRuntimeUnlocked('anything'), isTrue);
      expect(service.isExtensionUnlocked('bcode.lang.rust'), isTrue);
      expect(service.isExtensionUnlocked('any_extension'), isTrue);

      final entitlements = await service.current();
      expect(entitlements.proTier, isTrue);
    });

    test('a stored pro flag alone does not unlock paid features', () async {
      SharedPreferences.setMockInitialValues({'bcode_pro_tier': true});
      final prefs = await SharedPreferences.getInstance();
      final service = LocalEntitlementService(prefs);
      await service.restore();

      expect(service.isRuntimeUnlocked('clang'), isFalse);
      expect((await service.current()).proTier, isFalse);
    });

    test('a paid licence survives a restart by re-verifying its signature', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      await LocalEntitlementService(prefs).activateWithLicenseKey(validTestLicense);

      final restarted = LocalEntitlementService(prefs);
      await restarted.restore();
      expect(restarted.isRuntimeUnlocked('clang'), isTrue);
    });

    test('unlocking an extension persists across instances', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final service1 = LocalEntitlementService(prefs);

      expect(service1.isExtensionUnlocked('bcode.lang.kotlin'), isFalse);
      await service1.unlockExtension('bcode.lang.kotlin');
      expect(service1.isExtensionUnlocked('bcode.lang.kotlin'), isTrue);
      expect(service1.isExtensionUnlocked('bcode.lang.rust'), isFalse);

      final service2 = LocalEntitlementService(prefs);
      expect(service2.isExtensionUnlocked('bcode.lang.kotlin'), isTrue);
      expect(service2.isExtensionUnlocked('bcode.lang.rust'), isFalse);
    });

    test(
        '6-month semester pass expires mid-session when effectiveNow passes expiryDate, keeping ad-unlocked items intact',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      var fakeNow = DateTime.fromMillisecondsSinceEpoch(1893455990 * 1000, isUtc: true);
      final service = LocalEntitlementService(
        prefs,
        verifier: _AlwaysValidTestVerifier(),
        clock: () => fakeNow,
      );

      await service.unlockRuntime('cpython');
      await service.unlockExtension('com.example.rust');

      final payload = base64Url
          .encode('pro:BCODE-DEV-LOCAL:1893456000'.codeUnits)
          .replaceAll('=', '');
      final semesterKey =
          'KRIYA.$payload.${base64Url.encode(List.filled(256, 1)).replaceAll('=', '')}';

      final result = await service.activateWithLicenseKey(semesterKey);
      expect(result.isValid, isTrue);
      expect(service.isPro, isTrue);
      expect(service.isRuntimeUnlocked('clang'), isTrue);
      expect(service.isExtensionUnlocked('bcode.lang.java'), isTrue);

      var notified = 0;
      service.addListener(() => notified++);

      fakeNow = DateTime.fromMillisecondsSinceEpoch(1893456005 * 1000, isUtc: true);

      expect(service.isPro, isFalse);
      expect((await service.current()).proTier, isFalse);
      expect(service.isRuntimeUnlocked('clang'), isFalse);
      expect(service.isExtensionUnlocked('bcode.lang.java'), isFalse);
      expect(service.isRuntimeUnlocked('cpython'), isTrue);
      expect(service.isExtensionUnlocked('com.example.rust'), isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(notified, greaterThan(0));
    });
  });

  group('AdMobAdService', () {
    test('uses default sample test ad unit ID when no env override', () {
      final adService = AdMobAdService();
      expect(adService.rewardedAdUnitId, AdMobAdService.testRewardedAdUnitId);
      expect(adService.bannerAdUnitId, AdMobAdService.testBannerAdUnitId);
    });

    test('accepts custom ad unit ID via constructor', () {
      final adService = AdMobAdService(
        rewardedAdUnitId: 'ca-app-pub-custom/123456',
        bannerAdUnitId: 'ca-app-pub-custom/789012',
      );
      expect(adService.rewardedAdUnitId, 'ca-app-pub-custom/123456');
      expect(adService.bannerAdUnitId, 'ca-app-pub-custom/789012');
    });

    test('initialize completes cleanly without crashing or hanging', () async {
      final adService = AdMobAdService();
      await adService.initialize();
      await adService.initialize();
    });
  });

  group('ProPaywallSheet', () {
    testWidgets('displays features and unlocks Pro with valid license key', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final entitlements = LocalEntitlementService(prefs);
      sl.registerSingleton<EntitlementService>(entitlements);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ProPaywallSheet(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('KRIYA PRO'), findsOneWidget);
      expect(find.text('Pro Semester Pass (₹49 / 6 Months)'), findsOneWidget);
      expect(find.text('Free Forever (Student Guarantee)'), findsOneWidget);
      expect(find.text('⚡ 100% Zero Ads across the entire app'), findsOneWidget);
      expect(find.text('All Languages: C, C++, Python, Java, Web'), findsOneWidget);
      expect(find.text('₹49 / 6 MONTHS'), findsOneWidget);
      expect(find.text('The Semester Pass (~₹8/month)'), findsOneWidget);
      expect(find.text('Scan QR Code & Pay ₹49'), findsOneWidget);
      expect(find.text('Enter License Key'), findsOneWidget);

      await tester.ensureVisible(find.text('Enter License Key'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Enter License Key'));
      await tester.pumpAndSettle();

      expect(find.text('Paste your Pro license key (starts with KRIYA. or BCODE.) to activate offline:'), findsOneWidget);

      // Enter invalid key
      await tester.enterText(find.byType(TextField), 'BCODE.fake.invalid');
      await tester.tap(find.text('Activate'));
      await tester.pumpAndSettle();

      expect(find.text('Invalid or corrupted license key'), findsOneWidget);
      expect(entitlements.isRuntimeUnlocked('cpython'), isFalse);

      // Enter valid key
      await tester.enterText(find.byType(TextField), validTestLicense);
      await tester.tap(find.text('Activate'));
      await tester.pumpAndSettle();

      expect(entitlements.isRuntimeUnlocked('cpython'), isTrue);
    });

    testWidgets('tapping Scan QR Code opens payment sheet and allows entering license',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final entitlements = LocalEntitlementService(prefs);
      sl.registerSingleton<EntitlementService>(entitlements);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ProPaywallSheet(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Scan QR Code & Pay ₹49'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Scan QR Code & Pay ₹49'));
      await tester.pumpAndSettle();

      expect(find.text('Scan & Pay ₹49'), findsOneWidget);
      expect(find.textContaining('Paying on this phone?'), findsOneWidget);
      expect(find.text('Copy UPI ID'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Enter License Key & Unlock Pro'),
        100,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.text('Enter License Key & Unlock Pro'), findsOneWidget);

      await tester.tap(find.text('Enter License Key & Unlock Pro'));
      await tester.pumpAndSettle();

      expect(find.text('Paste your Pro license key (starts with KRIYA. or BCODE.) to activate offline:'), findsOneWidget);
    });

    testWidgets('ProPaywallSheet shows active state and allows resetting to free tier',
        (tester) async {
      SharedPreferences.setMockInitialValues({'bcode_license_key': validTestLicense});
      final prefs = await SharedPreferences.getInstance();
      final entitlements = LocalEntitlementService(prefs);
      await tester.runAsync(entitlements.restore);
      sl.registerSingleton<EntitlementService>(entitlements);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ProPaywallSheet(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(find.text('Kriya Pro Active (Lifetime Pass)'), 100);
      expect(find.text('Kriya Pro Active (Lifetime Pass)'), findsOneWidget);
      expect(find.text('Reset to Free Tier (For Testing)'), findsOneWidget);

      await tester.tap(find.text('Reset to Free Tier (For Testing)'));
      await tester.pumpAndSettle();

      expect(entitlements.isPro, isFalse);
      expect(entitlements.isRuntimeUnlocked(''), isFalse);
    });

    testWidgets('ProPaywallSheet shows Semester Pass active state for 6-month license',
        (tester) async {
      final payload = base64Url.encode('pro:BCODE-DEV-LOCAL:1893456000'.codeUnits).replaceAll('=', '');
      final semesterKey = 'KRIYA.$payload.${base64Url.encode(List.filled(256, 1)).replaceAll('=', '')}';
      SharedPreferences.setMockInitialValues({'bcode_license_key': semesterKey});
      final prefs = await SharedPreferences.getInstance();
      final entitlements = LocalEntitlementService(
        prefs,
        verifier: _AlwaysValidTestVerifier(),
      );
      await tester.runAsync(entitlements.restore);
      sl.registerSingleton<EntitlementService>(entitlements);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ProPaywallSheet(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(find.text('Kriya Pro Active (Semester Pass)'), 100);
      expect(find.text('Kriya Pro Active (Semester Pass)'), findsOneWidget);
    });
  });

  group('LocalEntitlementService secure HMAC storage', () {
    test('rejects tampered shared_prefs unlocks when enforceSecureUnlocks is true', () async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({
        'bcode_unlocked_runtimes': ['cpython', 'clang'],
        'bcode_unlocked_extensions': ['bcode.lang.python'],
      });
      final prefs = await SharedPreferences.getInstance();
      final service = LocalEntitlementService(prefs, enforceSecureUnlocks: true);
      await service.restore();

      expect(service.isRuntimeUnlocked('cpython'), isFalse);
      expect(service.isExtensionUnlocked('bcode.lang.python'), isFalse);
    });

    test('persists HMAC-signed unlocks and rejects tampered signature', () async {
      final secureMem = <String, String>{};
      FlutterSecureStorage.setMockInitialValues(secureMem);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      final service1 = LocalEntitlementService(prefs, enforceSecureUnlocks: true);
      await service1.restore();
      await service1.unlockRuntime('cpython');
      await service1.unlockExtension('com.example.rust');

      final service2 = LocalEntitlementService(prefs, enforceSecureUnlocks: true);
      await service2.restore();
      expect(service2.isRuntimeUnlocked('cpython'), isTrue);
      expect(service2.isExtensionUnlocked('com.example.rust'), isTrue);

      // Tamper with HMAC payload in secure storage.
      const storage = FlutterSecureStorage();
      final stored = await storage.read(key: 'bcode_unlocks_v1');
      expect(stored, isNotNull);
      await storage.write(key: 'bcode_unlocks_v1', value: '${stored}deadbeef');

      final tamperedService = LocalEntitlementService(prefs, enforceSecureUnlocks: true);
      await tamperedService.restore();
      expect(tamperedService.isRuntimeUnlocked('cpython'), isFalse);
      expect(tamperedService.isExtensionUnlocked('com.example.rust'), isFalse);
    });
  });

  group('RewardedAd & Anti-Bypass Gate', () {
    testWidgets('earnedReward permanently unlocks runtime and closes sheet', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final entitlements = LocalEntitlementService(prefs);
      sl.registerSingleton<EntitlementService>(entitlements);
      sl.registerSingleton<AdService>(_FakeAdService([AdOutcome.earnedReward]));

      bool? unlocked;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () async {
                  unlocked = await ensureRuntimeUnlocked(
                    ctx,
                    runtimeId: 'clang',
                    runtimeTitle: 'C / C++',
                  );
                },
                child: const Text('Download'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Download'));
      await tester.pumpAndSettle();

      await tester.tap(find.textContaining('Watch Short Ad & Unlock C / C++'));
      await tester.pumpAndSettle();

      expect(unlocked, isTrue);
      expect(entitlements.isRuntimeUnlocked('clang'), isTrue);
    });

    testWidgets('failedGracefully (online no-fill) allows single download without permanent unlock',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final entitlements = LocalEntitlementService(prefs);
      sl.registerSingleton<EntitlementService>(entitlements);
      sl.registerSingleton<AdService>(_FakeAdService([AdOutcome.failedGracefully]));

      bool? unlocked;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () async {
                  unlocked = await ensureExtensionUnlocked(
                    ctx,
                    extensionId: 'bcode.lang.rust',
                    extensionTitle: 'Rust',
                  );
                },
                child: const Text('Install'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Install'));
      await tester.pumpAndSettle();

      await tester.tap(find.textContaining('Watch Short Ad & Install Rust'));
      await tester.pumpAndSettle();

      expect(unlocked, isTrue);
      expect(entitlements.isExtensionUnlocked('bcode.lang.rust'), isFalse);
    });

    testWidgets('adBlocked shows respectful blocker dialog and Retry unlocks when blocker disabled',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final entitlements = LocalEntitlementService(prefs);
      sl.registerSingleton<EntitlementService>(entitlements);
      sl.registerSingleton<AdService>(
        _FakeAdService([AdOutcome.adBlocked, AdOutcome.earnedReward]),
      );

      bool? unlocked;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () async {
                  unlocked = await ensureRuntimeUnlocked(
                    ctx,
                    runtimeId: 'cpython',
                    runtimeTitle: 'Python',
                  );
                },
                child: const Text('Download'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Download'));
      await tester.pumpAndSettle();

      await tester.tap(find.textContaining('Watch Short Ad & Unlock Python'));
      await tester.pumpAndSettle();

      expect(find.text('Please Disable Your Ad Blocker'), findsOneWidget);
      expect(find.text('Upgrade to Pro'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(entitlements.isRuntimeUnlocked('cpython'), isFalse);

      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();

      expect(unlocked, isTrue);
      expect(entitlements.isRuntimeUnlocked('cpython'), isTrue);
    });

    testWidgets('offline outcome refuses unlock and shows internet required dialog',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final entitlements = LocalEntitlementService(prefs);
      sl.registerSingleton<EntitlementService>(entitlements);
      sl.registerSingleton<AdService>(_FakeAdService([AdOutcome.offline]));

      bool? unlocked;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () async {
                  unlocked = await ensureRuntimeUnlocked(
                    ctx,
                    runtimeId: 'cpython',
                    runtimeTitle: 'Python',
                  );
                },
                child: const Text('Download'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Download'));
      await tester.pumpAndSettle();

      await tester.tap(find.textContaining('Watch Short Ad & Unlock Python'));
      await tester.pumpAndSettle();

      expect(find.text('Internet Connection Required'), findsOneWidget);
      expect(entitlements.isRuntimeUnlocked('cpython'), isFalse);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(unlocked, isNull);
    });

    testWidgets('unlockExtraQuotaWithAd requires earnedReward and denies offline or no-fill',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      sl.registerSingleton<EntitlementService>(LocalEntitlementService(prefs));
      final adService = _FakeAdService([
        AdOutcome.failedGracefully,
        AdOutcome.cancelled,
        AdOutcome.earnedReward,
      ]);
      sl.registerSingleton<AdService>(adService);

      final results = <bool>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () async {
                  results.add(
                    await unlockExtraQuotaWithAd(
                      ctx,
                      rewardTitle: '+1 Cloud Build',
                    ),
                  );
                },
                child: const Text('Earn'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Earn'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Earn'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Earn'));
      await tester.pumpAndSettle();

      expect(results, [false, false, true]);
    });

    testWidgets('ProPaywallSheet shows expiry warning and renew CTA within 14 days',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final now = DateTime.utc(2026, 12, 1);
      final entitlements = LocalEntitlementService(
        prefs,
        verifier: _ExpiringSoonTestVerifier(now.add(const Duration(days: 5))),
        clock: () => now,
      );
      await entitlements.activateWithLicenseKey(validTestLicense);
      sl.registerSingleton<EntitlementService>(entitlements);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ProPaywallSheet(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.textContaining('expires in 5 days'),
        findsOneWidget,
      );
      expect(find.text('Renew Semester Pass (₹49)'), findsOneWidget);
    });
  });
}

class _ExpiringSoonTestVerifier extends LicenseVerifier {
  final DateTime expiry;
  _ExpiringSoonTestVerifier(this.expiry);

  @override
  LicenseValidationResult validate(
    String keyString, {
    String? currentDeviceId,
    int? minClockEpoch,
    DateTime? now,
  }) {
    return LicenseValidationResult(
      isValid: true,
      deviceId: currentDeviceId,
      expiryDate: expiry,
    );
  }
}

class _AlwaysValidTestVerifier extends LicenseVerifier {
  @override
  LicenseValidationResult validate(
    String keyString, {
    String? currentDeviceId,
    int? minClockEpoch,
    DateTime? now,
  }) {
    return LicenseValidationResult(
      isValid: true,
      deviceId: currentDeviceId,
      expiryDate: DateTime.fromMillisecondsSinceEpoch(1893456000 * 1000, isUtc: true),
    );
  }
}

class _FakeAdService implements AdService {
  final List<AdOutcome> _outcomes;
  int _index = 0;

  _FakeAdService(this._outcomes);

  @override
  bool get isAdReady => true;

  @override
  Future<void> initialize() async {}

  @override
  void preloadRewardedAd() {}

  @override
  BannerAd? createMediumRectangleAd({
    required void Function() onAdLoaded,
    required void Function(LoadAdError error) onAdFailedToLoad,
  }) =>
      null;

  @override
  Future<AdOutcome> showRewardedAd({
    required BuildContext context,
    required String runtimeTitle,
  }) async {
    if (_outcomes.isEmpty) return AdOutcome.failedGracefully;
    final i = _index < _outcomes.length ? _index++ : _outcomes.length - 1;
    return _outcomes[i];
  }
}
