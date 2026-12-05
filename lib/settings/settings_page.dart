import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:image_picker/image_picker.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../core/constants.dart';
import '../core/crash_reporter.dart';
import '../core/di.dart';
import '../core/haptics.dart';
import '../core/update_service.dart';
import '../editor/highlighting/syntax_themes.dart';
import '../editor/keyboard_help_page.dart';
import '../execution/termux_runner.dart';
import '../monetization/entitlement_service.dart';
import '../monetization/pro_paywall_sheet.dart';
import '../ai/ai_service.dart';
import '../ai/ui/ai_provider_config_sheet.dart';
import 'settings_store.dart';

bool _customLicensesRegistered = false;

void _registerCustomLicenses() {
  if (_customLicensesRegistered) return;
  _customLicensesRegistered = true;

  LicenseRegistry.addLicense(() async* {
    yield const LicenseEntryWithLineBreaks(
      ['libgit2'],
      'libgit2 is licensed under the GNU General Public License v2 with a Linking Exception (GPLv2 with linking exception).\n\n'
      'As a special exception, the copyright holders of libgit2 grant you permission to link '
      'this library with independent modules to produce an executable, regardless of the license '
      'terms of these independent modules, and to copy and distribute the resulting executable under '
      'terms of your choice, provided that you also meet, for each linked independent module, the '
      'terms and conditions of the license of that module.',
    );
    yield const LicenseEntryWithLineBreaks(
      ['GCC / Termux packages'],
      'GCC and related compiler packages distributed via Termux / Open Source repositories are licensed '
      'under the GNU General Public License v3 (GPLv3) and other Open Source licenses.\n\n'
      'GNU General Public License v3:\n'
      'Everyone is permitted to copy and distribute verbatim copies of this license document, '
      'but changing it is not allowed. Software is distributed under the terms of GPLv3 or other compatible '
      'free/libre open source licenses.',
    );
    yield const LicenseEntryWithLineBreaks(
      ['Python Software Foundation License'],
      'Python Software Foundation License Version 2\n\n'
      '1. This LICENSE AGREEMENT is between the Python Software Foundation ("PSF"), and the Individual or Organization ("Licensee") accessing and otherwise using this software ("Python") in source or binary form and its associated documentation.\n\n'
      '2. Subject to the terms and conditions of this License Agreement, PSF hereby grants Licensee a nonexclusive, royalty-free, world-wide license to reproduce, analyze, test, perform and/or display publicly, prepare derivative works, distribute, and otherwise use Python alone or in any derivative version, provided, however, that PSF\'s License Agreement and PSF\'s notice of copyright, i.e., "Copyright (c) 2001-2026 Python Software Foundation; All Rights Reserved" are retained in Python alone or in any derivative version prepared by Licensee.',
    );
  });
}

class SettingsPage extends StatefulWidget {
  final SettingsStore store;

  const SettingsPage({super.key, required this.store});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late double _fontSize = widget.store.fontSize.toDouble().clamp(8.0, 64.0);
  late int _tabSize = widget.store.tabSize;
  late ThemeMode _themeMode = widget.store.themeMode;
  late bool _autoSave = widget.store.autoSave;
  late int _autoSaveDelay = widget.store.autoSaveDelayMs;
  late String _syntaxThemeId = widget.store.syntaxThemeId;
  late bool _wordWrap = widget.store.wordWrap;
  late bool _showLineNumbers = widget.store.showLineNumbers;
  late bool _showShortcutBar = widget.store.showShortcutBar;
  late String _fontFamily = widget.store.fontFamily;
  bool _termuxInstalled = false;
  bool _termuxAllowed = false;
  bool _termuxChecking = true;
  String _version = '';
  String _packageName = 'com.kriya.editor';

  @override
  void initState() {
    super.initState();
    _registerCustomLicenses();
    _checkTermux();
    _loadVersion();
  }

  Future<void> _loadVersion() async {
    final info = await PackageInfo.fromPlatform();
    if (!mounted) return;
    setState(() {
      _version = '${info.version}+${info.buildNumber}';
      if (info.packageName.isNotEmpty) {
        _packageName = info.packageName;
      }
    });
  }

