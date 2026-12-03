import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';

enum AdOutcome {
  earnedReward,
  failedGracefully,
  adBlocked,
  offline,
  cancelled,
}

abstract class AdService {
  Future<void> initialize();
  void preloadRewardedAd();
  bool get isAdReady;
  Future<AdOutcome> showRewardedAd({
    required BuildContext context,
    required String runtimeTitle,
  });
  BannerAd? createMediumRectangleAd({
    required void Function() onAdLoaded,
    required void Function(LoadAdError error) onAdFailedToLoad,
  });
}

class AdMobAdService implements AdService {
  // Google's official sample rewarded ad unit ID for Android (safe for debug)
  static const String testRewardedAdUnitId =
      'ca-app-pub-3940256099942544/5224354917';

  // Production AdMob Rewarded Ad Unit ID for B Code
  static const String prodRewardedAdUnitId =
      'ca-app-pub-1244539971368385/2472379302';

  // Google's official sample banner / MREC ad unit ID for Android (safe for debug)
  static const String testBannerAdUnitId =
      'ca-app-pub-3940256099942544/6300978111';

  // Production AdMob Banner Ad Unit ID for B Code
  static const String prodBannerAdUnitId =
      'ca-app-pub-1244539971368385/3664227388';

  final String rewardedAdUnitId;
  final String bannerAdUnitId;
  RewardedAd? _preloadedAd;
  bool _isLoading = false;
  bool _initialized = false;
  Future<void>? _initFuture;

  AdMobAdService({
    String? rewardedAdUnitId,
    String? bannerAdUnitId,
  })  : rewardedAdUnitId = rewardedAdUnitId ??
            const String.fromEnvironment(
              'ADMOB_REWARDED_AD_UNIT_ID',
              defaultValue:
                  kReleaseMode ? prodRewardedAdUnitId : testRewardedAdUnitId,
            ),
        bannerAdUnitId = bannerAdUnitId ??
            const String.fromEnvironment(
              'ADMOB_BANNER_AD_UNIT_ID',
              defaultValue:
                  kReleaseMode ? prodBannerAdUnitId : testBannerAdUnitId,
            );

  @override
  BannerAd? createMediumRectangleAd({
    required void Function() onAdLoaded,
    required void Function(LoadAdError error) onAdFailedToLoad,
  }) {
    if (kIsWeb || (!Platform.isAndroid && !Platform.isIOS)) {
      return null;
    }
    return BannerAd(
      adUnitId: bannerAdUnitId,
      size: AdSize.mediumRectangle,
      request: const AdRequest(),
      listener: BannerAdListener(
        onAdLoaded: (ad) => onAdLoaded(),
        onAdFailedToLoad: (ad, error) {
          debugPrint('AdMob MREC banner load failed: ${error.message} (code ${error.code})');
          ad.dispose();
          onAdFailedToLoad(error);
        },
      ),
    );
  }

  @override
  bool get isAdReady => _preloadedAd != null;

