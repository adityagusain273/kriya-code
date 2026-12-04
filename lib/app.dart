import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import 'core/crash_reporter.dart';
import 'editor/editor_page.dart';
import 'onboarding/onboarding_page.dart';
import 'settings/settings_page.dart';
import 'settings/settings_store.dart';

class BCodeApp extends StatefulWidget {
  final SettingsStore settings;
  final GlobalKey<NavigatorState>? navigatorKey;
  final Duration crashDialogCooldown;
  final Future<String?> Function(GlobalKey boundaryKey)? captureScreenshot;
  final Widget? home;

  const BCodeApp({
    super.key,
    required this.settings,
    this.navigatorKey,
    this.crashDialogCooldown = const Duration(seconds: 5),
    this.captureScreenshot,
    this.home,
  });

  @override
  State<BCodeApp> createState() => _BCodeAppState();
}

class _BCodeAppState extends State<BCodeApp> {
  /// Built once. `ColorScheme.fromSeed` is the Material colour algorithm, and
  /// regenerating both schemes on every settings notification made dragging the
  /// font-size slider stutter.
  static final ThemeData _lightTheme = ThemeData(
    colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF4FC3F7)),
    useMaterial3: true,
    fontFamily: 'Roboto',
  );

  static final ThemeData _darkTheme = ThemeData(
    colorScheme: ColorScheme.fromSeed(
      seedColor: const Color(0xFF4FC3F7),
      brightness: Brightness.dark,
    ),
    useMaterial3: true,
  );

  late final GlobalKey<NavigatorState> _navigatorKey =
      widget.navigatorKey ?? GlobalKey<NavigatorState>();
  final GlobalKey _repaintBoundaryKey = GlobalKey();
  StreamSubscription<CrashEvent>? _crashSub;
  bool _isShowingCrashDialog = false;
  bool _hasShownCrashPopup = false;
  DateTime? _lastCrashDialogAt;

  late ThemeMode _themeMode;
  late bool _onboardingComplete;

  @override
  void initState() {
    super.initState();
    _themeMode = widget.settings.themeMode;
    _onboardingComplete = widget.settings.onboardingComplete;
    widget.settings.addListener(_onSettingsChanged);
    _crashSub = CrashReporter.onError.listen(_onCrashEvent);
  }

  @override
  void didUpdateWidget(covariant BCodeApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.settings, widget.settings)) {
      oldWidget.settings.removeListener(_onSettingsChanged);
      _themeMode = widget.settings.themeMode;
      _onboardingComplete = widget.settings.onboardingComplete;
      widget.settings.addListener(_onSettingsChanged);
    }
  }

  void _onSettingsChanged() {
    if (!mounted) return;
    final nextTheme = widget.settings.themeMode;
    final nextOnboarding = widget.settings.onboardingComplete;
    if (nextTheme == _themeMode && nextOnboarding == _onboardingComplete) return;
    setState(() {
      _themeMode = nextTheme;
      _onboardingComplete = nextOnboarding;
    });
  }

  void _onCrashEvent(CrashEvent event) {
    if (!mounted || _isShowingCrashDialog || _hasShownCrashPopup) return;
    final last = _lastCrashDialogAt;
    if (last != null &&
        DateTime.now().difference(last) < widget.crashDialogCooldown) {
      return;
    }
    _isShowingCrashDialog = true;
    _lastCrashDialogAt = DateTime.now();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_presentCrashDialog(event));
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _presentCrashDialog(CrashEvent event) async {
    String? capturedScreenshotPath;
    var reportBugRequested = false;
    try {
      final navContext = _navigatorKey.currentContext;
      if (!mounted ||
          _hasShownCrashPopup ||
          navContext == null ||
          !navContext.mounted) {
        return;
      }
      _hasShownCrashPopup = true;
      final action =
          await showDialog<({bool reportBug, String? screenshotPath})>(
        context: navContext,
        builder: (ctx) => _CrashPopupDialog(
          event: event,
          onTakeScreenshot: () {
            final capture = widget.captureScreenshot ??
                (key) => CrashReporter.captureScreenshot(key);
            return capture(_repaintBoundaryKey);
          },
        ),
      );
      if (action != null && action.reportBug) {
        reportBugRequested = true;
        capturedScreenshotPath = action.screenshotPath;
      }
    } catch (_) {
    } finally {
      _isShowingCrashDialog = false;
      _lastCrashDialogAt = DateTime.now();
    }

    if (reportBugRequested) {
      final navContext = _navigatorKey.currentContext;
      if (mounted && navContext != null && navContext.mounted) {
        await showBugReportDialog(
          navContext,
          initialMessage:
              'Crash (${event.type}): ${event.summary}\n\n${event.details}',
          initialScreenshots: capturedScreenshotPath != null
              ? [capturedScreenshotPath]
              : const [],
        );
      }
    }
  }

  @override
  void dispose() {
    _crashSub?.cancel();
    widget.settings.removeListener(_onSettingsChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: _navigatorKey,
      restorationScopeId: 'kriya_app',
      title: 'Kriya',
      debugShowCheckedModeBanner: false,
      themeMode: _themeMode,
      theme: _lightTheme,
      darkTheme: _darkTheme,
      builder: (context, child) => RepaintBoundary(
        key: _repaintBoundaryKey,
        child: child ?? const SizedBox.shrink(),
      ),
      home: widget.home ??
          (_onboardingComplete ? const EditorPage() : const OnboardingPage()),
    );
  }
}

