import 'package:flutter/material.dart';

import 'editor/editor_page.dart';
import 'onboarding/onboarding_page.dart';
import 'settings/settings_store.dart';

class BCodeApp extends StatefulWidget {
  final SettingsStore settings;

  const BCodeApp({super.key, required this.settings});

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

  late ThemeMode _themeMode;
  late bool _onboardingComplete;

  @override
  void initState() {
    super.initState();
    _themeMode = widget.settings.themeMode;
    _onboardingComplete = widget.settings.onboardingComplete;
    widget.settings.addListener(_onSettingsChanged);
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
    final nextTheme = widget.settings.themeMode;
    final nextOnboarding = widget.settings.onboardingComplete;
    if (nextTheme == _themeMode && nextOnboarding == _onboardingComplete) return;
    setState(() {
      _themeMode = nextTheme;
      _onboardingComplete = nextOnboarding;
    });
  }

  @override
  void dispose() {
    widget.settings.removeListener(_onSettingsChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      restorationScopeId: 'kriya_app',
      title: 'Kriya',
      debugShowCheckedModeBanner: false,
      themeMode: _themeMode,
      theme: _lightTheme,
      darkTheme: _darkTheme,
      home: _onboardingComplete
          ? const EditorPage()
          : const OnboardingPage(),
    );
  }
}