  Future<void> _requestConsentIfNeeded() async {
    try {
      final updateCompleter = Completer<bool>();
      ConsentInformation.instance.requestConsentInfoUpdate(
        ConsentRequestParameters(),
        () {
          if (!updateCompleter.isCompleted) updateCompleter.complete(true);
        },
        (FormError error) {
          debugPrint('UMP consent info update failed: ${error.message}');
          if (!updateCompleter.isCompleted) updateCompleter.complete(false);
        },
      );

      final updated = await updateCompleter.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () {
          debugPrint('UMP consent info update timed out');
          return false;
        },
      );
      if (!updated) return;

      await ConsentForm.loadAndShowConsentFormIfRequired((formError) {
        if (formError != null) {
          debugPrint('UMP consent form error: ${formError.message}');
        }
      }).timeout(
        const Duration(seconds: 30),
        onTimeout: () {
          debugPrint('UMP consent form timed out');
        },
      );
    } catch (e) {
      debugPrint('UMP consent check failed: $e');
    }
  }

  @override
  Future<void> initialize() async {
    if (_initialized) return;
    if (kIsWeb || (!Platform.isAndroid && !Platform.isIOS)) {
      _initialized = true;
      return;
    }
    try {
      await _requestConsentIfNeeded();
      await MobileAds.instance.initialize();
      _initialized = true;
    } catch (e) {
      debugPrint('AdMob initialization error: $e');
    }
  }

  Future<void> _ensureInitialized() => _initFuture ??= initialize();

  @override
  void preloadRewardedAd() {
    if (_preloadedAd != null || _isLoading) return;
    if (kIsWeb || (!Platform.isAndroid && !Platform.isIOS)) return;
    if (!_initialized) {
      unawaited(_ensureInitialized().then((_) {
        if (_initialized) _startPreload();
      }));
      return;
    }
    _startPreload();
  }

  void _startPreload() {
    if (_preloadedAd != null || _isLoading) return;
    _isLoading = true;
    RewardedAd.load(
      adUnitId: rewardedAdUnitId,
      request: const AdRequest(),
      rewardedAdLoadCallback: RewardedAdLoadCallback(
        onAdLoaded: (ad) {
          _preloadedAd = ad;
          _isLoading = false;
        },
        onAdFailedToLoad: (error) {
          _preloadedAd = null;
          _isLoading = false;
          debugPrint('AdMob preload failed: ${error.message} (code ${error.code})');
        },
      ),
    );
  }

  Future<bool> _canReachHostTls(String host) async {
    SecureSocket? socket;
    try {
      socket = await SecureSocket.connect(
        host,
        443,
        timeout: const Duration(seconds: 2),
      );
      return true;
    } catch (_) {
      return false;
    } finally {
      try {
        await socket?.close();
      } catch (_) {}
    }
  }

  Future<AdOutcome> _diagnoseFailure() async {
    if (kIsWeb) return AdOutcome.failedGracefully;
    const adHosts = [
      'googleads.g.doubleclick.net',
      'pagead2.googlesyndication.com',
    ];
    try {
      for (final host in adHosts) {
        final addrs = await InternetAddress.lookup(host)
            .timeout(const Duration(seconds: 2));
        if (addrs.isEmpty ||
            addrs.any(
              (a) => a.isLoopback || a.address == '0.0.0.0' || a.address == '::',
            )) {
          return await _canReachHostTls('github.com')
              ? AdOutcome.adBlocked
              : AdOutcome.offline;
        }
        final tlsOk = await _canReachHostTls(host);
        if (!tlsOk) {
          return await _canReachHostTls('github.com')
              ? AdOutcome.adBlocked
              : AdOutcome.offline;
        }
      }
      return AdOutcome.failedGracefully;
    } catch (_) {
      return await _canReachHostTls('github.com')
          ? AdOutcome.adBlocked
          : AdOutcome.offline;
    }
  }

  @override
  Future<AdOutcome> showRewardedAd({
    required BuildContext context,
    required String runtimeTitle,
  }) async {
    if (kIsWeb || (!Platform.isAndroid && !Platform.isIOS)) {
      return AdOutcome.earnedReward;
    }

    await _ensureInitialized();
    if (!context.mounted) return AdOutcome.cancelled;

    RewardedAd? ad = _preloadedAd;
    if (ad == null) {
      final loadCompleter = Completer<RewardedAd?>();
      var dismissedByTimeout = false;
      var dialogOpen = true;

      unawaited(
        showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (dialogCtx) => AlertDialog(
            contentPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
            content: Row(
              children: [
                const SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Text(
                    'Loading sponsor video…',
                    style: Theme.of(dialogCtx).textTheme.bodyMedium,
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () {
                  dismissedByTimeout = true;
                  if (dialogOpen) {
                    dialogOpen = false;
                    Navigator.of(dialogCtx).pop();
                  }
                  if (!loadCompleter.isCompleted) loadCompleter.complete(null);
                },
                child: const Text('Cancel'),
              ),
            ],
          ),
        ).whenComplete(() => dialogOpen = false),
      );

      RewardedAd.load(
        adUnitId: rewardedAdUnitId,
        request: const AdRequest(),
        rewardedAdLoadCallback: RewardedAdLoadCallback(
          onAdLoaded: (loadedAd) {
            if (!loadCompleter.isCompleted) loadCompleter.complete(loadedAd);
          },
          onAdFailedToLoad: (error) {
            debugPrint('AdMob ad load failed: ${error.message}');
            if (!loadCompleter.isCompleted) loadCompleter.complete(null);
          },
        ),
      );

      final timer = Timer(const Duration(seconds: 6), () {
        if (!loadCompleter.isCompleted) loadCompleter.complete(null);
      });

      ad = await loadCompleter.future;
      timer.cancel();

      if (context.mounted && dialogOpen) {
        dialogOpen = false;
        Navigator.of(context, rootNavigator: true).pop();
      }

      if (dismissedByTimeout) {
        ad?.dispose();
        preloadRewardedAd();
        return AdOutcome.cancelled;
      }
    }

    if (ad == null) {
      final diagnosis = await _diagnoseFailure();
      preloadRewardedAd();
      return diagnosis;
    }

    final resultCompleter = Completer<AdOutcome>();
    var userEarnedReward = false;

    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdDismissedFullScreenContent: (adInstance) {
        adInstance.dispose();
        _preloadedAd = null;
        preloadRewardedAd();
        if (!resultCompleter.isCompleted) {
          resultCompleter.complete(
            userEarnedReward ? AdOutcome.earnedReward : AdOutcome.cancelled,
          );
        }
      },
      onAdFailedToShowFullScreenContent: (adInstance, error) {
        adInstance.dispose();
        _preloadedAd = null;
        preloadRewardedAd();
        if (!resultCompleter.isCompleted) {
          resultCompleter.complete(AdOutcome.failedGracefully);
        }
      },
    );

    ad.show(
      onUserEarnedReward: (adWithoutView, reward) {
        userEarnedReward = true;
      },
    );

    return resultCompleter.future;
  }
}
