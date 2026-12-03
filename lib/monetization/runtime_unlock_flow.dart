import 'package:flutter/material.dart';

import '../core/di.dart';
import 'ad_service.dart';
import 'entitlement_service.dart';
import 'pro_paywall_sheet.dart';

export 'mission_banner.dart';

enum _GateDialogAction { dismiss, retry, upgrade }

/// Respectful prompt shown when DNS/VPN/host ad blocking interferes with
/// Rewarded Ad loading. Returns `true` if the user chose Retry or upgraded to Pro.
Future<bool> showAdBlockerDetectedDialog(BuildContext context) async {
  final action = await showDialog<_GateDialogAction>(
    context: context,
    barrierDismissible: true,
    builder: (ctx) => AlertDialog(
      icon: const Icon(
        Icons.volunteer_activism_rounded,
        color: Color(0xFF4FC3F7),
        size: 32,
      ),
      title: const Text('Please Disable Your Ad Blocker'),
      content: const Text(
        'Ads help keep Kriya Code free and accessible for students who cannot '
        'afford laptops or paid plans.\n\n'
        'Please pause your ad blocker, VPN filter, or Private DNS for Kriya Code '
        'and tap Retry — or upgrade to Kriya Pro to unlock everything ad-free.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(_GateDialogAction.dismiss),
          child: const Text('Cancel'),
        ),
        OutlinedButton(
          onPressed: () => Navigator.of(ctx).pop(_GateDialogAction.retry),
          child: const Text('Retry'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(_GateDialogAction.upgrade),
          child: const Text('Upgrade to Pro'),
        ),
      ],
    ),
  );

  if (action == _GateDialogAction.retry) return true;
  if (action == _GateDialogAction.upgrade && context.mounted) {
    return showProPaywallSheet(context);
  }
  return false;
}

Future<bool> _showOfflineRequiredDialog(
  BuildContext context,
  String title,
) async {
  final action = await showDialog<_GateDialogAction>(
    context: context,
    barrierDismissible: true,
    builder: (ctx) => AlertDialog(
      icon: const Icon(
        Icons.wifi_off_rounded,
        color: Color(0xFFFFB74D),
        size: 32,
      ),
      title: const Text('Internet Connection Required'),
      content: Text(
        'Connect to Wi-Fi or mobile data to watch a short sponsor video and '
        'unlock $title — or upgrade to Kriya Pro for instant offline access anytime.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(_GateDialogAction.dismiss),
          child: const Text('Cancel'),
        ),
        OutlinedButton(
          onPressed: () => Navigator.of(ctx).pop(_GateDialogAction.retry),
          child: const Text('Retry'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(_GateDialogAction.upgrade),
          child: const Text('Upgrade to Pro'),
        ),
      ],
    ),
  );

  if (action == _GateDialogAction.retry) return true;
  if (action == _GateDialogAction.upgrade && context.mounted) {
    return showProPaywallSheet(context);
  }
  return false;
}

/// Checks if [runtimeId] is unlocked. If not, requires completing a Rewarded Ad
/// (with an explicit ad-blocker / offline check) or Pro upgrade.
Future<bool> ensureRuntimeUnlocked(
  BuildContext context, {
  required String runtimeId,
  required String runtimeTitle,
}) async {
  final entitlements = sl<EntitlementService>();
  if (entitlements.isRuntimeUnlocked(runtimeId)) {
    return true;
  }

  final unlocked = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    isDismissible: false,
    enableDrag: false,
    backgroundColor: Colors.transparent,
    builder: (ctx) => DuolingoAdUnlockSheet(
      runtimeId: runtimeId,
      title: runtimeTitle,
      actionLabel: 'Watch Short Ad & Unlock $runtimeTitle',
    ),
  );

  return unlocked ?? false;
}