  Future<void> _checkTermux() async {
    final installed = await TermuxRunner.isInstalled();
    final allowed = installed ? await TermuxRunner.checkAvailability() : false;
    if (mounted) {
      setState(() {
        _termuxInstalled = installed;
        _termuxAllowed = allowed;
        _termuxChecking = false;
      });
    }
  }

  Widget _sectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.only(left: 16, top: 20, bottom: 4),
      child: Text(
        title.toUpperCase(),
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.2,
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Settings'),
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(kTextTabBarHeight),
            child: ValueListenableBuilder<UpdateInfo?>(
              valueListenable: UpdateService.latestUpdate,
              builder: (context, updateInfo, _) {
                final hasUpdate = updateInfo?.hasUpdate == true;
                return TabBar(
                  isScrollable: true,
                  tabAlignment: TabAlignment.start,
                  tabs: [
                    const Tab(text: 'Editor'),
                    const Tab(text: 'Appearance'),
                    const Tab(text: 'Git & runs'),
                    Tab(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text('About'),
                          if (hasUpdate) ...[
                            const SizedBox(width: 6),
                            Semantics(
                              label: 'Update available',
                              child: Container(
                                key: const Key('about_update_dot'),
                                width: 8,
                                height: 8,
                                decoration: const BoxDecoration(
                                  color: Color(0xFFEF4444),
                                  shape: BoxShape.circle,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
        body: TabBarView(
          children: [
            ListView(padding: const EdgeInsets.symmetric(vertical: 8), children: _editorSection()),
            ListView(padding: const EdgeInsets.symmetric(vertical: 8), children: _appearanceSection()),
            ListView(padding: const EdgeInsets.symmetric(vertical: 8), children: _gitSection()),
            ListView(padding: const EdgeInsets.symmetric(vertical: 8), children: _aboutSection()),
          ],
        ),
      ),
    );
  }

  Future<({AiProvider provider, String? maskedKey, String model})> _loadAiSummary() async {
    if (!sl.isRegistered<AiService>()) {
      return (provider: AiProvider.unknown, maskedKey: null, model: '');
    }
    final ai = sl<AiService>();
    final provider = await ai.getProvider();
    if (provider == AiProvider.unknown) {
      return (provider: AiProvider.unknown, maskedKey: null, model: '');
    }
    final masked = await ai.getMaskedKeyForProvider(provider);
    final model = ai.getModelForProvider(provider);
    return (provider: provider, maskedKey: masked, model: model);
  }

  List<Widget> _editorSection() => [
          _sectionHeader('Editor'),
          ListTile(
            title: const Text('Font size'),
            subtitle: Row(
              children: [
                const Icon(Icons.text_fields, size: 14),
                Expanded(
                  child: Slider(
                    min: 8,
                    max: 64,
                    divisions: 56,
                    label: _fontSize.round().toString(),
                    semanticFormatterCallback: (v) => '${v.round()} point font size',
                    value: _fontSize,
                    onChanged: (v) => setState(() => _fontSize = v),
                    onChangeEnd: (v) => widget.store.fontSize = v,
                  ),
                ),
                Text(_fontSize.round().toString(), style: const TextStyle(fontSize: 12)),
              ],
            ),
          ),
          ListTile(
            title: const Text('Font family'),
            trailing: DropdownButton<String>(
              value: _fontFamily,
              underline: const SizedBox(),
              items: const [
                DropdownMenuItem(value: 'monospace', child: Text('System Mono')),
                DropdownMenuItem(value: 'Courier New', child: Text('Courier New')),
                DropdownMenuItem(value: 'Roboto Mono', child: Text('Roboto Mono')),
              ],
              onChanged: (v) {
                if (v == null) return;
                setState(() => _fontFamily = v);
                widget.store.fontFamily = v;
              },
            ),
          ),
          ListTile(
            title: const Text('Tab size'),
            trailing: SegmentedButton<int>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 2, label: Text('2')),
                ButtonSegment(value: 4, label: Text('4')),
                ButtonSegment(value: 8, label: Text('8')),
              ],
              selected: {_tabSize},
              onSelectionChanged: (s) {
                setState(() => _tabSize = s.first);
                widget.store.tabSize = s.first;
              },
            ),
          ),
          SwitchListTile(
            title: const Text('Word wrap'),
            subtitle: const Text('Wrap long lines to fit the screen'),
            value: _wordWrap,
            onChanged: (v) {
              setState(() => _wordWrap = v);
              widget.store.wordWrap = v;
            },
          ),
          SwitchListTile(
            title: const Text('Show line numbers'),
            value: _showLineNumbers,
            onChanged: (v) {
              setState(() => _showLineNumbers = v);
              widget.store.showLineNumbers = v;
            },
          ),
          SwitchListTile(
            title: const Text('Show shortcut bar'),
            subtitle: const Text('Accessory keys for symbols and actions above the keyboard'),
            value: _showShortcutBar,
            onChanged: (v) {
              setState(() => _showShortcutBar = v);
              widget.store.showShortcutBar = v;
            },
          ),

          _sectionHeader('Auto-save'),
          SwitchListTile(
            title: const Text('Auto-save'),
            subtitle: const Text('Save files automatically after changes'),
            value: _autoSave,
            onChanged: (v) {
              setState(() => _autoSave = v);
              widget.store.autoSave = v;
            },
          ),
          if (_autoSave)
            ListTile(
              title: const Text('Auto-save delay'),
              subtitle: Row(
                children: [
                  Expanded(
                    child: Slider(
                      min: 500,
                      max: 5000,
                      divisions: 9,
                      label: '${(_autoSaveDelay / 1000).toStringAsFixed(1)}s',
                      semanticFormatterCallback: (v) =>
                          '${(v / 1000).toStringAsFixed(1)} seconds',
                      value: _autoSaveDelay.toDouble(),
                      onChanged: (v) => setState(() => _autoSaveDelay = v.round()),
                      onChangeEnd: (v) => widget.store.autoSaveDelayMs = v.round(),
                    ),
                  ),
                  Text('${(_autoSaveDelay / 1000).toStringAsFixed(1)}s',
                      style: const TextStyle(fontSize: 12)),
                ],
              ),
            ),

          _sectionHeader('AI Assistant'),
          SwitchListTile(
            secondary: const Icon(Icons.smart_toy_outlined, color: Color(0xFF00E676)),
            title: const Text('AI Assistant'),
            subtitle: const Text('Show AI Assistant button in editor toolbar'),
            value: widget.store.showAiBot,
            onChanged: (v) {
              setState(() {});
              widget.store.showAiBot = v;
            },
          ),
          FutureBuilder<({AiProvider provider, String? maskedKey, String model})>(
            future: _loadAiSummary(),
            builder: (context, snapshot) {
              final data = snapshot.data;
              final hasKey = data != null && data.maskedKey != null && data.maskedKey!.isNotEmpty;
              final provider = data?.provider ?? AiProvider.unknown;
              final model = data?.model ?? '';
              return ListTile(
                leading: const Icon(Icons.key_rounded, color: Color(0xFF00E676)),
                title: const Text('AI Provider, Keys & Models'),
                subtitle: Text(
                  hasKey
                      ? '${provider.displayName}${model.isNotEmpty ? ' • $model' : ''} (${data.maskedKey})'
                      : 'Configure Gemini, Groq, Claude, OpenAI API keys',
                ),
                trailing: hasKey
                    ? Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: const Color(0xFF00E676).withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: const Color(0xFF00E676).withValues(alpha: 0.4),
                          ),
                        ),
                        child: Text(
                          provider.displayName.toUpperCase(),
                          style: const TextStyle(
                            color: Color(0xFF00E676),
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      )
                    : const Icon(Icons.chevron_right),
                onTap: () async {
                  await AiProviderConfigSheet.show(context);
                  if (mounted) setState(() {});
                },
              );
            },
          ),
  ];

  List<Widget> _appearanceSection() => [
          _sectionHeader('Appearance'),
          RadioGroup<ThemeMode>(
            groupValue: _themeMode,
            onChanged: (mode) => _setTheme(mode!),
            child: Column(
              children: [
                RadioListTile<ThemeMode>(
                  title: const Text('System default'),
                  value: ThemeMode.system,
                ),
                RadioListTile<ThemeMode>(
                  title: const Text('Light'),
                  value: ThemeMode.light,
                ),
                RadioListTile<ThemeMode>(
                  title: const Text('Dark'),
                  value: ThemeMode.dark,
                ),
              ],
            ),
          ),

          _sectionHeader('Syntax Theme'),
          RadioGroup<String>(
            groupValue: _syntaxThemeId,
            onChanged: (v) {
              if (v == null) return;
              setState(() => _syntaxThemeId = v);
              widget.store.syntaxThemeId = v;
            },
            child: Column(
              children: SyntaxThemes.all.map((theme) => RadioListTile<String>(
                title: Text(theme.name),
                value: theme.id,
              )).toList(),
            ),
          ),
  ];

  Future<void> _openLegalUrl(String url) async {
    final uri = Uri.parse(url);
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not open $url')),
      );
    }
  }

  List<Widget> _gitSection() => [
          _sectionHeader('Git Identity'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Text(
              'Used as the author on all commits.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          ListTile(
            title: const Text('Name'),
            subtitle: TextFormField(
              initialValue: widget.store.gitName,
              decoration: const InputDecoration(hintText: 'Your Name', isDense: true),
              onChanged: (v) => widget.store.gitName = v,
            ),
          ),
          ListTile(
            title: const Text('Email'),
            subtitle: TextFormField(
              initialValue: widget.store.gitEmail,
              decoration: const InputDecoration(hintText: 'you@example.com', isDense: true),
              keyboardType: TextInputType.emailAddress,
              onChanged: (v) => widget.store.gitEmail = v,
            ),
          ),

          _sectionHeader('Termux Integration'),
          if (_termuxChecking)
            const ListTile(
              leading: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              title: Text('Checking Termux...'),
            )
          else if (_termuxInstalled && _termuxAllowed)
            ListTile(
              leading: const Icon(Icons.check_circle, color: Colors.green),
              title: const Text('Termux connected'),
              subtitle: const Text(
                'Termux RUN_COMMAND permission is granted. Projects are automatically '
                'synchronized to Termux when running compilers and tools.',
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: const Icon(Icons.open_in_new),
                    tooltip: 'Open Termux',
                    onPressed: TermuxRunner.openTermux,
                  ),
                  IconButton(
                    icon: const Icon(Icons.info_outline),
                    tooltip: 'Termux configuration info',
                    onPressed: () => _showTermuxSetupDialog(context),
                  ),
                ],
              ),
            )
          else if (_termuxInstalled && !_termuxAllowed)
            ListTile(
              leading: const Icon(Icons.warning_amber_rounded, color: Colors.orange),
              title: const Text('Permission required'),
              subtitle: const Text(
                'Warning: com.termux.permission.RUN_COMMAND is not granted. '
                'Kriya cannot execute code or commands in Termux without this permission.',
              ),
              trailing: FilledButton.tonal(
                onPressed: () async {
                  await TermuxRunner.checkAvailability();
                  await _checkTermux();
                },
                style: FilledButton.styleFrom(
                  minimumSize: const Size(64, 44),
                ),
                child: const Text('Grant'),
              ),
            )
          else
            ListTile(
              leading: const Icon(Icons.info_outline),
              title: const Text('Termux not installed'),
              subtitle: const Text(
                'Install Termux to compile C/C++, use Node/Python, and access package tools.',
              ),
              trailing: FilledButton.tonal(
                onPressed: () => _showTermuxSetupDialog(context),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(64, 44),
                ),
                child: const Text('Setup'),
              ),
            ),

