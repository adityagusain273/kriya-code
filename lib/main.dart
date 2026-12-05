import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_app/flutter_secure_app.dart';
import 'package:http/http.dart' as http;

import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'core/constants.dart';
import 'core/crash_reporter.dart';
import 'core/di.dart';
import 'core/pinned_http.dart';
import 'core/security/app_integrity.dart';
import 'core/security/obfuscated_strings.dart';
import 'core/tejas_telemetry_service.dart';
import 'core/update_service.dart';
import 'editor/draft_journal.dart';
import 'editor/highlighting/async_highlighter.dart';
import 'editor/highlighting/highlight_engine.dart';
import 'editor/highlighting/highlight_service.dart';
import 'editor/highlighting/packs/bash_pack.dart' deferred as bash_pack;
import 'editor/highlighting/packs/css_pack.dart' deferred as css_pack;
import 'editor/highlighting/packs/c_pack.dart' deferred as c_pack;
import 'editor/highlighting/packs/cpp_pack.dart' deferred as cpp_pack;
import 'editor/highlighting/packs/go_pack.dart' deferred as go_pack;
import 'editor/highlighting/packs/html_pack.dart' deferred as html_pack;
import 'editor/highlighting/packs/java_pack.dart' deferred as java_pack;
import 'editor/highlighting/packs/javascript_pack.dart'
    deferred as javascript_pack;
import 'editor/highlighting/packs/json_pack.dart' deferred as json_pack;
import 'editor/highlighting/packs/kotlin_pack.dart' deferred as kotlin_pack;
import 'editor/highlighting/packs/markdown_pack.dart' deferred as markdown_pack;
import 'editor/highlighting/packs/python_pack.dart' deferred as python_pack;
import 'editor/highlighting/packs/ruby_pack.dart' deferred as ruby_pack;
import 'editor/highlighting/packs/rust_pack.dart' deferred as rust_pack;
import 'editor/highlighting/packs/typescript_pack.dart'
    deferred as typescript_pack;
import 'editor/tab_manager.dart';
import 'terminal/terminal_widget.dart';
import 'execution/local/local_runner.dart';
import 'execution/runtime_download_service.dart';
import 'execution/runner_service.dart';
import 'github/api_client.dart';
import 'github/auth/device_flow_auth.dart';
import 'github/auth/token_store.dart';
import 'github/git_service.dart';
import 'monetization/ad_service.dart';
import 'monetization/entitlement_service.dart';
import 'monetization/license_status_service.dart';
import 'plugins/builtin/builtin_extensions.dart';
import 'plugins/host/extension_install_store.dart';
import 'plugins/host/extension_registry.dart';
import 'plugins/host/language_registry.dart';
import 'plugins/packages/extension_installer.dart';
import 'plugins/packages/extension_loader.dart';
import 'plugins/packages/extension_source.dart';
import 'servers/server_monitor.dart';
import 'settings/settings_page.dart';
import 'settings/settings_store.dart';
import 'workspace/explorer_prefs.dart';
import 'workspace/fs_root.dart';
import 'splash/kriya_splash_screen.dart';
import 'workspace/workspace_service.dart';
import 'workspace/fs_service.dart';
import 'ai/ai_service.dart';

Future<void> main() async {
  runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();
    ErrorWidget.builder = (details) {
      CrashReporter.recordRenderError(details);
      return _RenderFailureScreen(details: details);
    };

    runApp(
      KriyaSplashScreen(
        onBootstrap: () async {
          if (AppIntegrity.isEnforceable) {
            try {
              final report = await AppIntegrity.check();
              if (report.isRepackaged) {
                CrashReporter.recordZoneError(
                  'App integrity: this build is signed by ${report.signers.join(', ')}, '
                  'which this release does not expect. ${report.reason ?? ''}',
                  StackTrace.current,
                );
                runApp(RepackagedApp(report: report));
                return;
              }
            } catch (error, stack) {
              CrashReporter.recordZoneError(error, stack);
            }
          }

          try {
            await _initCrashReporterAndRasp().timeout(const Duration(seconds: 10));
          } catch (error, stack) {
            CrashReporter.recordZoneError(error, stack);
          }

          await _bootstrap();
        },
        builder: (context) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            unawaited(_finishBootstrap().catchError((Object error) {
              CrashReporter.recordZoneError(error, StackTrace.current);
            }));
          });
          return const RootWidget();
        },
        onErrorBuilder: (context, error) {
          CrashReporter.recordZoneError(error, StackTrace.current);
          return _BootstrapFailureApp(error: error);
        },
      ),
    );
  }, (error, stack) {
    CrashReporter.recordZoneError(error, stack);
  });
}

