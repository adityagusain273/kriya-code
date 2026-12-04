import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../editor/tab_manager.dart';
import '../lsp/symbol_indexer.dart';
import '../workspace/fs_service.dart';
import 'kriya_ai_context.dart';

class RetrievedAiContext {
  final String knowledgeContext;
  final String workspaceSummary;

  const RetrievedAiContext({
    this.knowledgeContext = '',
    this.workspaceSummary = '',
  });
}

class KriyaKnowledgeBase {
  static const String assetPath = 'assets/ai/knowledge_base.json';
  static const int maxKnowledgeChars = 1600;
  static const int maxWorkspaceChars = 1200;

  static final KriyaKnowledgeBase instance = KriyaKnowledgeBase._();

  KriyaKnowledgeBase._();

  KriyaKnowledgeBase.fromMap(Map<String, dynamic> data) : _data = data;

  Map<String, dynamic>? _data;

  Future<void> ensureLoaded() async {
    if (_data != null) return;
    try {
      final raw = await rootBundle.loadString(assetPath);
      loadFromJsonString(raw);
    } catch (_) {
      _data = const {};
    }
  }

  void loadFromJsonString(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) {
      _data = decoded;
    } else {
      _data = const {};
    }
  }

  Future<RetrievedAiContext> retrieveContext({
    required String userQuery,
    String? languageId,
    List<String>? diagnosticsSummary,
    List<EditorTab> openTabs = const [],
    String? activeFilePath,
    FsService? fsService,
  }) async {
    await ensureLoaded();
    final knowledge = _retrieveKnowledge(
      userQuery: userQuery,
      languageId: languageId,
      hasDiagnostics: diagnosticsSummary != null && diagnosticsSummary.isNotEmpty,
    );
    final workspace = await _retrieveWorkspaceContext(
      userQuery: userQuery,
      openTabs: openTabs,
      activeFilePath: activeFilePath,
      fsService: fsService,
    );
    return RetrievedAiContext(
      knowledgeContext: knowledge,
      workspaceSummary: workspace,
    );
  }

  String _retrieveKnowledge({
    required String userQuery,
    String? languageId,
    bool hasDiagnostics = false,
  }) {
    final data = _data;
    if (data == null || data.isEmpty) return '';

    final buf = StringBuffer();
    final queryLower = userQuery.toLowerCase();
    final queryTokens = _tokenize(queryLower);

    final frameworks = data['reasoning_frameworks'];
    if (frameworks is Map<String, dynamic>) {
      final selectedFrameworks = <String>[];
      if (hasDiagnostics) {
        final dbg = frameworks['debugging'];
        if (dbg is Map<String, dynamic> && dbg['guidance'] != null) {
          selectedFrameworks.add('- Debugging: ${dbg['guidance']}');
        }
      }
      for (final entry in frameworks.entries) {
        if (hasDiagnostics && entry.key == 'debugging') continue;
        final val = entry.value;
        if (val is! Map<String, dynamic>) continue;
        final triggers = (val['triggers'] as List?)?.cast<String>() ?? const [];
        if (_matchesAny(queryLower, queryTokens, triggers)) {
          final guidance = val['guidance']?.toString();
          if (guidance != null && guidance.isNotEmpty) {
            selectedFrameworks.add('- ${_capitalize(entry.key)}: $guidance');
          }
        }
      }
      if (selectedFrameworks.isNotEmpty) {
        buf.writeln('#### Reasoning Playbook');
        for (final line in selectedFrameworks.take(2)) {
          buf.writeln(line);
        }
      }
    }

    final languages = data['languages'];
    if (languages is Map<String, dynamic>) {
      final matchedLangs = <String>[];
      final normalizedActive = _normalizeLang(languageId);
      if (normalizedActive != null && languages.containsKey(normalizedActive)) {
        matchedLangs.add(normalizedActive);
      }

      final scored = <MapEntry<String, int>>[];
      for (final entry in languages.entries) {
        if (entry.key == normalizedActive) continue;
        final val = entry.value;
        if (val is! Map<String, dynamic>) continue;
        final keywords = (val['keywords'] as List?)?.cast<String>() ?? const [];
        var score = 0;
        if (queryTokens.contains(entry.key)) score += 3;
        for (final kw in keywords) {
          if (queryTokens.contains(kw.toLowerCase()) ||
              (kw.length > 2 && queryLower.contains(kw.toLowerCase()))) {
            score += 1;
          }
        }
        if (score > 0) {
          scored.add(MapEntry(entry.key, score));
        }
      }
      scored.sort((a, b) => b.value.compareTo(a.value));
      for (final item in scored.take(2)) {
        matchedLangs.add(item.key);
      }

      if (matchedLangs.isNotEmpty) {
        if (buf.isNotEmpty) buf.writeln();
        buf.writeln('#### Language Reference');
        for (final langKey in matchedLangs) {
          final entry = languages[langKey];
          if (entry is! Map<String, dynamic>) continue;
          final name = entry['name'] ?? langKey;
          final runtime = entry['runtime'];
          final idioms = entry['idioms'];
          final pitfalls = entry['pitfalls'];
          final debugHints = entry['debug_hints'];
          buf.writeln('- **$name**${runtime != null ? ' ($runtime)' : ''}:');
          if (idioms != null) buf.writeln('  * Idioms: $idioms');
          if (pitfalls != null) buf.writeln('  * Pitfalls: $pitfalls');
          if ((hasDiagnostics || _looksLikeDebug(queryLower)) && debugHints != null) {
            buf.writeln('  * Debug: $debugHints');
          }
        }
      }
    }

    return _truncate(buf.toString().trim(), maxKnowledgeChars);
  }

  Future<String> _retrieveWorkspaceContext({
    required String userQuery,
    required List<EditorTab> openTabs,
    String? activeFilePath,
    FsService? fsService,
  }) async {
    final buf = StringBuffer();

    if (fsService != null) {
      try {
        final entries = await fsService.list(fsService.rootPath);
        if (entries.isNotEmpty) {
          final treeLines = <String>[];
          for (final entry in entries.take(25)) {
            if (entry.name.startsWith('.') ||
                FsService.ignoredDirectoryNames.contains(entry.name)) {
              continue;
            }
            if (entry.isDirectory) {
              treeLines.add('${entry.name}/');
              try {
                final sub = await fsService.list(entry.path);
                for (final child in sub.take(6)) {
                  if (!child.name.startsWith('.')) {
                    treeLines.add('  ${entry.name}/${child.name}${child.isDirectory ? '/' : ''}');
                  }
                }
              } catch (_) {}
            } else {
              treeLines.add(entry.name);
            }
            if (treeLines.length >= 30) break;
          }
          if (treeLines.isNotEmpty) {
            buf.writeln('#### Workspace Files');
            buf.writeln(treeLines.join(', '));
          }
        }
      } catch (_) {}
    }

    final otherTabs = openTabs
        .where((t) => t.isLoaded && t.filePath != activeFilePath && t.controller.text.trim().isNotEmpty)
        .toList();

    if (otherTabs.isNotEmpty) {
      final queryTokens = _tokenize(userQuery.toLowerCase());
      final symbolLines = <String>[];
      for (final tab in otherTabs.take(5)) {
        final lang = KriyaAiContext.inferLanguage(tab.filePath);
        final symbols = SymbolIndexer.index(tab.controller.text, lang);
        final topSymbols = symbols.take(10).map((s) => s.label).toList();
        final relName = fsService != null
            ? _safeRelative(tab.filePath, fsService.rootPath)
            : tab.name;
        if (topSymbols.isNotEmpty) {
          symbolLines.add('- $relName: ${topSymbols.join(', ')}');
        } else {
          final firstLine = tab.controller.text.trim().split('\n').first.trim();
          final preview = firstLine.length > 80 ? '${firstLine.substring(0, 80)}...' : firstLine;
          symbolLines.add('- $relName: $preview');
        }
        if (queryTokens.contains(tab.name.toLowerCase()) ||
            queryTokens.contains(p.basenameWithoutExtension(tab.name).toLowerCase())) {
          final snippet = _truncate(tab.controller.text.trim(), 400);
          symbolLines.add('  ```$lang\n$snippet\n  ```');
        }
      }
      if (symbolLines.isNotEmpty) {
        if (buf.isNotEmpty) buf.writeln();
        buf.writeln('#### Other Open Tabs (Symbols & Context)');
        for (final line in symbolLines) {
          buf.writeln(line);
        }
      }
    }

    return _truncate(buf.toString().trim(), maxWorkspaceChars);
  }

  static String _safeRelative(String filePath, String rootPath) {
    try {
      return p.relative(filePath, from: rootPath);
    } catch (_) {
      return p.basename(filePath);
    }
  }

  static String? _normalizeLang(String? lang) {
    if (lang == null || lang.isEmpty || lang == 'text') return null;
    final l = lang.toLowerCase();
    if (l == 'c++') return 'cpp';
    if (l == 'py') return 'python';
    if (l == 'js') return 'javascript';
    if (l == 'ts') return 'typescript';
    if (l == 'sh' || l == 'shell') return 'bash';
    return l;
  }

  static Set<String> _tokenize(String text) {
    return RegExp(r'[a-z0-9_+#]+')
        .allMatches(text)
        .map((m) => m.group(0)!)
        .toSet();
  }

  static bool _matchesAny(String queryLower, Set<String> tokens, List<String> triggers) {
    for (final t in triggers) {
      final tl = t.toLowerCase();
      if (tl.contains(' ')) {
        if (queryLower.contains(tl)) return true;
      } else if (tokens.contains(tl) || (tl.length > 3 && queryLower.contains(tl))) {
        return true;
      }
    }
    return false;
  }

  static bool _looksLikeDebug(String queryLower) {
    return queryLower.contains('error') ||
        queryLower.contains('fix') ||
        queryLower.contains('bug') ||
        queryLower.contains('fail') ||
        queryLower.contains('crash');
  }

  static String _capitalize(String s) =>
      s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

  static String _truncate(String text, int maxChars) {
    if (text.length <= maxChars) return text;
    return '${text.substring(0, maxChars)}\n...';
  }
}