/// Checks if [extensionId] is unlocked. If not, requires completing a Rewarded Ad
/// (and if [runtimeId] is provided, unlocks both extension and runtime).
Future<bool> ensureExtensionUnlocked(
  BuildContext context, {
  required String extensionId,
  required String extensionTitle,
  String? runtimeId,
}) async {
  final entitlements = sl<EntitlementService>();
  if (entitlements.isExtensionUnlocked(extensionId)) {
    return true;
  }

  final unlocked = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    isDismissible: false,
    enableDrag: false,
    backgroundColor: Colors.transparent,
    builder: (ctx) => DuolingoAdUnlockSheet(
      extensionId: extensionId,
      runtimeId: runtimeId,
      title: extensionTitle,
      actionLabel: 'Watch Short Ad & Install $extensionTitle',
    ),
  );

  return unlocked ?? false;
}

/// Prompts the user to watch a Rewarded Ad to grant extra daily quota
/// (e.g., +1 Cloud Build or +3 AI Prompts). Returns `true` only on completed
/// reward or Pro upgrade.
Future<bool> unlockExtraQuotaWithAd(
  BuildContext context, {
  required String rewardTitle,
}) async {
  final entitlements =
      sl.isRegistered<EntitlementService>() ? sl<EntitlementService>() : null;
  if (entitlements?.isPro ?? false) return true;
  if (!sl.isRegistered<AdService>()) return false;

  final adService = sl<AdService>();
  while (true) {
    if (!context.mounted) return false;
    final outcome = await adService.showRewardedAd(
      context: context,
      runtimeTitle: rewardTitle,
    );
    if (!context.mounted) return false;

    switch (outcome) {
      case AdOutcome.earnedReward:
        return true;
      case AdOutcome.adBlocked:
        final retryOrPro = await showAdBlockerDetectedDialog(context);
        if (!context.mounted) return false;
        if (entitlements?.isPro ?? false) return true;
        if (!retryOrPro) return false;
      case AdOutcome.offline:
        final retryOrPro = await _showOfflineRequiredDialog(context, rewardTitle);
        if (!context.mounted) return false;
        if (entitlements?.isPro ?? false) return true;
        if (!retryOrPro) return false;
      case AdOutcome.failedGracefully:
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No sponsor video available right now. Try again shortly.'),
          ),
        );
        return false;
      case AdOutcome.cancelled:
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Finish watching the sponsor video to earn $rewardTitle.'),
          ),
        );
        return false;
    }
  }
}

class DuolingoAdUnlockSheet extends StatefulWidget {
  final String? runtimeId;
  final String? extensionId;
  final String title;
  final String? actionLabel;

  const DuolingoAdUnlockSheet({
    super.key,
    this.runtimeId,
    this.extensionId,
    String? runtimeTitle,
    String? title,
    this.actionLabel,
  }) : title = title ?? runtimeTitle ?? '';

  String get runtimeTitle => title;

  @override
  State<DuolingoAdUnlockSheet> createState() => _DuolingoAdUnlockSheetState();
}

class _DuolingoAdUnlockSheetState extends State<DuolingoAdUnlockSheet> {
  bool _busy = false;
  String? _statusMessage;

  @override
  void initState() {
    super.initState();
    if (sl.isRegistered<AdService>()) {
      sl<AdService>().preloadRewardedAd();
    }
  }

  Future<void> _persistEarnedUnlock() async {
    if (!sl.isRegistered<EntitlementService>()) return;
    final entitlements = sl<EntitlementService>();
    if (widget.runtimeId != null) {
      await entitlements.unlockRuntime(widget.runtimeId!);
    }
    if (widget.extensionId != null) {
      await entitlements.unlockExtension(widget.extensionId!);
    }
  }

