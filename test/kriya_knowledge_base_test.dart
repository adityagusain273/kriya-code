import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kriya_code/ai/kriya_ai_context.dart';
import 'package:kriya_code/ai/kriya_knowledge_base.dart';
import 'package:kriya_code/core/di.dart';
import 'package:kriya_code/editor/tab_manager.dart';
import 'package:kriya_code/settings/settings_store.dart';
import 'package:kriya_code/workspace/fs_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late String rawKnowledgeJson;

  setUpAll(() {
    rawKnowledgeJson = File('assets/ai/knowledge_base.json').readAsStringSync();
  });

  test('KriyaKnowledgeBase retrieves active and cross-language context', () async {
    final kb = KriyaKnowledgeBase.fromMap({});
    kb.loadFromJsonString(rawKnowledgeJson);

    final ctx = await kb.retrieveContext(
      userQuery: 'convert this python script to rust and optimize complexity',
      languageId: 'python',
    );

    expect(ctx.knowledgeContext, contains('Python'));
    expect(ctx.knowledgeContext, contains('Rust'));
    expect(ctx.knowledgeContext, contains('Algorithm'));
  });

  test('KriyaKnowledgeBase triggers debugging playbook on diagnostics', () async {
    final kb = KriyaKnowledgeBase.fromMap({});
    kb.loadFromJsonString(rawKnowledgeJson);

    final ctx = await kb.retrieveContext(
      userQuery: 'why does this crash',
      languageId: 'cpp',
      diagnosticsSummary: ['error: use of undeclared identifier'],
    );

    expect(ctx.knowledgeContext, contains('Debugging'));
    expect(ctx.knowledgeContext, contains('C++'));
    expect(ctx.knowledgeContext, contains('Debug:'));
  });

  test('KriyaKnowledgeBase extracts workspace tree and open tab symbols', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    sl.reset();
    sl.registerSingleton<SettingsStore>(SettingsStore(prefs));

    final tmpDir = await Directory.systemTemp.createTemp('kriya_kb_test_');
    try {
      await File('${tmpDir.path}/main.py').writeAsString('def main():\n    pass\n');
      await File('${tmpDir.path}/utils.py').writeAsString('def helper_fn(x):\n    return x * 2\n');
      final fs = FsService(tmpDir.path);

      final otherTab = EditorTab(
        filePath: '${tmpDir.path}/utils.py',
        content: 'def helper_fn(x):\n    return x * 2\n',
        languageId: 'python',
      );

      final kb = KriyaKnowledgeBase.fromMap({});
      kb.loadFromJsonString(rawKnowledgeJson);

      final ctx = await kb.retrieveContext(
        userQuery: 'use helper_fn from utils',
        languageId: 'python',
        openTabs: [otherTab],
        activeFilePath: '${tmpDir.path}/main.py',
        fsService: fs,
      );

      expect(ctx.workspaceSummary, contains('Workspace Files'));
      expect(ctx.workspaceSummary, contains('main.py'));
      expect(ctx.workspaceSummary, contains('helper_fn()'));
    } finally {
      await tmpDir.delete(recursive: true);
      sl.reset();
    }
  });

  test('KriyaAiContext.buildSystemPrompt includes retrieved DB and adaptive reasoning', () {
    final prompt = KriyaAiContext.buildSystemPrompt(
      filePath: 'app.sql',
      languageId: 'sql',
      workspaceFolder: 'my_app',
      knowledgeContext: '#### Language Reference\n- **SQL**: Use parameterized queries.',
      workspaceSummary: '#### Workspace Files\napp.sql, schema.sql',
      fileContent: 'SELECT * FROM users;',
    );

    expect(prompt, contains('Kriya Code'));
    expect(prompt, contains('Adaptive Reasoning'));
    expect(prompt, contains('Knowledge Database (Retrieved)'));
    expect(prompt, contains('Use parameterized queries'));
    expect(prompt, contains('schema.sql'));
    expect(KriyaAiContext.inferLanguage('query.sql'), 'sql');
    expect(KriyaAiContext.inferLanguage('Main.kt'), 'kotlin');
  });
}
