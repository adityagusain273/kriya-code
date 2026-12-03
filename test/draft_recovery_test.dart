import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kriya_code/core/di.dart';
import 'package:kriya_code/editor/draft_journal.dart';
import 'package:kriya_code/editor/highlighting/highlight_engine.dart';
import 'package:kriya_code/editor/highlighting/highlight_service.dart';
import 'package:kriya_code/editor/tab_manager.dart';
import 'package:kriya_code/plugins/host/language_registry.dart';
import 'package:kriya_code/settings/settings_store.dart';
import 'package:kriya_code/workspace/fs_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late Directory draftDir;
  late FsService fs;
  late SharedPreferences prefs;

  TabManager makeManager(SettingsStore settings) {
    final engine = HighlightEngine();
    return TabManager(
      fs: fs,
      highlight: HighlightService(registry: LanguageRegistry(), engine: engine),
      engine: engine,
      draftJournal: DraftJournal(draftDir.path),
    )..attachSettings(settings);
  }

  setUp(() async {
    root = Directory.systemTemp.createTempSync('kriya_draft_test_');
    draftDir = Directory.systemTemp.createTempSync('kriya_draft_journal_');
    fs = FsService(root.path);
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    sl.registerSingleton<SettingsStore>(SettingsStore(prefs));
  });

  tearDown(() {
    sl.reset();
    if (root.existsSync()) root.deleteSync(recursive: true);
    if (draftDir.existsSync()) draftDir.deleteSync(recursive: true);
  });

  test('flushDrafts preserves unsaved edits, cursor, and scroll across cold restart',
      () async {
    final file = File('${root.path}/main.py')..writeAsStringSync('print(1)\n');
    final settings = sl<SettingsStore>()..autoSave = false;

    final firstSession = makeManager(settings);
    await firstSession.open(file.path);
    final tab = firstSession.active!;
    tab.controller.value = const TextEditingValue(
      text: 'print(42)\n',
      selection: TextSelection.collapsed(offset: 6),
    );
    expect(tab.dirty, isTrue);

    await firstSession.flushDrafts(scrollOffsetFor: (_) => 128.5);
    await firstSession.flushSession();
    firstSession.dispose();

    // Real file on disk remains untouched because Auto-save is OFF.
    expect(file.readAsStringSync(), 'print(1)\n');

    final coldRestart = makeManager(settings);
    await coldRestart.restoreSession();
    addTearDown(coldRestart.dispose);

    final restored = coldRestart.active!;
    expect(restored.dirty, isTrue);
    expect(restored.controller.text, 'print(42)\n');
    expect(restored.controller.selection.baseOffset, 6);
    expect(restored.pendingScrollOffset, 128.5);
  });

  test('markSaved keeps edits typed mid-write dirty and discards stale drafts once clean',
      () async {
    final file = File('${root.path}/notes.txt')..writeAsStringSync('v1');
    final settings = sl<SettingsStore>();
    final tabs = makeManager(settings);
    addTearDown(tabs.dispose);

    await tabs.open(file.path);
    final tab = tabs.active!;
    tab.controller.text = 'v2';
    final snapshot = tab.controller.text;

    // Simulate editing while writeFile is in flight.
    tab.controller.text = 'v3';
    tab.markSaved(snapshot);
    expect(tab.dirty, isTrue);

    await tabs.save(tab);
    expect(tab.dirty, isFalse);
    expect(file.readAsStringSync(), 'v3');

    final draft = await DraftJournal(draftDir.path).readDraft(file.path);
    expect(draft?.text, isNull);
  });

  test('restoreSession skips escaping/invalid paths without dropping valid tabs',
      () async {
    final valid = File('${root.path}/ok.py')..writeAsStringSync('x = 1\n');
    await prefs.setStringList('open_tabs', ['../../etc/passwd', valid.path]);
    await prefs.setString('active_tab', '../../etc/passwd');

    final tabs = makeManager(sl<SettingsStore>());
    addTearDown(tabs.dispose);
    await tabs.restoreSession();

    expect(tabs.tabs, hasLength(1));
    expect(tabs.active?.filePath, valid.path);
    expect(tabs.active?.controller.text, 'x = 1\n');
  });

  test('concurrent FsService.writeFile calls serialize without losing latest content',
      () async {
    await Future.wait([
      for (var i = 0; i < 8; i++) fs.writeFile('concurrent.txt', 'pass-$i'),
    ]);
    expect(File('${root.path}/concurrent.txt').readAsStringSync(), 'pass-7');
  });
}