class _BootstrapFailureApp extends StatelessWidget {
  final String error;

  const _BootstrapFailureApp({required this.error});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF4FC3F7)),
        useMaterial3: true,
      ),
      home: Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline, size: 48),
                const SizedBox(height: 16),
                const Text(
                  'Kriya could not start',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                const Text(
                  'This is usually a missing build flag. Full details are in the '
                  'crash log (Settings → report a bug).',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                SelectableText(
                  error,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RenderFailureScreen extends StatelessWidget {
  final FlutterErrorDetails? details;

  const _RenderFailureScreen({this.details});

  @override
  Widget build(BuildContext context) {
    final hasNavigator = Navigator.maybeOf(context) != null;
    final summary = details?.exceptionAsString();
    return Directionality(
      textDirection: TextDirection.ltr,
      child: ColoredBox(
        color: const Color(0xFF1A1C1E),
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline, color: Color(0xFFE0E0E0), size: 40),
                const SizedBox(height: 12),
                const Text(
                  'This screen failed to draw.\n'
                  'Reopen Kriya. If it repeats, the details are in the crash log.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Color(0xFFE0E0E0), fontSize: 14),
                ),
                if (summary != null && summary.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(
                    summary,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Color(0xFF9E9E9E),
                      fontFamily: 'monospace',
                      fontSize: 11,
                    ),
                  ),
                ],
                if (hasNavigator) ...[
                  const SizedBox(height: 16),
                  GestureDetector(
                    onTap: () {
                      showBugReportDialog(
                        context,
                        initialMessage: summary != null
                            ? 'Render error: $summary'
                            : 'Screen failed to draw',
                      );
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF4FC3F7),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Text(
                        'Report a Bug',
                        style: TextStyle(
                          color: Color(0xFF001E2B),
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> _initCrashReporterAndRasp() async {
  final crashEnabled = await _initCrashReporter();
  await CrashReporter.init(enabled: crashEnabled);
  TejasTelemetryService.attachToCrashReporter(enabled: crashEnabled);

  // RASP does signature, jailbreak, debugger and hooking checks. Nothing in the
  // app acts on the result, and it used to sit on the critical path before the
  // first frame; the finding only needs to reach the crash log.
  unawaited(_initRasp().catchError((Object error) {
    CrashReporter.recordZoneError(error, StackTrace.current);
  }));
}

Future<void> _initRasp() async {
  // Never call exit() from here.
  //
  // The previous implementation killed the process on any detected threat, and
  // two of its checks were guaranteed to fire: `checkOfficialStore` refuses any
  // sideloaded, F-Droid, or adb-installed build, and `checkDeviceIdSpoofing`
  // compares AndroidDeviceInfo.id, which is Build.ID and therefore changes on
  // every OTA. Either one produced an app that silently dies on launch with no
  // UI and no recovery path.
  //
  // A rooted or hooked device is the attacker's win condition, not a reason to
  // brick the device. Record the finding and let the individual feature decide.
  await FlutterSecureApp().init(
    isEnabled: !kDebugMode,
    isProdEnv: !kDebugMode,
    checkJailbreakOrHooking: !kDebugMode,
    checkDebugger: !kDebugMode,
    checkEmulator: false,
    // The only known SHA-256 is the upload key. Play App Signing re-signs the
    // AAB with Google's app-signing certificate, so this check fires on every
    // Play install. Re-enable with the app-signing cert from the Play Console.
    checkAppSignature: false,
    checkOfficialStore: false,
    // The binding token is written to both secure storage and prefs, which do
    // not stay in sync across a reinstall or data restore: this fired on every
    // launch of an ordinary sideloaded build. Nothing acts on the finding, so it
    // only dirtied the crash log.
    checkDeviceBinding: false,
    // Compares Build.ID, which rotates with OS updates. It detects nothing and
    // breaks the app after the first system update.
    checkDeviceIdSpoofing: false,
    // SHA-256 of android/key.jks (the release signing certificate), also used
    // by the CI workflow's signature gate.
    validAndroidSignatures: const [
      '97246D05F97C2BF1C4A839884849487FB0951D21CCFB03FACB1C1D33035251AE',
    ],
    onThreatDetected: (threat) {
      CrashReporter.recordZoneError(
        'RASP threat: ${threat.name}',
        StackTrace.current,
      );
      debugPrint('RASP threat detected: ${threat.name}');
    },
    onException: (error, stack) {
      CrashReporter.recordZoneError(error, stack);
      if (kDebugMode) debugPrint('SecureApp exception: $error\n$stack');
    },
  );
}

Future<bool> _initCrashReporter() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool('crash_reporting_enabled') ?? true;
  } catch (_) {
    return true;
  }
}

class RootWidget extends StatelessWidget {
  const RootWidget({super.key});

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: sl<TabManager>()),
        ChangeNotifierProvider.value(value: sl<RunnerService>()),
      ],
      child: BCodeApp(settings: sl<SettingsStore>()),
    );
  }
}

Future<String> _resolveWorkspaceRoot(
  WorkspaceService workspace,
  Directory docsDir,
) async {
  final privatePath = '${docsDir.path}/projects';
  await Directory(privatePath).create(recursive: true);
  final location = await workspace.resolve(privatePath);
  if (location.needsAllFilesAccess) {
    debugPrint('Shared workspace requested but not granted; using app-private.');
  }
  return location.path;
}

/// Enables the language packs for the languages chosen during onboarding.
///
/// A pack is bundled Dart code, not a download, so making the user install it by
/// hand only produced an error after they had already pressed Run. Installing the
/// *runtime* stays an explicit, on-demand step, the way a desktop editor installs a
/// language pack: the user chooses, and a new version arrives without an app
/// release.
Future<void> _prepareLanguagePacks() async {
  try {
    final store = sl<ExtensionInstallStore>();
    for (final language in sl<SettingsStore>().primaryLanguages) {
      store.install('bcode.lang.$language');
    }
  } catch (e) {
    debugPrint('Language pack setup failed: $e');
  }
}

Future<({int totalRamMb, bool isLowRam})> _queryDeviceMemory() async {
  try {
    final channel = MethodChannel(SecurityStrings.integrityChannel);
    final map = await channel
        .invokeMapMethod<Object?, Object?>(SecurityStrings.methodDeviceMemory)
        .timeout(const Duration(seconds: 2));
    if (map != null) {
      final totalRamMb = (map['totalRamMb'] as num?)?.toInt() ?? 0;
      final isLowRam = map['isLowRam'] == true;
      return (totalRamMb: totalRamMb, isLowRam: isLowRam);
    }
  } catch (_) {}
  return (totalRamMb: 0, isLowRam: false);
}

Future<void> _bootstrap() async {
  final (prefs, docsDir, docsSupportDir, mem) = await (
    SharedPreferences.getInstance(),
    getApplicationDocumentsDirectory(),
    getApplicationSupportDirectory(),
    _queryDeviceMemory(),
  ).wait;

  final workspaceService = WorkspaceService(prefs);
  sl.registerSingleton<WorkspaceService>(workspaceService);
  final rootPath = await _resolveWorkspaceRoot(workspaceService, docsDir);
  await Directory(rootPath).create(recursive: true);
  sl.registerSingleton(FsRoot(rootPath));
  final fsService = FsService(rootPath);
  sl.registerSingleton<FsService>(fsService);
  // Register initial root path with exec sandbox
  await setSandboxPaths([rootPath]);

  if (const bool.fromEnvironment('BCODE_EXEC_SELFTEST')) {
    unawaited(_execSelfTest(rootPath));
  }

  final settingsStore = SettingsStore(prefs);
  sl.registerSingleton<SettingsStore>(settingsStore);
  sl.registerSingleton<ExplorerPrefs>(ExplorerPrefs(prefs));
  sl.registerSingleton<ExtensionInstallStore>(ExtensionInstallStore(prefs));

  sl.registerLazy<ExtensionInstaller>(
    () => ExtensionInstaller(rootDir: '${docsSupportDir.path}/extensions'),
  );
  sl.registerLazy<ExtensionSourceService>(
    () => ExtensionSourceService(prefs: prefs),
  );
  final localRunner = LocalRunner();
  sl.registerSingleton<LocalRunner>(localRunner);
  // Native executables arrive over this channel, so it pins TLS exactly like
  // the GitHub traffic. A runtime .deb can far exceed the default body cap.
  sl.registerLazy<RuntimeDownloadService>(
    () => RuntimeDownloadService(
      client: PinnedHttpClient.create(maxBytes: 512 * 1024 * 1024),
      prefs: prefs,
      extractor: localRunner.extractRuntime,
      runtimesRootResolver: () async =>
          await localRunner.runtimeRoot() ??
          '${docsSupportDir.path}/runtimes',
    ),
  );
  unawaited(_prepareLanguagePacks());

  sl.registerSingleton<TokenStore>(TokenStore());

  final clientId = AppConstants.githubClientId.isEmpty
      // Debug builds start without a real OAuth app so that a plain
      // `flutter run` or adb install gives you a working editor. GitHub sign-in
      // reports that it is unavailable instead of failing a network request
      // against an unknown app.
      ? (kReleaseMode
          ? throw StateError(
              'GITHUB_CLIENT_ID is not set. Build with '
              '--dart-define=GITHUB_CLIENT_ID=<your GitHub OAuth App client id>.',
            )
          : AppConstants.unconfiguredClientId)
      : AppConstants.githubClientId;

  // Both the OAuth exchange and the API share one pinned client, created lazily.
  http.Client? sharedGithubHttp;
  http.Client getGithubHttp() => sharedGithubHttp ??= PinnedHttpClient.create();
  sl.registerLazy<DeviceFlowAuth>(
    () => DeviceFlowAuth(clientId: clientId, client: getGithubHttp()),
  );
  sl.registerLazy<GitHubApiClient>(
    () => GitHubApiClient(client: getGithubHttp()),
  );

  sl.registerLazy<GitService>(() => GitService());
  sl.registerLazy<GitIdentityProvider>(() => GitIdentityProvider());
  sl.registerSingleton<RunnerService>(
    RunnerService(local: localRunner),
  );

  final registry = ExtensionRegistry();
  sl.registerSingleton<ExtensionRegistry>(registry);
  sl.registerSingleton<LanguageRegistry>(registry.languageRegistry);

  final engine = HighlightEngine()
    ..registerDeferred('python', () async {
      await python_pack.loadLibrary();
      return python_pack.PythonPack();
    }, fileExtensions: const ['py', 'pyw'])
    ..registerDeferred('java', () async {
      await java_pack.loadLibrary();
      return java_pack.JavaPack();
    }, fileExtensions: const ['java'])
    ..registerDeferred('c', () async {
      await c_pack.loadLibrary();
      return c_pack.CPack();
    }, fileExtensions: const ['c', 'h'])
    ..registerDeferred('cpp', () async {
      await cpp_pack.loadLibrary();
      return cpp_pack.CppPack();
    }, fileExtensions: const ['cpp', 'cc', 'cxx', 'hpp', 'hh'])
    ..registerDeferred('javascript', () async {
      await javascript_pack.loadLibrary();
      return javascript_pack.JavascriptPack();
    }, fileExtensions: const ['js', 'mjs', 'cjs'])
    ..registerDeferred('typescript', () async {
      await typescript_pack.loadLibrary();
      return typescript_pack.TypeScriptPack();
    }, fileExtensions: const ['ts', 'tsx'])
    ..registerDeferred('html', () async {
      await html_pack.loadLibrary();
      return html_pack.HtmlPack();
    }, fileExtensions: const ['html', 'htm'])
    ..registerDeferred('css', () async {
      await css_pack.loadLibrary();
      return css_pack.CssPack();
    }, fileExtensions: const ['css'])
    ..registerDeferred('json', () async {
      await json_pack.loadLibrary();
      return json_pack.JsonPack();
    }, fileExtensions: const ['json'])
    ..registerDeferred('markdown', () async {
      await markdown_pack.loadLibrary();
      return markdown_pack.MarkdownPack();
    }, fileExtensions: const ['md', 'mkdown', 'mkd'])
    ..registerDeferred('ruby', () async {
      await ruby_pack.loadLibrary();
      return ruby_pack.RubyPack();
    }, fileExtensions: const ['rb', 'rake', 'gemspec'])
    ..registerDeferred('go', () async {
      await go_pack.loadLibrary();
      return go_pack.GoPack();
    }, fileExtensions: const ['go'])
    ..registerDeferred('rust', () async {
      await rust_pack.loadLibrary();
      return rust_pack.RustPack();
    }, fileExtensions: const ['rs'])
    ..registerDeferred('kotlin', () async {
      await kotlin_pack.loadLibrary();
      return kotlin_pack.KotlinPack();
    }, fileExtensions: const ['kt', 'kts'])
    ..registerDeferred('bash', () async {
      await bash_pack.loadLibrary();
      return bash_pack.BashPack();
    }, fileExtensions: const ['sh', 'bash', 'zsh']);
  final extensionLoader = ExtensionLoader(engine: engine);
  sl.registerSingleton<ExtensionLoader>(extensionLoader);
  sl.registerSingleton<HighlightEngine>(engine);

  sl.registerSingleton<HighlightService>(
    HighlightService(registry: registry.languageRegistry, engine: engine),
  );
  final tabManager = TabManager(
    fs: sl<FsService>(),
    highlight: sl<HighlightService>(),
    engine: engine,
    draftJournal: DraftJournal('${docsSupportDir.path}/drafts'),
  );
  final isLowRamDevice =
      mem.isLowRam || (mem.totalRamMb > 0 && mem.totalRamMb <= 2048);
  if (isLowRamDevice) {
    tabManager.configureMemoryBudget(
      maxLoadedTabs: 2,
      maxEditableBytes: 2 * 1024 * 1024,
    );
    AsyncHighlighter.instance.configureMemoryBudget(cacheLimit: 3);
    TerminalWidget.configureMaxLines(2000);
  } else {
    TerminalWidget.configureMaxLines(5000);
  }
  sl.registerSingleton<TabManager>(tabManager);
  sl<TabManager>().attachSettings(settingsStore);

  sl.registerLazy<LicenseStatusService>(() => LicenseStatusService());
  final entitlementService = LocalEntitlementService(prefs);
  await entitlementService.restore();
  sl.registerSingleton<EntitlementService>(entitlementService);

  sl.registerLazy<AiService>(() => AiService(prefs: prefs));
  sl.registerLazy<AdService>(() => AdMobAdService());
  sl.registerLazy<ServerMonitor>(() => ServerMonitor(prefs));
}

/// Startup work the first frame does not need.
///
/// The installed-extension scan walks the extensions directory and parses every
/// manifest. It is not on the path to drawing the editor, so it runs after
/// the first frame instead of before `runApp`.
///
/// The language registry is deliberately not rebuilt here: consumers captured
/// it at construction, so `loadAll` fills the instance they already hold.
Future<void> _finishBootstrap() async {
  try {
    await sl<ExtensionSourceService>().seedDefaults();
  } catch (e) {
    debugPrint('Extension sources: could not seed defaults: $e');
  }

  try {
    await sl<ExtensionRegistry>().loadAll(builtinExtensions);
  } catch (error, stack) {
    CrashReporter.recordZoneError(error, stack);
  }

  try {
    sl<ExtensionLoader>().activate(await sl<ExtensionInstaller>().installed());
  } catch (e) {
    debugPrint('Extension loading failed: $e');
  }

  unawaited(const UpdateService().checkForUpdates().catchError((_) => null));
}

Future<void> _execSelfTest(String workspaceRoot) async {
  const marker = 'BCODE_EXEC_SELFTEST';

  final probeDir = const String.fromEnvironment('BCODE_PROBE_DIR');
  if (probeDir.isNotEmpty) {
    for (final probe in const ['probe_static', 'probe_dyn']) {
      final path = '$probeDir/$probe';
      await _probe(marker, 'direct $probe', [path]);
      await _probe(marker, 'linker $probe', ['/system/bin/linker64', path]);
    }
    // Exercise the real ExecPlugin path (argv validation, sandbox check, the
    // linker launch and LD_LIBRARY_PATH) instead of Process.run directly.
    try {
      const execChannel = MethodChannel(AppConstants.execChannel);
      final r = await execChannel.invokeMapMethod<Object?, Object?>('exec', {
        'argv': ['$probeDir/probe_dyn'],
        'cwd': probeDir,
        'env': <String, String>{},
      });
      debugPrint(
        '$marker ExecPlugin exec exit=${r?['exitCode']} out=${(r?['stdout'] ?? '').toString().trim()}',
      );
    } catch (e) {
      debugPrint('$marker ExecPlugin exec THREW $e');
    }

    final libProbe = '$probeDir/libtest/probe2lib';
    await _probe(
      marker,
      'linker + private lib, no LD_LIBRARY_PATH',
      ['/system/bin/linker64', libProbe],
    );
    await _probe(
      marker,
      'linker + private lib, LD_LIBRARY_PATH',
      ['/system/bin/linker64', libProbe],
      environment: {'LD_LIBRARY_PATH': '$probeDir/libtest'},
    );
  }

  try {
    final support = await getApplicationSupportDirectory();
    final prefix = '${support.path}/runtimes/cpython';
    final python = '$prefix/bin/python3.14';
    final probe = File('$workspaceRoot/_selftest.py')
      ..writeAsStringSync('print("HELLO_FROM_PYTHON", 6 * 7)\n');
    final result = await Process.run(
      python,
      ['_selftest.py'],
      workingDirectory: workspaceRoot,
      environment: {
        'HOME': workspaceRoot,
        'PATH': '$prefix/bin:/system/bin',
        'LD_LIBRARY_PATH': '$prefix/lib',
        'TMPDIR': workspaceRoot,
      },
    );
    debugPrint('$marker root=$workspaceRoot exit=${result.exitCode} stdout=${result.stdout} stderr=${result.stderr}');
    probe.deleteSync();

    const shared = '/storage/emulated/0/BCode';
    try {
      final dir = Directory(shared);
      dir.createSync(recursive: true);
      final f = File('$shared/_selftest.txt')
        ..writeAsStringSync('shared-volume-ok\n');
      debugPrint('$marker shared_write=${f.readAsStringSync().trim()}');
    } catch (e) {
      debugPrint('$marker shared_throw=$e');
    }
  } catch (e) {
    debugPrint('$marker throw=$e');
  }
}

Future<void> _probe(
  String marker,
  String label,
  List<String> argv, {
  Map<String, String>? environment,
}) async {
  try {
    final r = await Process.run(
      argv.first,
      argv.skip(1).toList(),
      environment: environment,
    );
    debugPrint('$marker $label exit=${r.exitCode} out=${(r.stdout as String).trim()} err=${(r.stderr as String).trim()}');
  } catch (e) {
    debugPrint('$marker $label THREW $e');
  }
}