class _CrashPopupDialog extends StatefulWidget {
  final CrashEvent event;
  final Future<String?> Function() onTakeScreenshot;

  const _CrashPopupDialog({
    required this.event,
    required this.onTakeScreenshot,
  });

  @override
  State<_CrashPopupDialog> createState() => _CrashPopupDialogState();
}

class _CrashPopupDialogState extends State<_CrashPopupDialog> {
  bool _capturing = false;
  String? _screenshotPath;
  bool _captureFailed = false;

  Future<void> _handleScreenshot() async {
    if (_capturing) return;
    setState(() {
      _capturing = true;
      _captureFailed = false;
    });
    final path = await widget.onTakeScreenshot();
    if (!mounted) return;
    setState(() {
      _capturing = false;
      _screenshotPath = path;
      _captureFailed = path == null;
    });
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger != null && messenger.mounted) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            path != null
                ? 'Screenshot saved: ${path.split(Platform.pathSeparator).last}'
                : 'Could not capture screenshot.',
          ),
          duration: const Duration(seconds: 3),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fileName = _screenshotPath?.split(Platform.pathSeparator).last;
    return AlertDialog(
      icon: Icon(
        Icons.warning_amber_rounded,
        color: theme.colorScheme.error,
        size: 32,
      ),
      title: const Text('Unexpected Error'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Kriya encountered an unexpected error. You can dismiss this to keep working, take a screenshot, or report it as a bug.',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                widget.event.summary,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 11,
                ),
              ),
            ),
            if (fileName != null) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Icon(
                    Icons.check_circle_outline,
                    size: 16,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Screenshot attached: $fileName',
                      style: TextStyle(
                        fontSize: 12,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ),
                ],
              ),
            ] else if (_captureFailed) ...[
              const SizedBox(height: 10),
              Text(
                'Could not capture screenshot.',
                style: TextStyle(
                  fontSize: 12,
                  color: theme.colorScheme.error,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        OutlinedButton.icon(
          onPressed: _capturing ? null : _handleScreenshot,
          icon: const Icon(Icons.screenshot_outlined, size: 16),
          label: Text(_capturing ? 'Capturing…' : 'Take Screenshot'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Dismiss'),
        ),
        FilledButton.icon(
          onPressed: () => Navigator.pop(
            context,
            (reportBug: true, screenshotPath: _screenshotPath),
          ),
          icon: const Icon(Icons.bug_report_outlined, size: 16),
          label: const Text('Report a Bug'),
        ),
      ],
    );
  }
}