          _sectionHeader('Workspace'),
          ListTile(
            title: Text('Files live in a private folder on this phone'),
            subtitle: const Text(
              'The workspace is app-private storage, so no storage permission is '
              'needed. Projects are automatically synchronized to Termux cache '
              'when executing with Termux.',
            ),
          ),
  ];

  List<Widget> _aboutSection() => [
          _sectionHeader('About'),
          ListTile(
            title: const Text('Kriya'),
            subtitle: Text(
              'Version ${_version.isEmpty ? '' : _version.split('+').first} · $_packageName',
            ),
          ),
          ValueListenableBuilder<UpdateInfo?>(
            valueListenable: UpdateService.latestUpdate,
            builder: (context, updateInfo, _) {
              final hasUpdate = updateInfo?.hasUpdate == true;
              return ListTile(
                leading: const Icon(Icons.system_update_alt_rounded),
                title: const Text('Check for Updates'),
                subtitle: Text(
                  hasUpdate
                      ? 'Update ${updateInfo!.latestVersion} available — tap to update'
                      : 'Check GitHub for latest release',
                ),
                trailing: hasUpdate
                    ? Semantics(
                        label: 'Update available',
                        child: Container(
                          key: const Key('check_update_dot'),
                          width: 9,
                          height: 9,
                          decoration: const BoxDecoration(
                            color: Color(0xFFEF4444),
                            shape: BoxShape.circle,
                          ),
                        ),
                      )
                    : null,
                onTap: () => const UpdateService().checkAndPrompt(context),
              );
            },
          ),
          ListTile(
            leading: const Icon(Icons.description_outlined),
            title: const Text('Third-Party Licenses'),
            subtitle: const Text('Open source licenses and attributions'),
            onTap: () {
              _registerCustomLicenses();
              showLicensePage(
                context: context,
                applicationName: 'Kriya',
              );
            },
          ),
          ListTile(
            leading: const Icon(Icons.keyboard),
            title: const Text('Keyboard shortcuts'),
            subtitle: const Text('Keys for undo, find, run and more'),
            onTap: () => Navigator.push(context,
                MaterialPageRoute(builder: (_) => const KeyboardHelpPage())),
          ),
          ListTile(
            leading: const Icon(Icons.bug_report_outlined),
            title: const Text('Report a Bug'),
            subtitle: const Text('Send crash logs and device info'),
            onTap: () => showBugReportDialog(context),
          ),
          Builder(
            builder: (ctx) {
              final entitlements = sl.isRegistered<EntitlementService>()
                  ? sl<EntitlementService>()
                  : null;
              final isPro = entitlements?.isPro ?? false;
              final expiry = isPro ? entitlements?.proExpiryDate : null;
              final daysLeft = expiry?.difference(entitlements!.effectiveNow).inDays;
              final subtitleText = !isPro
                  ? '₹49 / 6 Months — Ad-free & all runtimes unlocked'
                  : (daysLeft != null && daysLeft <= 14)
                      ? (daysLeft <= 0
                          ? 'Pro Pass expires today — Tap to renew'
                          : 'Pro Pass expires in $daysLeft day${daysLeft == 1 ? '' : 's'} — Tap to renew')
                      : 'Pro Pass Active ⚡';
              return ListTile(
                leading: const Icon(Icons.bolt_rounded, color: Color(0xFF00E676)),
                title: const Text('Kriya Pro'),
                subtitle: Text(subtitleText),
                trailing: isPro
                    ? Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: const Color(0xFF00E676).withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: const Color(0xFF00E676).withValues(alpha: 0.4),
                          ),
                        ),
                        child: const Text(
                          'ACTIVE',
                          style: TextStyle(
                            color: Color(0xFF00E676),
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      )
                    : null,
                onTap: () async {
                  await showProPaywallSheet(ctx);
                  if (mounted) setState(() {});
                },
              );
            },
          ),
          ListTile(
            leading: const Icon(Icons.favorite_rounded, color: Color(0xFFEF5350)),
            title: const Text('Support Developer'),
            subtitle: const Text('Optional tip via UPI — no features unlocked'),
            onTap: () => _showSupportDevDialog(context),
          ),

          _sectionHeader('Privacy'),
          SwitchListTile(
            title: const Text('Write crash log'),
            subtitle: const Text(
                'Keeps errors in a private file on this device. Nothing is uploaded; '
                'you choose what to send when you report a bug.'),
            value: widget.store.crashReportingEnabled,
            onChanged: (v) {
              setState(() => widget.store.crashReportingEnabled = v);
              CrashReporter.setCollectionEnabled(v);
            },
          ),
          ListTile(
            leading: const Icon(Icons.privacy_tip_outlined),
            title: const Text('Privacy Policy'),
            subtitle: const Text('How Kriya handles data, ads, and GitHub'),
            trailing: const Icon(Icons.open_in_new, size: 18),
            onTap: () => _openLegalUrl(
              'https://adityagusain273.github.io/kriya-code/privacy_policy.html',
            ),
          ),
          ListTile(
            leading: const Icon(Icons.description_outlined),
            title: const Text('Terms of Service & Refund Policy'),
            subtitle: const Text('Usage terms, AI providers, and 7-day Pro refund'),
            trailing: const Icon(Icons.open_in_new, size: 18),
            onTap: () => _openLegalUrl(
              'https://adityagusain273.github.io/kriya-code/terms_of_service.html',
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 24, 16, 16),
            child: Text(
              'Kriya is an independent software application developed for mobile devices. '
              'It is not affiliated with, sponsored by, or endorsed by Microsoft Corporation.',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant.withValues(alpha: 0.7),
                    fontSize: 11,
                  ),
            ),
          ),
          const SizedBox(height: 24),
  ];
  void _setTheme(ThemeMode mode) {
    setState(() => _themeMode = mode);
    widget.store.themeMode = mode;
  }

  Widget _termuxCodeBox(String command) => Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0xFF1E1E1E),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          command,
          style: const TextStyle(
            fontSize: 12,
            fontFamily: 'monospace',
            color: Color(0xFFE6EDF3),
          ),
        ),
      );

  Future<void> _showTermuxSetupDialog(BuildContext context) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) {
        final isDark = Theme.of(ctx).brightness == Brightness.dark;
        final warningColor =
            isDark ? const Color(0xFFFFB74D) : const Color(0xFFBF360C);
        return AlertDialog(
          title: const Text('Termux Setup & Permissions'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '1. Install Termux from F-Droid (recommended)',
                  style: TextStyle(fontSize: 13),
                ),
                const SizedBox(height: 8),
                const Text(
                  '2. Install compilers & runtimes in Termux:',
                  style: TextStyle(fontSize: 13),
                ),
                const SizedBox(height: 4),
                _termuxCodeBox('pkg install python nodejs clang make'),
                const SizedBox(height: 8),
                const Text(
                  '3. Enable external app execution in Termux:',
                  style: TextStyle(fontSize: 13),
                ),
                const SizedBox(height: 4),
                _termuxCodeBox(
                  'echo "allow-external-apps = true" >> ~/.termux/termux.properties',
                ),
                const SizedBox(height: 8),
                const Text(
                  '4. Grant RUN_COMMAND permission when prompted by Kriya.',
                  style: TextStyle(fontSize: 13),
                ),
                const SizedBox(height: 12),
                Text(
                  'Important Warnings & Consequences:\n'
                  '• If RUN_COMMAND permission is revoked, Kriya cannot execute code or commands in Termux.\n'
                  '• If allow-external-apps is not enabled, Termux blocks all execution requests from Kriya.\n'
                  '• Workspace projects are automatically synchronized into Termux cache for multi-file builds.',
                  style: TextStyle(fontSize: 12, color: warningColor),
                ),
              ],
            ),
          ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
          if (_termuxInstalled)
            FilledButton.icon(
              onPressed: () {
                Navigator.pop(ctx);
                TermuxRunner.openTermux();
              },
              icon: const Icon(Icons.open_in_new, size: 16),
              label: const Text('Open Termux'),
            )
          else
            FilledButton(
              onPressed: () {
                Navigator.pop(ctx);
                launchUrl(Uri.parse('https://f-droid.org/en/packages/com.termux/'));
              },
              child: const Text('Get Termux'),
            ),
        ],
      );
      },
    );
  }

  Future<void> _showSupportDevDialog(BuildContext context) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 380),
          decoration: BoxDecoration(
            color: const Color(0xFF161B22),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: const Color(0xFF30363D), width: 1.5),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.6),
                blurRadius: 30,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF0883E).withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: const Color(0xFFF0883E).withValues(alpha: 0.4)),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.emoji_food_beverage_rounded, size: 14, color: Color(0xFFF0883E)),
                            SizedBox(width: 6),
                            Text(
                              'SUPPORT THE DEV',
                              style: TextStyle(
                                color: Color(0xFFF0883E),
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                letterSpacing: 0.8,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.close_rounded, size: 20, color: Colors.white54),
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Buy ${AppConstants.supportDevName} a Chai ☕',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Kriya is free. This tip is voluntary and '
                    'does not unlock any feature.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                  Container(
                    margin: const EdgeInsets.symmetric(vertical: 18),
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(20),
                      boxShadow: [
                        BoxShadow(
                          color: const Color(0xFFF0883E).withValues(alpha: 0.25),
                          blurRadius: 20,
                          spreadRadius: 2,
                        ),
                      ],
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Image.asset(
                        'assets/images/support_qr.png',
                        width: 200,
                        height: 200,
                        fit: BoxFit.contain,
                        semanticLabel: 'Support developer UPI QR code',
                      ),
                    ),
                  ),
                  InkWell(
                    onTap: () async {
                      Haptics.light();
                      await Clipboard.setData(
                        const ClipboardData(text: AppConstants.supportUpiId),
                      );
                      if (ctx.mounted) {
                        ScaffoldMessenger.of(ctx).showSnackBar(
                          const SnackBar(
                            content: Text('UPI ID copied: ${AppConstants.supportUpiId}'),
                            duration: Duration(seconds: 3),
                          ),
                        );
                      }
                    },
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      margin: const EdgeInsets.only(bottom: 12),
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      decoration: BoxDecoration(
                        color: const Color(0xFF21262D),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.white12),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'UPI: ${AppConstants.supportUpiId}',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              fontFamily: 'monospace',
                            ),
                          ),
                          SizedBox(width: 6),
                          Icon(Icons.copy_rounded, size: 14, color: Colors.white54),
                        ],
                      ),
                    ),
                  ),
                  const Text(
                    'Scan with any UPI app to pay',
                    style: TextStyle(
                      color: Colors.white70,
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      'Google Pay',
                      'PhonePe',
                      'Paytm',
                      'Amazon Pay',
                      'BHIM',
                    ].map((app) {
                      return Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: const Color(0xFF21262D),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          app,
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 10,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> showBugReportDialog(
  BuildContext context, {
  String? initialMessage,
  List<String> initialScreenshots = const [],
}) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final result = await showDialog<({String message, List<String> screenshots})>(
    context: context,
    builder: (ctx) => _BugReportDialog(
      initialMessage: initialMessage,
      initialScreenshots: initialScreenshots,
    ),
  );
  if (result == null) return;
  await CrashReporter.submitBugReport(
    userMessage: result.message,
    screenshotNames: result.screenshots,
  );
  if (messenger != null && messenger.mounted) {
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          result.screenshots.isEmpty
              ? 'Opening your email app…'
              : 'Opening your email app — attach the screenshots you picked.',
        ),
        duration: const Duration(seconds: 3),
      ),
    );
  }
}

