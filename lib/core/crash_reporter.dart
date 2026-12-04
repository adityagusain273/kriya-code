import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

class CrashEvent {
  final String type;
  final String summary;
  final String details;
  final DateTime timestamp;

  const CrashEvent({
    required this.type,
    required this.summary,
    required this.details,
    required this.timestamp,
  });
}

class CrashReporter {
  static File? _logFile;
  static const _maxLogBytes = 100 * 1024;
  static bool _enabled = true;
  static final StreamController<CrashEvent> _errorController =
      StreamController<CrashEvent>.broadcast();
  static CrashEvent? _lastError;

  static Stream<CrashEvent> get onError => _errorController.stream;
  static CrashEvent? get lastError => _lastError;

  static final _sensitivePatterns = [
    // Fine-grained personal access tokens.
    RegExp(r'github_pat_[A-Za-z0-9_]{20,}', caseSensitive: false),
    // Classic OAuth tokens: gho_, ghp_, ghs_, ghu_, ghr_.
    RegExp(r'gh[opsur]_[A-Za-z0-9]{20,}', caseSensitive: false),
    RegExp(r'Bearer\s+[A-Za-z0-9_\-\.]+', caseSensitive: false),
    RegExp(r'Authorization:\s*Bearer\s+[^\s]+', caseSensitive: false),
    RegExp(r'Basic\s+[A-Za-z0-9+/=]{8,}', caseSensitive: false),
    // JWTs: header.payload.signature segments.
    RegExp(r'eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]{5,}'),
    RegExp(r'client_secret=[^\s&]+', caseSensitive: false),
    // Matches both `access_token=xyz` and the JSON form `"access_token":"xyz"`:
    // after the key, the JSON form carries a closing quote before the colon.
    RegExp(r'access_token[=:"]+\s*(?:"[^"]*"|[^\s&"]+)', caseSensitive: false),
    // Cloud-provider API keys. A failed request can put the key in the URI
    // (`?key=AIza...`) or in a header, and this log is emailed to a human.
    RegExp(r'[?&](?:key|api[_-]?key)=[^&\s]+', caseSensitive: false),
    RegExp(r'(?:x-goog-api-key|x-api-key)\s*:\s*[^\s,}]+',
        caseSensitive: false),
    RegExp(r'\bAIza[A-Za-z0-9_\-]{30,}'),
    RegExp(r'\bgsk_[A-Za-z0-9_\-]{20,}'),
    RegExp(r'\bsk-[A-Za-z0-9_\-]{20,}'),
  ];

  static String _redact(String message) {
    var result = message;
    for (final pattern in _sensitivePatterns) {
      result = result.replaceAll(pattern, '[REDACTED]');
    }
    return result;
  }

  /// Redaction used by tests; the crash log is emailed to a human, so these
  /// patterns are security-relevant and exercised directly.
  @visibleForTesting
  static String redactForTesting(String message) => _redact(message);

  static Future<void> init({bool enabled = true}) async {
    _enabled = enabled;
    FlutterError.onError = (details) {
      final msg = _redact('${details.exceptionAsString()}\n${details.stack}');
      _log('FLUTTER ERROR', msg);
      _emit('FLUTTER ERROR', msg);
      if (kDebugMode) FlutterError.presentError(details);
    };

    PlatformDispatcher.instance.onError = (error, stack) {
      final msg = _redact('$error\n$stack');
      _log('PLATFORM ERROR', msg);
      _emit('PLATFORM ERROR', msg);
      return true;
    };
  }

  static Future<void> setCollectionEnabled(bool enabled) async {
    _enabled = enabled;
  }

  static void recordZoneError(Object error, StackTrace stack) {
    final msg = _redact('$error\n$stack');
    _log('ZONE ERROR', msg);
    _emit('ZONE ERROR', msg);
  }

  static void recordRenderError(FlutterErrorDetails details) {
    final msg = _redact('${details.exceptionAsString()}\n${details.stack}');
    final summary = _summarize(msg);
    final prev = _lastError;
    if (prev != null &&
        prev.summary == summary &&
        DateTime.now().difference(prev.timestamp) <
            const Duration(milliseconds: 500)) {
      return;
    }
    _log('RENDER ERROR', msg);
    _emit('RENDER ERROR', msg);
  }