  Future<void> _handleWatchAd() async {
    if (_busy) return;
    final entitlements =
        sl.isRegistered<EntitlementService>() ? sl<EntitlementService>() : null;
    if (entitlements?.isPro ?? false) {
      Navigator.of(context).pop(true);
      return;
    }
    if (!sl.isRegistered<AdService>()) {
      setState(() => _statusMessage = 'Sponsor video service unavailable.');
      return;
    }

    setState(() {
      _busy = true;
      _statusMessage = null;
    });

    try {
      while (true) {
        if (!mounted) return;
        if (!_busy) {
          setState(() => _busy = true);
        }
        final outcome = await sl<AdService>().showRewardedAd(
          context: context,
          runtimeTitle: widget.title,
        );
        if (!mounted) return;
        setState(() => _busy = false);

        switch (outcome) {
          case AdOutcome.earnedReward:
            await _persistEarnedUnlock();
            if (mounted) Navigator.of(context).pop(true);
            return;
          case AdOutcome.failedGracefully:
            // Verified online & unblocked, but AdMob had no fill for this request.
            // Allow this single download without permanently unlocking the item.
            if (mounted) Navigator.of(context).pop(true);
            return;
          case AdOutcome.adBlocked:
            final retryOrPro = await showAdBlockerDetectedDialog(context);
            if (!mounted) return;
            if (entitlements?.isPro ?? false) {
              Navigator.of(context).pop(true);
              return;
            }
            if (!retryOrPro) {
              setState(
                () => _statusMessage =
                    'Please disable your ad blocker and try again, or Go Ad-Free.',
              );
              return;
            }
          case AdOutcome.offline:
            final retryOrPro =
                await _showOfflineRequiredDialog(context, widget.title);
            if (!mounted) return;
            if (entitlements?.isPro ?? false) {
              Navigator.of(context).pop(true);
              return;
            }
            if (!retryOrPro) {
              setState(
                () => _statusMessage =
                    'Internet connection required to load the sponsor video.',
              );
              return;
            }
          case AdOutcome.cancelled:
            setState(
              () => _statusMessage =
                  'Watch the full sponsor video to unlock ${widget.title}.',
            );
            return;
        }
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _handleGoAdFree() async {
    final boughtPro = await showProPaywallSheet(context);
    if (boughtPro && mounted) {
      Navigator.of(context).pop(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF10141D),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border.all(
          color: const Color(0xFF263342),
          width: 1,
        ),
      ),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      child: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 38,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Row(
              children: [
                IconButton(
                  icon: const Icon(Icons.close_rounded, color: Colors.white70),
                  tooltip: 'Close',
                  onPressed:
                      _busy ? null : () => Navigator.of(context).pop(false),
                ),
                const Expanded(
                  child: Text(
                    'Advertising helps keep Kriya free 🥺',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                    ),
                  ),
                ),
                const SizedBox(width: 48),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: const Color(0xFF18202A),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: const Color(0xFF263342)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: const Color(0xFF4FC3F7).withValues(alpha: 0.14),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.play_circle_filled_rounded,
                      color: Color(0xFF4FC3F7),
                      size: 36,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    'Unlock ${widget.title}',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Watch one short sponsor video to unlock ${widget.title} for future offline runs — or upgrade to Kriya Pro for instant ad-free access.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 13,
                      height: 1.4,
                    ),
                  ),
                  if (_statusMessage != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      _statusMessage!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Color(0xFFFFB74D),
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              icon: _busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.black,
                      ),
                    )
                  : const Icon(Icons.ondemand_video_rounded),
              label: Text(
                widget.actionLabel ?? 'Watch Short Ad & Unlock ${widget.title}',
              ),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
                backgroundColor: const Color(0xFF4FC3F7),
                foregroundColor: Colors.black,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                textStyle: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 14,
                ),
              ),
              onPressed: _busy ? null : _handleWatchAd,
            ),
            const SizedBox(height: 8),
            TextButton(
              style: TextButton.styleFrom(
                minimumSize: const Size.fromHeight(44),
                foregroundColor: const Color(0xFF00E676),
              ),
              onPressed: _busy ? null : _handleGoAdFree,
              child: const Text(
                'GO AD FREE',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1.1,
                  fontSize: 13,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