class _BugReportDialog extends StatefulWidget {
  final String? initialMessage;
  final List<String> initialScreenshots;

  const _BugReportDialog({
    this.initialMessage,
    this.initialScreenshots = const [],
  });

  @override
  State<_BugReportDialog> createState() => _BugReportDialogState();
}

class _BugReportDialogState extends State<_BugReportDialog> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initialMessage ?? '');
  late final List<String> _attachedScreenshots =
      List<String>.from(widget.initialScreenshots);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Report a Bug / Feedback'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Describe what went wrong or send us feedback. Crash logs and device info will be attached automatically.',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _controller,
              maxLines: 4,
              decoration: const InputDecoration(
                hintText: 'What happened?',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'Attachments',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
            ),
            const SizedBox(height: 8),
            if (_attachedScreenshots.isNotEmpty) ...[
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: _attachedScreenshots.map((file) {
                  return Chip(
                    label: Text(file, style: const TextStyle(fontSize: 12)),
                    onDeleted: () {
                      setState(() => _attachedScreenshots.remove(file));
                    },
                    deleteIcon: const Icon(Icons.close, size: 16),
                  );
                }).toList(),
              ),
              const SizedBox(height: 8),
            ],
            OutlinedButton.icon(
              onPressed: () async {
                final picker = ImagePicker();
                final XFile? image =
                    await picker.pickImage(source: ImageSource.gallery);
                if (!mounted || image == null) return;
                setState(() {
                  _attachedScreenshots.add(image.name);
                });
              },
              icon: const Icon(Icons.add_photo_alternate, size: 16),
              label: const Text('Attach Screenshot'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          onPressed: () => Navigator.pop(
            context,
            (
              message: _controller.text,
              screenshots: List<String>.unmodifiable(_attachedScreenshots),
            ),
          ),
          icon: const Icon(Icons.send, size: 16),
          label: const Text('Submit'),
        ),
      ],
    );
  }
}