  static String _summarize(String message) {
    for (final line in message.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isNotEmpty) {
        return trimmed.length > 200
            ? '${trimmed.substring(0, 197)}...'
            : trimmed;
      }
    }
    return 'Unexpected error';
  }

  static void _emit(String type, String redactedMessage) {
    final event = CrashEvent(
      type: type,
      summary: _summarize(redactedMessage),
      details: redactedMessage,
      timestamp: DateTime.now(),
    );
    _lastError = event;
    if (!_errorController.isClosed) {
      _errorController.add(event);
    }
  }

  static Future<String?> captureScreenshot(
    GlobalKey boundaryKey, {
    Directory? outputDir,
  }) async {
    try {
      final boundary = boundaryKey.currentContext?.findRenderObject()
          as RenderRepaintBoundary?;
      if (boundary == null) return null;
      final image = await boundary.toImage(pixelRatio: 2.0);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      if (byteData == null) return null;
      final dir = outputDir ?? await _safeTempDir();
      final file = File(
        '${dir.path}/kriya_crash_${DateTime.now().millisecondsSinceEpoch}.png',
      );
      await file.writeAsBytes(byteData.buffer.asUint8List());
      return file.path;
    } catch (_) {
      return null;
    }
  }

  static Future<Directory> _safeTempDir() async {
    try {
      return await getTemporaryDirectory();
    } catch (_) {
      return Directory.systemTemp;
    }
  }

  static Future<void> setUserId(String id) async {}

  static Future<void> setCustomKey(String key, String value) async {}

  static Future<void> log(String message) async {}

  static Future<void> _log(String type, String message) async {
    // The Settings toggle promised to stop crash reports being written; it was
    // a no-op, so the promise only held if nobody checked. Off means nothing is
    // appended from here on, and the log the user already has stays readable.
    if (!_enabled) return;
    try {
      _logFile ??= await _getFile();
      await _rotateIfNeeded(_logFile!);
      final timestamp = DateTime.now().toIso8601String();
      await _logFile!.writeAsString(
        '[$timestamp] $type\n$message\n${'─' * 60}\n',
        mode: FileMode.append,
      );
    } catch (_) {}
  }

  static Future<void> _rotateIfNeeded(File file) async {
    try {
      if (await file.exists()) {
        final size = await file.length();
        if (size > _maxLogBytes) {
          final content = await file.readAsString();
          final keepFrom = content.length - (_maxLogBytes ~/ 2);
          final newContent =
              content.substring(keepFrom.clamp(0, content.length));
          await file.writeAsString(
              '--- LOG ROTATED ($size bytes trimmed) ---\n$newContent');
        }
      }
    } catch (_) {}
  }

  /// Overrides the log location. Tests only: the real path needs
  /// `path_provider`, which has no implementation under `flutter test`.
  @visibleForTesting
  static void useLogFileForTesting(File file) {
    _logFile = file;
  }

  static Future<File> _getFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/crash.log');
  }

  static Future<String> readLog() async {
    try {
      _logFile ??= await _getFile();
      if (await _logFile!.exists()) {
        return await _logFile!.readAsString();
      }
    } catch (_) {}
    return '';
  }

  static Future<void> clearLog() async {
    try {
      _logFile ??= await _getFile();
      if (await _logFile!.exists()) {
        await _logFile!.delete();
      }
      _logFile = null;
    } catch (_) {}
  }

  static Future<Map<String, String>> collectDeviceInfo() async {
    final info = <String, String>{};
    try {
      final deviceInfo = DeviceInfoPlugin();
      if (Platform.isAndroid) {
        final android = await deviceInfo.androidInfo;
        info['device'] = '${android.manufacturer} ${android.model}';
        info['os'] = 'Android ${android.version.release}';
        info['sdk'] = '${android.version.sdkInt}';
        info['brand'] = android.brand;
        info['product'] = android.product;
      } else if (Platform.isIOS) {
        final ios = await deviceInfo.iosInfo;
        info['device'] = '${ios.name} ${ios.model}';
        info['os'] = 'iOS ${ios.systemVersion}';
      }
    } catch (_) {}
    final packageInfo = await PackageInfo.fromPlatform();
    info['app_version'] = '${packageInfo.version}+${packageInfo.buildNumber}';
    info['platform'] = Platform.operatingSystem;
    return info;
  }

  static Future<String> buildBugReport({
    String? userMessage,
    List<String> screenshotNames = const [],
  }) async {
    final buffer = StringBuffer();
    buffer.writeln('=== Kriya Bug Report ===');
    buffer.writeln('Time: ${DateTime.now().toIso8601String()}');
    buffer.writeln();

    if (userMessage != null && userMessage.isNotEmpty) {
      buffer.writeln('User Description: $userMessage');
      buffer.writeln();
    }

    if (screenshotNames.isNotEmpty) {
      buffer.writeln('Screenshots picked by the user (attach to this email):');
      for (final name in screenshotNames) {
        buffer.writeln('- $name');
      }
      buffer.writeln();
    }

    buffer.writeln('--- Device Info ---');
    final deviceInfo = await collectDeviceInfo();
    for (final entry in deviceInfo.entries) {
      buffer.writeln('${entry.key}: ${entry.value}');
    }
    buffer.writeln();

    final log = await readLog();
    if (log.isNotEmpty) {
      buffer.writeln('--- Crash Log (last 4KB) ---');
      final start = log.length > 4096 ? log.length - 4096 : 0;
      buffer.writeln(log.substring(start));
    }

    return buffer.toString();
  }

  static Future<void> submitBugReport({
    String? userMessage,
    List<String> screenshotNames = const [],
  }) async {
    final reportBody = await buildBugReport(
      userMessage: userMessage,
      screenshotNames: screenshotNames,
    );

    final Uri emailLaunchUri = Uri(
      scheme: 'mailto',
      path: 'adityagusain273@gmail.com',
      query:
          'subject=Kriya Bug Report / Feedback&body=${Uri.encodeComponent(reportBody)}\n\n(Please attach any screenshots here if applicable)',
    );

    try {
      await launchUrl(emailLaunchUri);
    } catch (e) {
      _log('EMAIL ERROR', 'Could not launch email client: $e');
    }
  }
}
