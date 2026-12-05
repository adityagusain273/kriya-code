import 'dart:async';
import 'dart:io' show File;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_code_editor/flutter_code_editor.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../core/di.dart';
import '../core/haptics.dart';
import '../core/network_helper.dart';
import '../core/update_service.dart';
import '../ai/ui/ai_assist_sheet.dart';
import 'autocomplete_bar.dart';
import 'highlighting/async_highlighter.dart';
import 'highlighting/bcode_controller.dart';
import 'highlighting/syntax_themes.dart';
import 'highlighting/highlight_service.dart';
import 'line_number_gutter.dart';
import '../execution/console_panel.dart';
import '../execution/local/local_runner.dart';
import '../execution/models.dart';
import '../execution/runner_service.dart';
import '../execution/termux_runner.dart';
import '../execution/ui/runtime_download_sheet.dart';
import '../github/ui/github_page.dart';
import '../lsp/autocomplete_engine.dart';
import '../lsp/diagnostics.dart';
import '../lsp/definition_provider.dart';
import '../lsp/runtime_error_parser.dart';
import '../plugins/api/run_config.dart';
import '../plugins/host/extension_install_store.dart';
import '../plugins/host/language_registry.dart';
import '../plugins/packages/extension_installer.dart';
import '../plugins/ui/extensions_page.dart';
import '../servers/server_panel.dart';
import '../settings/settings_page.dart';
import '../settings/settings_store.dart';
import '../workspace/explorer_prefs.dart';
import 'find_replace.dart';
import 'preview/preview_page.dart';
import 'preview/preview_server.dart';
import 'preview/live_server.dart';
import 'recent_files_service.dart';
import 'tab_manager.dart';
import '../workspace/import_actions.dart';
import '../workspace/file_explorer.dart';
import '../workspace/file_icons.dart';
import '../workspace/mdi.dart';
import '../workspace/fs_service.dart';
import 'command_palette.dart';
import 'diagnostics_bar.dart';
import 'exit_dialog.dart';
import 'line_commands.dart';
import 'zoom_viewer.dart';
import 'global_search.dart';
import 'quick_open.dart';
import 'shortcut_bar.dart';
import 'symbol_outline.dart';

class EditorPage extends StatefulWidget {
  const EditorPage({super.key});

  @override
  State<EditorPage> createState() => _EditorPageState();
}

class _EditorPageState extends State<EditorPage>
    with TickerProviderStateMixin, WidgetsBindingObserver, RestorationMixin {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final RestorableBool _showFindRestorable = RestorableBool(false);
  bool get _showFind => _showFindRestorable.value;
  set _showFind(bool v) => _showFindRestorable.value = v;

  bool _exitPromptOpen = false;
  TabController? _tabController;
  int _tabControllerLength = -1;
  final AutocompleteEngine _autocomplete = AutocompleteEngine();

  /// Diagnostics for the active tab, recomputed on a debounce rather than per
  /// keystroke: a full pass over a 500-line file is cheap, but doing it inside
  /// the build that every edit triggers would make typing feel it.
  List<Diagnostic> _diagnostics = const [];
  EditorTab? _diagnosticsTab;
  Timer? _diagnosticsTimer;

  EditorTab? _observedTab;
  BCodeController? _observedController;
  int _observedTextVersion = -1;
  int _observedOffset = -1;

  late final DefinitionProvider _definitions =
      DefinitionProvider(fs: sl<FsService>());

  /// Attached to the visible editor so a global-search result can pull focus and
  /// let the field scroll its caret into view.
  final FocusNode _editorFocus = FocusNode();

  /// Live preview of editor font size during pinch-to-zoom gestures.
  final ValueNotifier<double?> _previewFontSize = ValueNotifier<double?>(null);
  final FileExplorerController _explorerController = FileExplorerController();

  /// Vertical scroll offset of the code field, feeding the line-number column.
  final ValueNotifier<double> _gutterScroll = ValueNotifier<double>(0);

  String? _cachedStyleKey;
  Map<String, TextStyle>? _cachedSyntaxTheme;
  double? _cachedCharWidth;
  double? _cachedLineHeight;
  Color? _cachedGutterColor;
  EditorTab? _cachedWrapTab;
  int _cachedWrapVersion = -1;
  List<String>? _cachedWrapTexts;

  @override
  String? get restorationId => 'editor_page';

  @override
  void restoreState(RestorationBucket? oldBucket, bool initialRestore) {
    registerForRestoration(_showFindRestorable, 'show_find');
  }

  /// Height of one code line as the field lays it out.
  ///
  /// `CodeField` merges the theme's `titleMedium` (fontSize *and* height) with
  /// the caller's `textStyle`, and token styles inherit that height, so a
  /// `TextPainter` over the same style reports the exact line pitch. Guessing
  /// from `fontSize` alone made the numbers drift a line every screen.
  static double _lineHeight(BuildContext context, String fontFamily, double fontSize) {
    final title = Theme.of(context).textTheme.titleMedium;
    final style = TextStyle(
      color: title?.color,
      fontSize: title?.fontSize,
      height: title?.height,
    ).merge(TextStyle(fontFamily: fontFamily, fontSize: fontSize, height: 1.2));
    final painter = TextPainter(
      text: TextSpan(text: '0', style: style),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final height = painter.preferredLineHeight;
    painter.dispose();
    return height;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    setRunWithArgsCallback(_showRunWithArgsDialog);
    setRunCallback(_run);
    setEditCallback(const Key('find_replace'), () {
      final tab = sl<TabManager>().active;
      if (tab != null) setState(() => _showFind = true);
    });
    setEditCallback(const Key('goto_line'), () {
      _goToLine();
    });
    setEditCallback(const Key('toggle_comment'), () {
      final tab = sl<TabManager>().active;
      if (tab != null) _toggleComment(tab.controller, tab.languageId);
    });
    setEditCallback(const Key('duplicate_line'), () {
      final tab = sl<TabManager>().active;
      if (tab != null) _duplicateLine(tab.controller);
    });
    // Registered as palette commands, not just shortcuts: Alt+arrow is unreachable
    // without a hardware keyboard, which most people editing on a phone do not have.
    setEditCallback(const Key('move_line_up'), () {
      final tab = sl<TabManager>().active;
      if (tab != null && tab.controller.moveLine(-1)) Haptics.selection();
    });
    setEditCallback(const Key('move_line_down'), () {
      final tab = sl<TabManager>().active;
      if (tab != null && tab.controller.moveLine(1)) Haptics.selection();
    });
    setEditCallback(const Key('copy_line'), () {
      sl<TabManager>().active?.controller.copyLines();
      Haptics.selection();
    });
    setEditCallback(const Key('cut_line'), () {
      sl<TabManager>().active?.controller.cutLines();
      Haptics.selection();
    });
    setEditCallback(const Key('open_explorer'), () {
      _scaffoldKey.currentState?.openDrawer();
    });
    setEditCallback(const Key('close_tab'), () {
      final tabs = sl<TabManager>();
      if (tabs.activeIndex >= 0) _closeTabWithConfirm(tabs.activeIndex);
    });
    setEditCallback(const Key('close_all'), _closeAllWithConfirm);
    setEditCallback(const Key('go_to_symbol'), _goToSymbol);
    setEditCallback(const Key('goto_definition'), _goToDefinition);
    sl<TabManager>().addListener(_onTabsChanged);
    sl<SettingsStore>().addListener(_onSettingsChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      sl<TabManager>().restoreSession();
    });
  }

  void _attachObservedTab(EditorTab? tab) {
    final nextController = (tab != null && tab.isLoaded) ? tab.controller : null;
    if (identical(_observedTab, tab) &&
        identical(_observedController, nextController)) {
      return;
    }
    _observedController?.removeListener(_onActiveControllerChanged);
    _observedTab = tab;
    _observedController = nextController;
    if (nextController != null) {
      _observedTextVersion = nextController.textVersion;
      _observedOffset = nextController.selection.baseOffset;
      nextController.addListener(_onActiveControllerChanged);
    } else {
      _observedTextVersion = -1;
      _observedOffset = -1;
    }
  }

  void _onActiveControllerChanged() {
    final tab = _observedTab;
    final controller = _observedController;
    if (!mounted || tab == null || controller == null || !tab.isLoaded) return;
    final version = controller.textVersion;
    final offset = controller.selection.baseOffset;
    if (version != _observedTextVersion) {
      _observedTextVersion = version;
      _observedOffset = offset;
      tab.clearRuntimeDiagnosticsIfModified();
      _autocomplete.setLanguage(tab.languageId);
      _autocomplete.onTextChanged(controller.text, offset);
      _scheduleDiagnostics(tab);
    } else if (offset != _observedOffset) {
      _observedOffset = offset;
      _autocomplete.onTextChanged(controller.text, offset);
    }
  }

  void _onTabsChanged() {
    if (!mounted) return;
    final tab = sl<TabManager>().active;
    _gutterScroll.value = tab?.pendingScrollOffset ?? 0;
    _attachObservedTab(tab);
    _autocomplete.setLanguage(tab?.languageId);
    if (tab != null && tab.isLoaded) {
      _autocomplete.onTextChanged(
          tab.controller.text, tab.controller.selection.baseOffset);
    } else {
      _autocomplete.dismiss();
    }
    if (!identical(tab, _diagnosticsTab)) {
      _diagnostics = tab != null ? tab.controller.diagnostics : const [];
      _diagnosticsTab = tab;
    }
    if (tab == null) {
      _diagnosticsTimer?.cancel();
    } else {
      _scheduleDiagnostics(tab);
    }
    setState(() {});
    // A search result can arrive while its tab is already the active one, so the
    // tab-index listener is not the only place this has to be honoured.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _revealPendingMatch();
    });
  }

  void _onSettingsChanged() {
    if (mounted) setState(() {});
  }

  void _scheduleDiagnostics(EditorTab tab) {
    _diagnosticsTimer?.cancel();
    _diagnosticsTimer = Timer(const Duration(milliseconds: 400), () {
      if (!mounted) return;
      final active = sl<TabManager>().active;
      if (active == null || !identical(active, tab)) return;
      tab.clearRuntimeDiagnosticsIfModified();
      final found = CodeDiagnostics.analyze(tab.controller.text, tab.languageId);
      final combined = _combineDiagnostics(found, tab.runtimeDiagnostics);
      if (_sameDiagnostics(combined, _diagnostics)) return;
      setState(() {
        _diagnostics = combined;
        _diagnosticsTab = tab;
      });
      tab.controller.diagnostics = combined;
    });
  }

  static List<Diagnostic> _combineDiagnostics(
    List<Diagnostic> staticDiags,
    List<Diagnostic> runtimeDiags,
  ) {
    if (runtimeDiags.isEmpty) return staticDiags;
    if (staticDiags.isEmpty) return runtimeDiags;
    final combined = <Diagnostic>[...staticDiags];
    for (final rd in runtimeDiags) {
      if (!combined.any((sd) => sd.line == rd.line && sd.offset == rd.offset)) {
        combined.add(rd);
      }
    }
    combined.sort((a, b) => a.offset.compareTo(b.offset));
    return List.unmodifiable(combined);
  }

  static bool _sameDiagnostics(List<Diagnostic> a, List<Diagnostic> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  Future<void> _goToSymbol() async {
    final tab = sl<TabManager>().active;
    if (tab == null) return;
    if (tab.languageId != 'python' && tab.languageId != 'javascript') {
      _showMessage('The outline is available for Python and JavaScript');
      return;
    }
    await SymbolOutlineSheet.show(context, tab);
    // The sheet only records the target; the editor owns the scroll-into-view.
    if (mounted) _revealPendingMatch();
  }

  Future<void> _goToDefinition() async {
    final tab = sl<TabManager>().active;
    if (tab == null) return;
    if (tab.languageId != 'python' && tab.languageId != 'javascript') {
      _showMessage('Go to definition is available for Python and JavaScript');
      return;
    }

    final controller = tab.controller;
    final offset = controller.selection.baseOffset;
    // Lazy placeholders have no buffer; reading every open tab here would undo
    // the session-restore saving. Loaded tabs cover the common same-file and
    // recently-open cases.
    final open = sl<TabManager>()
        .tabs
        .where((t) => t.isLoaded)
        .map((t) => DocumentSnapshot(t.filePath, t.controller.text))
        .toList();

    final location = await _definitions.resolve(
      active: DocumentSnapshot(tab.filePath, controller.text),
      offset: offset < 0 ? 0 : offset,
      languageId: tab.languageId,
      open: open,
    );
    if (!mounted) return;

    if (location == null) {
      _showMessage('No definition found');
      return;
    }

    Haptics.selection();
    if (location.path == tab.filePath) {
      tab.revealAt(location.offset);
      _editorFocus.requestFocus();
      return;
    }

    try {
      final opened = await sl<TabManager>().open(location.path);
      opened.revealAt(location.offset);
    } catch (e) {
      _showMessage('Could not open ${location.path}: $e');
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  void _syncTabController(int length) {
    if (length == _tabControllerLength && _tabController != null) return;
    final manager = sl<TabManager>();
    _tabController?.removeListener(_onTabTapped);
    _tabController?.dispose();
    final ctrlLength = length > 0 ? length : 1;
    _tabController = TabController(length: ctrlLength, vsync: this);
    _tabController!.addListener(_onTabTapped);
    _tabControllerLength = length;
    if (manager.activeIndex >= 0 && manager.activeIndex < length) {
      _tabController!.index = manager.activeIndex;
    }
  }

  /// Brings a pending search match into view once the tab is on screen.
  ///
  /// The reveal is requested by a different screen (global search) and consumed
  /// here, after the frame that lays the editor out, because scrolling a field that
  /// has not been measured yet does nothing.
  void _revealPendingMatch() {
    final tab = sl<TabManager>().active;
    if (tab == null) return;
    final offset = tab.takePendingReveal();
    if (offset == null) return;
    _editorFocus.requestFocus();
    // The caret position is already set on the controller; giving the field focus
    // makes it scroll that caret into view, which is the behaviour the user expects
    // from a search result.
    tab.controller.selection = TextSelection.collapsed(offset: offset);
  }

  Future<void> _onTabTapped() async {
    if (_tabController!.indexIsChanging) return;
    final manager = sl<TabManager>();
    final i = _tabController!.index;
    if (i >= 0 && i < manager.tabs.length && i != manager.activeIndex) {
      await manager.activate(i);
      // A placeholder can fail to load (deleted file, binary, oversize); put the
      // strip back on the tab that is actually loaded.
      if (mounted && manager.activeIndex != i && manager.activeIndex >= 0) {
        _tabController!.index = manager.activeIndex;
      }
    }
    if (mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _revealPendingMatch();
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _observedController?.removeListener(_onActiveControllerChanged);
    _showFindRestorable.dispose();
    _previewFontSize.dispose();
    _editorFocus.dispose();
    _gutterScroll.dispose();
    _explorerController.dispose();
    sl<TabManager>().removeListener(_onTabsChanged);
    sl<SettingsStore>().removeListener(_onSettingsChanged);
    clearRunCallbacks();
    _tabController?.dispose();
    _autocomplete.dispose();
    _diagnosticsTimer?.cancel();
    final preview = _previewServer;
    if (preview != null) {
      unawaited(preview.stop().catchError((Object _) {}));
    }
    final liveServer = _liveServer;
    if (liveServer != null) {
      unawaited(liveServer.stop().catchError((Object _) {}));
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      final tabs = sl<TabManager>();
      final activePath = tabs.active?.filePath;
      unawaited(tabs.flushDrafts(
        scrollOffsetFor: (path) => path == activePath ? _gutterScroll.value : 0,
      ));
      unawaited(tabs.flushSession());
      if (state != AppLifecycleState.inactive && sl<SettingsStore>().autoSave) {
        unawaited(tabs.saveAll());
      }
      if (state == AppLifecycleState.paused ||
          state == AppLifecycleState.hidden) {
        unawaited(AsyncHighlighter.instance.trimMemory(killWorker: true));
      }
    }
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final ctrl = HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    final alt = HardwareKeyboard.instance.isAltPressed;

    // Checked before the bare-key navigation below, which would otherwise swallow
    // the arrow keys before a modifier ever got a look in.
    if (alt && !ctrl) {
      final key = event.logicalKey;
      if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowDown) {
        final tab = sl<TabManager>().active;
        if (tab == null) return KeyEventResult.ignored;
        final moved = tab.controller.moveLine(
          key == LogicalKeyboardKey.arrowUp ? -1 : 1,
        );
        if (moved) Haptics.selection();
        return moved ? KeyEventResult.handled : KeyEventResult.ignored;
      }
    }

    if (!ctrl) {
      final key = event.logicalKey;
      if (key == LogicalKeyboardKey.f5) {
        _run();
        Haptics.onRun();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.home) {
        final tab = sl<TabManager>().active;
        if (tab != null) {
          final text = tab.controller.text;
          final sel = tab.controller.selection;
          if (sel.start >= 0) {
            int lineStart = sel.start;
            while (lineStart > 0 && text[lineStart - 1] != '\n') {
              lineStart--;
            }
            tab.controller.selection = TextSelection.collapsed(offset: lineStart);
          }
        }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.end) {
        final tab = sl<TabManager>().active;
        if (tab != null) {
          final text = tab.controller.text;
          final sel = tab.controller.selection;
          if (sel.start >= 0) {
            int lineEnd = sel.start;
            while (lineEnd < text.length && text[lineEnd] != '\n') {
              lineEnd++;
            }
            tab.controller.selection = TextSelection.collapsed(offset: lineEnd);
          }
        }
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    final key = event.logicalKey;
    final shift = HardwareKeyboard.instance.isShiftPressed;

    if (!mounted) return KeyEventResult.ignored;

    final tabs = sl<TabManager>();
    final tab = tabs.active;

    if (shift && key == LogicalKeyboardKey.keyP) {
      CommandPalette.show(context);
      Haptics.selection();
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.keyP) {
      QuickOpen.show(context);
      Haptics.selection();
      return KeyEventResult.handled;
    } else if (shift && key == LogicalKeyboardKey.keyF) {
      GlobalSearchPage.show(context);
      Haptics.selection();
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.keyW) {
      if (tab != null) {
        final idx = tabs.tabs.indexOf(tab);
        if (idx >= 0) _closeTabWithConfirm(idx);
      }
      Haptics.selection();
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.tab) {
      if (tabs.tabs.length > 1) {
        final idx = tabs.activeIndex;
        final next = shift
            ? (idx - 1 + tabs.tabs.length) % tabs.tabs.length
            : (idx + 1) % tabs.tabs.length;
        tabs.activate(next);
        _tabController?.animateTo(next);
      }
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.keyN) {
      _createNewFile();
      Haptics.selection();
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.keyB) {
      _scaffoldKey.currentState?.openDrawer();
      Haptics.selection();
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.backquote) {
      ConsolePanel.show(context, initialIndex: ConsolePanel.tabTerminal);
      Haptics.selection();
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.home) {
      if (tab != null) {
        tab.controller.selection = const TextSelection.collapsed(offset: 0);
      }
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.end) {
      if (tab != null) {
        tab.controller.selection =
            TextSelection.collapsed(offset: tab.controller.text.length);
      }
      return KeyEventResult.handled;
    }

    if (tab == null) return KeyEventResult.handled;
    final controller = tab.controller;

    if (shift && key == LogicalKeyboardKey.keyS) {
      tabs.saveAll();
      Haptics.onSave();
    } else if (key == LogicalKeyboardKey.keyA) {
      controller.selection = TextSelection(
        baseOffset: 0,
        extentOffset: controller.text.length,
      );
      Haptics.selection();
    } else if (key == LogicalKeyboardKey.keyZ) {
      controller.historyController.undo();
      Haptics.selection();
    } else if (key == LogicalKeyboardKey.keyY) {
      controller.historyController.redo();
      Haptics.selection();
    } else if (key == LogicalKeyboardKey.keyS) {
      tabs.save();
      Haptics.onSave();
    } else if (key == LogicalKeyboardKey.keyF) {
      setState(() => _showFind = true);
      Haptics.selection();
    } else if (key == LogicalKeyboardKey.keyD) {
      _duplicateLine(controller);
      Haptics.selection();
    } else if (key == LogicalKeyboardKey.keyL) {
      _deleteCurrentLine(controller);
      Haptics.selection();
    } else if (key == LogicalKeyboardKey.keyC) {
      // With a selection this is a plain copy; without one it copies the caret's
      // whole line, which is what every editor does and what a bare cursor
      // otherwise makes impossible.
      final sel = controller.selection;
      if (sel.isCollapsed) {
        controller.copyLines();
        Haptics.selection();
      } else if (sel.start >= 0) {
        Clipboard.setData(ClipboardData(
            text: controller.text.substring(sel.start, sel.end)));
      }
    } else if (key == LogicalKeyboardKey.keyX) {
      final sel = controller.selection;
      if (sel.isCollapsed) {
        controller.cutLines();
        Haptics.selection();
      } else if (sel.start >= 0) {
        Clipboard.setData(ClipboardData(
            text: controller.text.substring(sel.start, sel.end)));
        _deleteSelection(controller);
      }
    } else if (key == LogicalKeyboardKey.keyV) {
      _pasteFromClipboard(controller);
    } else if (key == LogicalKeyboardKey.slash) {
      _toggleComment(controller, tab.languageId);
      Haptics.selection();
    } else if (key == LogicalKeyboardKey.keyG) {
      _goToLine();
      Haptics.selection();
    }
    return KeyEventResult.handled;
  }

  void _pasteFromClipboard(CodeController controller) async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (data?.text != null && data!.text!.isNotEmpty) {
      _deleteSelection(controller);
      _insertText(controller, data.text!);
    }
  }

  void _deleteCurrentLine(CodeController ctrl) {
    final text = ctrl.text;
    final sel = ctrl.selection;
    if (sel.start < 0) return;
    final caret = sel.start.clamp(0, text.length);
    final prevNl = caret == 0 ? -1 : text.lastIndexOf('\n', caret - 1);
    final lineStart = prevNl == -1 ? 0 : prevNl + 1;
    final nextNl = text.indexOf('\n', caret);
    final lineEnd = nextNl == -1 ? text.length : nextNl;
    final deleteTo = lineEnd < text.length ? lineEnd + 1 : lineEnd;
    final newText = text.replaceRange(lineStart, deleteTo, '');
    ctrl.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: lineStart.clamp(0, newText.length)),
    );
  }

  Future<void> _createNewFile() async {
    final name = await _promptForNewFileName(context);
    if (name == null || !mounted) return;

    final relative = _safeRelativeFileName(name);
    if (relative == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'That is not a valid file name. Use a plain name with no path separators.',
          ),
        ),
      );
      return;
    }

    await sl<FsService>().writeFile(relative, '');
    if (!mounted) return;
    await sl<TabManager>().open(relative);
  }

  void _duplicateLine(CodeController ctrl) {
    ctrl.duplicateLine();
  }

  void _deleteSelection(CodeController ctrl) {
    final sel = ctrl.selection;
    if (sel.isCollapsed || sel.start < 0) return;
    final newText =
        ctrl.text.replaceRange(sel.start, sel.end, '');
    ctrl.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: sel.start),
    );
  }

  void _insertText(CodeController ctrl, String text) {
    ctrl.insertStr(text);
  }

  String _commentPrefix(String? languageId) {
    switch (languageId) {
      case 'python':
      case 'yaml':
      case 'ruby':
      case 'toml':
      case 'ini':
        return '#';
      case 'java':
      case 'javascript':
      case 'typescript':
      case 'c':
      case 'cpp':
      case 'csharp':
      case 'go':
      case 'rust':
      case 'swift':
      case 'kotlin':
      case 'dart':
      case 'scala':
      case 'groovy':
      case 'php':
      case 'json':
        return '//';
      case 'html':
      case 'xml':
      case 'svg':
        return '<!--';
      case 'css':
      case 'scss':
      case 'less':
        return '/*';
      case 'sql':
        return '--';
      case 'lua':
      case 'r':
        return '--';
      default:
        return '//';
    }
  }

  String _commentSuffix(String? languageId) {
    switch (languageId) {
      case 'html':
      case 'xml':
      case 'svg':
        return '-->';
      case 'css':
      case 'scss':
      case 'less':
        return '*/';
      default:
        return '';
    }
  }

  String _langName(String? id, String ext) {
    if (id != null && id.isNotEmpty) {
      return _displayNameForLang(id.toLowerCase());
    }
    switch (ext) {
      case 'c':
      case 'h':
        return 'C';
      case 'cpp':
      case 'cc':
      case 'cxx':
      case 'hpp':
        return 'C++';
      case 'py':
        return 'Python';
      case 'js':
        return 'JavaScript';
      case 'ts':
        return 'TypeScript';
      case 'java':
        return 'Java';
      case 'html':
      case 'htm':
        return 'HTML';
      case 'css':
        return 'CSS';
      case 'json':
        return 'JSON';
      case 'md':
        return 'Markdown';
      case 'rb':
        return 'Ruby';
      case 'go':
        return 'Go';
      case 'rs':
        return 'Rust';
      case 'kt':
      case 'kts':
        return 'Kotlin';
      case 'sh':
      case 'bash':
        return 'Shell Script';
      default:
        return 'Plain Text';
    }
  }

  void _toggleComment(CodeController ctrl, String? languageId) {
    ctrl.toggleComment(_commentPrefix(languageId), _commentSuffix(languageId));
  }

  Future<void> _goToLine() async {
    final tab = sl<TabManager>().active;
    if (tab == null) return;
    final controller = tab.controller;
    final text = controller.text;
    var totalLines = 1;
    for (var i = 0; i < text.length; i++) {
      if (text.codeUnitAt(i) == 10) totalLines++;
    }

    final raw = await showDialog<String>(
      context: context,
      builder: (_) => _TextPromptDialog(
        title: 'Go to Line (1-$totalLines)',
        hintText: 'Line number',
        confirmLabel: 'Go',
        keyboardType: TextInputType.number,
        validator: (val) {
          final num = int.tryParse(val);
          return num != null && num >= 1 && num <= totalLines;
        },
      ),
    );
    if (raw == null) return;
    final targetLine = int.tryParse(raw);
    if (targetLine == null || targetLine < 1) return;

    var pos = 0;
    var line = 1;
    while (line < targetLine && pos < text.length) {
      final nl = text.indexOf('\n', pos);
      if (nl == -1) {
        pos = text.length;
        break;
      }
      pos = nl + 1;
      line++;
    }
    controller.selection = TextSelection.collapsed(offset: pos);
  }

  static const _langToExtId = <String, String>{
    'python': 'bcode.lang.python',
    'java': 'bcode.lang.java',
    'c': 'bcode.lang.c',
    'cpp': 'bcode.lang.cpp',
    'javascript': 'bcode.lang.javascript',
    'typescript': 'bcode.lang.typescript',
    'html': 'bcode.lang.html',
    'css': 'bcode.lang.css',
    'json': 'bcode.lang.json',
    'markdown': 'bcode.lang.markdown',
    'rust': 'com.bcode.extension.rust',
    'go': 'com.bcode.extension.go',
    'kotlin': 'com.bcode.extension.kotlin',
  };

  String _displayNameForLang(String langId) {
    switch (langId) {
      case 'python':
        return 'Python';
      case 'java':
        return 'Java';
      case 'c':
        return 'C';
      case 'cpp':
        return 'C++';
      case 'javascript':
        return 'JavaScript';
      case 'typescript':
        return 'TypeScript';
      case 'html':
        return 'HTML';
      case 'css':
        return 'CSS';
      case 'json':
        return 'JSON';
      case 'markdown':
        return 'Markdown';
      case 'rust':
        return 'Rust';
      case 'go':
        return 'Go';
      case 'kotlin':
        return 'Kotlin';
      case 'ruby':
        return 'Ruby';
      case 'bash':
      case 'shell':
        return 'Shell Script';
      case 'csharp':
        return 'C#';
      default:
        return langId.isNotEmpty
            ? '${langId[0].toUpperCase()}${langId.substring(1)}'
            : 'Language';
    }
  }

  Future<void> _showExtensionRequiredSheet(
    BuildContext context, {
    required String langName,
    required String extId,
  }) async {
    await showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: cs.primaryContainer,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(Icons.extension_outlined,
                          color: cs.primary, size: 24),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '$langName Extension Required',
                            style: const TextStyle(
                                fontSize: 18, fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Install the extension to run $langName code.',
                            style: TextStyle(
                                fontSize: 13, color: cs.onSurfaceVariant),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Text(
                  'Code execution for $langName requires its native extension pack for language support and toolchain configuration.',
                  style: TextStyle(
                      fontSize: 14, color: cs.onSurfaceVariant, height: 1.4),
                ),
                const SizedBox(height: 24),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('Cancel'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton.icon(
                        icon: const Icon(Icons.download_rounded, size: 18),
                        label: const Text('Open Extensions'),
                        onPressed: () {
                          Navigator.pop(ctx);
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) =>
                                  ExtensionsPage(initialQuery: langName),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _run() async {
    await _runWithArgs(null);
  }

  Future<void> _runWithArgs(List<String>? args) async {
    Haptics.onRun();
    final tabs = sl<TabManager>();
    final registry = sl<LanguageRegistry>();
    final runner = sl<RunnerService>();
    final tab = tabs.active;
    if (tab == null) return;

    final langId = tab.languageId ?? '';
    final extId = _langToExtId[langId];
    if (extId != null) {
      final isInstalled = extId.startsWith('bcode.')
          ? sl<ExtensionInstallStore>().isInstalled(extId)
          : (sl.isRegistered<ExtensionInstaller>() &&
              (await sl<ExtensionInstaller>().installed())
                  .any((e) => e.manifest.id == extId));

      if (!isInstalled) {
        if (!mounted) return;
        final langName = _displayNameForLang(langId);
        await _showExtensionRequiredSheet(context,
            langName: langName, extId: extId);
        return;
      }
    }

    unawaited(NetworkHelper.isOnline.then((online) {
      if (!online && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text(
                'No internet connection. Code will run offline if a runtime is installed.'),
            duration: const Duration(seconds: 3),
            action: SnackBarAction(
              label: 'Runtimes',
              textColor: Colors.white,
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                    builder: (_) => const ExtensionsPage(initialTab: 1)),
              ),
            ),
          ),
        );
      }
    }));

    await tabs.save();
    final contribution = registry.byId(langId);
    final config = contribution?.runConfig;

    if (config?.hasLocal == true) {
      final runtimeId = config!.local!.runtimeId;
      final local = sl<LocalRunner>();
      final hasLocal = await local.hasRuntime(runtimeId);
      if (!hasLocal) {
        final termuxAvailable = await TermuxRunner.checkAvailability();
        if (!termuxAvailable) {
          if (!mounted) return;
          final installed = await showRuntimeDownloadSheet(
            context,
            runtimeId: runtimeId,
          );
          if (!installed || !mounted) return;
        }
      }
    }

    // Open the console before awaiting: output used to appear only after the
    // process had already exited, so a long script looked like it did nothing.
    if (mounted) ConsolePanel.show(context);
    await runner.run(
      request: RunRequest(mainFile: tab.filePath, source: tab.controller.text, args: args ?? []),
      config: config ?? const RunConfig(),
      // Relative paths in the program resolve next to the file being run, not
      // at the workspace root. `open("data.csv")` failed for every subfolder.
      // `resolve` also makes a tab opened by bare name absolute, which the
      // native sandbox check requires.
      workDir: p.dirname(sl<FsService>().resolve(tab.filePath)),
    );
    if (mounted) {
      final runtimeDiags = RuntimeErrorParser.parse(
        lines: runner.lines,
        activeFilePath: tab.filePath,
        fileContent: tab.controller.text,
      );
      tab.setRuntimeDiagnostics(runtimeDiags);
      final staticDiags = CodeDiagnostics.analyze(tab.controller.text, tab.languageId);
      final combined = _combineDiagnostics(staticDiags, runtimeDiags);
      setState(() {
        _diagnostics = combined;
        _diagnosticsTab = tab;
      });
      tab.controller.diagnostics = combined;
    }
    if (mounted && runner.lastError != null) {
      final isConfigError = runner.lastError!.contains('Settings');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(runner.lastError!, maxLines: 2, overflow: TextOverflow.ellipsis),
          backgroundColor: Theme.of(context).colorScheme.error,
          duration: const Duration(seconds: 4),
          action: SnackBarAction(
            label: isConfigError ? 'Settings' : 'Output',
            textColor: Colors.white,
            onPressed: () {
              if (isConfigError) {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => SettingsPage(store: sl<SettingsStore>()),
                  ),
                );
              } else {
                ConsolePanel.show(context, initialIndex: ConsolePanel.tabOutput);
              }
            },
          ),
        ),
      );
    }
  }

  Future<void> _showRunWithArgsDialog() async {
    final result = await showDialog<String>(
      context: context,
      builder: (_) => const _TextPromptDialog(
        title: 'Run with Arguments',
        hintText: 'Enter command line arguments',
        confirmLabel: 'Run',
      ),
    );
    if (result != null && result.trim().isNotEmpty) {
      final args = result.trim().split(' ').where((s) => s.isNotEmpty).toList();
      await _runWithArgs(args);
    }
  }

  void _ensureCodeMetricsCache(
    BuildContext context,
    String syntaxThemeId,
    String fontFamily,
    double fontSize,
  ) {
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final key = '$syntaxThemeId|$fontFamily|$fontSize|$textScale|${Theme.of(context).brightness}';
    if (_cachedStyleKey == key && _cachedSyntaxTheme != null) return;

    final baseTheme = SyntaxThemes.fromId(syntaxThemeId).styles;
    final syntaxTheme = <String, TextStyle>{};
    baseTheme.forEach((k, style) {
      syntaxTheme[k] = style.copyWith(
        fontFamily: fontFamily,
        fontSize: fontSize,
        height: 1.2,
      );
    });

    final bg = syntaxTheme['root']?.backgroundColor ?? Theme.of(context).scaffoldBackgroundColor;
    final isLightBg = bg.computeLuminance() > 0.5;
    _cachedGutterColor = isLightBg
        ? Colors.black.withValues(alpha: 0.52)
        : Colors.white.withValues(alpha: 0.54);

    final charPainter = TextPainter(
      text: TextSpan(
        text: '0',
        style: TextStyle(fontFamily: fontFamily, fontSize: fontSize, height: 1.2),
      ),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    _cachedCharWidth = charPainter.width;
    charPainter.dispose();

    _cachedLineHeight = _lineHeight(context, fontFamily, fontSize);
    _cachedSyntaxTheme = syntaxTheme;
    _cachedStyleKey = key;
  }

  List<String> _wrappedLineTexts(EditorTab tab) {
    final version = tab.controller.textVersion;
    if (identical(_cachedWrapTab, tab) &&
        _cachedWrapVersion == version &&
        _cachedWrapTexts != null) {
      return _cachedWrapTexts!;
    }
    final lines = tab.controller.code.lines.lines;
    final texts = [for (final l in lines) l.text];
    _cachedWrapTab = tab;
    _cachedWrapVersion = version;
    _cachedWrapTexts = texts;
    return texts;
  }

  Widget _buildCodeView(EditorTab tab) {
    return ListenableBuilder(
      // Installed extensions matter here: pinch-to-zoom is switched on by installing
      // an extension, and without listening to that store the editor was never
      // rebuilt, so installing it appeared to do nothing until some unrelated
      // settings change or a restart.
      listenable: Listenable.merge([
        sl<SettingsStore>(),
        sl<ExtensionInstallStore>(),
      ]),
      builder: (context, _) {
        final settings = sl<SettingsStore>();
        final fontFamily = settings.fontFamily;
        final showLineNumbers = settings.showLineNumbers;
        final wordWrap = settings.wordWrap;
        final isZoomInstalled = sl<ExtensionInstallStore>().isInstalled('bcode.zoom');

        return ValueListenableBuilder<double?>(
          valueListenable: _previewFontSize,
          builder: (context, previewSize, _) {
            final fontSize = previewSize ?? settings.fontSize;
            _ensureCodeMetricsCache(
              context,
              settings.syntaxThemeId,
              fontFamily,
              fontSize,
            );
            final syntaxTheme = _cachedSyntaxTheme!;
            final editorBackground =
                syntaxTheme['root']?.backgroundColor ?? Colors.transparent;
            final errorLines = _diagnostics.map((d) => d.line).toSet();
            final gutterTextStyle = TextStyle(
              fontFamily: fontFamily,
              fontSize: fontSize,
              height: 1.2,
              color: _cachedGutterColor ?? Colors.white54,
            );
            final measuredCharWidth = _cachedCharWidth!;
            final lineHeight = _cachedLineHeight!;
            final codeTextStyle = TextStyle(
              fontFamily: fontFamily,
              fontSize: fontSize,
              height: 1.2,
            );

            final editor = NotificationListener<Notification>(
              onNotification: (n) {
                if (n is ScrollUpdateNotification) {
                  if (n.metrics.axis == Axis.vertical) {
                    _gutterScroll.value = n.metrics.pixels;
                    sl<TabManager>().updateActiveScrollOffset(n.metrics.pixels);
                  }
                } else if (n is ScrollMetricsNotification) {
                  if (n.metrics.axis == Axis.vertical) {
                    _gutterScroll.value = n.metrics.pixels;
                  }
                }
                return false;
              },
              child: CodeTheme(
                data: CodeThemeData(styles: syntaxTheme),
                child: CodeField(
                  controller: tab.controller,
                  focusNode: _editorFocus,
                  wrap: wordWrap,
                  expands: true,
                  background:
                      syntaxTheme['root']?.backgroundColor ?? Colors.transparent,
                  gutterStyle: GutterStyle.none,
                  textStyle: codeTextStyle,
                ),
              ),
            );

            final editorWithGutter = !showLineNumbers
                ? editor
                : LayoutBuilder(
                    builder: (context, constraints) {
                      return ListenableBuilder(
                        listenable: tab.controller,
                        child: editor,
                        builder: (context, child) {
                          final lines = tab.controller.code.lines.lines;
                          final digits = lines.length.toString().length;
                          final gutterWidth =
                              8 + (digits < 2 ? 2 : digits) * measuredCharWidth + 8;
                          final textWidth =
                              constraints.maxWidth - gutterWidth - 8;
                          return ColoredBox(
                            color: editorBackground,
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                SizedBox(
                                  width: gutterWidth,
                                  child: LineNumberGutter(
                                    scrollPixels: _gutterScroll,
                                    lineCount: lines.length,
                                    lineHeight: lineHeight,
                                    textStyle: gutterTextStyle,
                                    width: gutterWidth,
                                    errorLines: errorLines,
                                    topPadding: 16,
                                    lineTexts: wordWrap
                                        ? _wrappedLineTexts(tab)
                                        : null,
                                    charWidth: wordWrap ? measuredCharWidth : null,
                                    editorWidth: wordWrap && textWidth > 0
                                        ? textWidth
                                        : null,
                                  ),
                                ),
                                Expanded(child: child!),
                              ],
                            ),
                          );
                        },
                      );
                    },
                  );

            if (isZoomInstalled) {
              return BCodeZoomView(
                fontSize: settings.fontSize,
                onFontSizePreview: (value) => _previewFontSize.value = value,
                onFontSizeCommit: (value) {
                  _previewFontSize.value = null;
                  settings.fontSize = value;
                },
                child: editorWithGutter,
              );
            }

            return editorWithGutter;
          },
        );
      },
    );
  }

  PreviewServer? _previewServer;
  PreviewServer get _ensurePreviewServer =>
      _previewServer ??= PreviewServer(sl<FsService>().rootPath);

  LiveServer? _liveServer;

  bool _isPreviewable(String? path) {
    if (path == null) return false;
    final ext = path.split('.').last.toLowerCase();
    return ext == 'html' || ext == 'htm';
  }

  String _currentPreviewRelPath() {
    final tab = sl<TabManager>().active;
    if (tab != null && _isPreviewable(tab.filePath)) {
      return p.relative(tab.filePath, from: sl<FsService>().rootPath);
    }
    final root = sl<FsService>().rootPath;
    if (File(p.join(root, 'index.html')).existsSync()) {
      return 'index.html';
    }
    return '';
  }

  Future<void> _openPreview() async {
    final tab = sl<TabManager>().active;
    if (tab == null) return;
    await sl<TabManager>().save();
    await _ensurePreviewServer.start();
    final rel = p.relative(tab.filePath, from: sl<FsService>().rootPath);
    final url = _ensurePreviewServer.urlFor(rel);
    if (url == null || !mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PreviewPage(
          baseUrl: url,
          relativePath: '',
          title: tab.name,
        ),
      ),
    );
  }

  void _openAiAssistant() {
    final tab = sl<TabManager>().active;
    final folder = p.basename(sl<FsService>().rootPath);
    String? relPath;
    if (tab != null) {
      try {
        relPath = p.relative(tab.filePath, from: sl<FsService>().rootPath);
      } catch (_) {
        relPath = tab.filePath;
      }
    }
    AiAssistSheet.show(
      context,
      initialCode: (tab != null && tab.isLoaded) ? tab.controller.text : null,
      contextDescription: relPath,
      workspaceFolder: folder,
      onApplyCode: (newCode) {
        if (tab != null && tab.isLoaded) {
          tab.controller.text = newCode;
          tab.checkDirty();
        }
      },
      onInsert: (code) {
        if (tab != null && tab.isLoaded) {
          final sel = tab.controller.selection;
          if (sel.isValid) {
            tab.controller.text =
                tab.controller.text.replaceRange(sel.start, sel.end, code);
          } else {
            tab.controller.text += code;
          }
          tab.checkDirty();
        }
      },
    );
  }

  Future<void> _toggleLiveServer() async {
    if (_liveServer?.isRunning == true) {
      await _liveServer!.stop();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Live Server stopped.'),
            duration: Duration(seconds: 2),
          ),
        );
        setState(() {});
      }
      return;
    }
    _liveServer = LiveServer(sl<FsService>().rootPath);
    final url = await _liveServer!.start();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Live Server running at $url'),
          duration: const Duration(seconds: 4),
          action: SnackBarAction(
            label: 'Open',
            textColor: Colors.white,
            onPressed: () => _openLivePreview(),
          ),
        ),
      );
      setState(() {});
    }
  }

  void _openLivePreview() {
    final rel = _currentPreviewRelPath();
    final url = _liveServer?.urlFor(rel);
    if (url == null) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PreviewPage(
          baseUrl: url,
          relativePath: '',
          title: rel.isEmpty ? 'Live Server' : rel,
        ),
      ),
    );
  }

  /// Opens a file from anywhere on the device by importing it into the
  /// workspace first.
  ///
  /// The workspace is app-private and B Code requests no storage permission, so there
  /// is nothing to browse directly: the Storage Access Framework hands us a stream,
  /// and the copy lands inside the workspace where the explorer can see it.
  Future<void> _importAndOpenFile() async {
    final imported = await importFileFromDevice(context);
    if (imported == null || !mounted) return;
    await _openPath(imported.path);
  }

  /// Opens a tab and reports a refusal instead of dropping it on the floor.
  ///
  /// Binary files and the 5 MB guard throw from [TabManager.open]; every entry
  /// point used to call it fire-and-forget, so a `.png` in an imported web
  /// project simply did nothing when tapped.
  Future<void> _openPath(String path) async {
    try {
      await sl<TabManager>().open(path);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            e is StateError ? e.message : 'Could not open $path: $e',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      );
    }
  }

  /// Copies a whole project folder off the device into the workspace, then shows the
  /// explorer with that folder opened.
  Future<void> _importFolder() async {
    final imported = await importFolderFromDevice(context);
    if (imported == null || !mounted) return;
    _revealImported(imported.path);
  }

  /// Picks an archive off the device, copies it in, and unpacks it.
  Future<void> _importAndExtractArchive() async {
    final imported = await importArchiveFromDevice(context);
    if (imported == null || !mounted) return;
    _revealImported(imported.path);
  }

  Future<void> _exportProject() async {
    await _exportProjectDialog();
  }

  Future<void> _exportProjectDialog() async {
    final includeGit = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Export project'),
        content: const Text(
          'Zip the workspace and save it with the file picker. A .git folder '
          'makes the archive much larger.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Skip .git'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Include .git'),
          ),
        ],
      ),
    );
    if (includeGit == null || !mounted) return;
    await exportWorkspaceToDevice(
      context,
      include:
          includeGit ? null : (path) => !path.split('/').contains('.git'),
      label: includeGit ? '' : '-no-git',
    );
  }

  /// Opens the explorer with [absolutePath] expanded, so a freshly imported folder is
  /// not left collapsed at the root behind a row the user has to go and find.
  void _revealImported(String absolutePath) {
    final relative = sl<FsService>().relativeToRoot(absolutePath);
    if (relative.isNotEmpty && relative != '.') {
      _explorerController.reveal(relative);
    }
    _scaffoldKey.currentState?.openDrawer();
  }

  String? _indentLangId;
  Future<int>? _indentFuture;

  /// Cached so the shortcut bar's indent width is not rebuilt from scratch on every
  /// keystroke.
  ///
  /// The future used to be constructed inline in `build`. A `FutureBuilder` handed a
  /// brand new future restarts in `ConnectionState.none`, so its `data` was null —
  /// and the bar fell back to a hardcoded 2 — for at least one frame on every
  /// rebuild, and the lookup was reissued each time the user typed.
  Future<int> _indentFutureFor(String? languageId) {
    if (_indentFuture == null || _indentLangId != languageId) {
      _indentLangId = languageId;
      _indentFuture = sl<HighlightService>().indentWidthFor(languageId);
    }
    return _indentFuture!;
  }

  /// Back walks the editor's own layers before it asks to leave: drawer, then
  /// find bar, then the exit prompt. Each layer the user opened should close
  /// before the one under it.
  Future<void> _handleBack() async {
    final scaffold = _scaffoldKey.currentState;
    if (scaffold?.isDrawerOpen ?? false) {
      scaffold!.closeDrawer();
      return;
    }
    if (_showFind) {
      setState(() => _showFind = false);
      return;
    }
    if (_exitPromptOpen) return;
    _exitPromptOpen = true;

    final tabs = sl<TabManager>();
    try {
      final choice = await showExitDialog(
        context,
        dirtyFiles: [
          for (final tab in tabs.tabs)
            if (tab.dirty) tab.filePath,
        ],
      );
      if (!mounted || choice == null || choice == ExitChoice.cancel) return;
      if (choice == ExitChoice.save) {
        try {
          await tabs.saveAll();
        } catch (e) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Could not save your files: $e')),
          );
          return;
        }
        if (!mounted) return;
      } else if (choice == ExitChoice.discard) {
        await tabs.discardAllDrafts();
        if (!mounted) return;
      }
      // Popping the root route leaves an empty navigator (a black screen); the
      // platform call is what actually closes the activity.
      SystemNavigator.pop();
    } finally {
      _exitPromptOpen = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final tabs = context.watch<TabManager>();
    final tab = tabs.active;
    _syncTabController(tabs.tabs.length);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        await _handleBack();
      },
      child: ColoredBox(
        color: Theme.of(context).scaffoldBackgroundColor,
        // Side insets only: the app bar keeps drawing behind the status bar, and
        // the shortcut bar already handles the bottom inset. This keeps code off
        // a landscape display cutout instead of under the notch.
        child: SafeArea(
          top: false,
          bottom: false,
          child: Scaffold(
        key: _scaffoldKey,
      appBar: AppBar(
        title: Semantics(
          label: tab == null
              ? 'Kriya'
              : '${tab.name}${tab.dirty ? ", unsaved changes" : ""}',
          child: Text(
            tab == null ? 'Kriya' : '${tab.name}${tab.dirty ? " •" : ""}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 16),
          ),
        ),
        actions: [
          if (tab != null && _isPreviewable(tab.filePath))
            IconButton(
              icon: const Icon(Icons.open_in_browser_rounded),
              tooltip: 'Preview in browser',
              onPressed: _openPreview,
            ),
          if (tab != null)
            IconButton(
              icon: const Icon(
                Icons.play_arrow_rounded,
                color: Color(0xFF4CAF50),
                size: 26,
              ),
              tooltip: 'Run code (hold for args)',
              onPressed: _run,
              onLongPress: _showRunWithArgsDialog,
            ),
          if (sl<SettingsStore>().showAiBot)
            IconButton(
              icon: const _AiToolbarBadge(),
              tooltip: 'Kriya AI Assistant',
              onPressed: _openAiAssistant,
            ),
          ValueListenableBuilder<UpdateInfo?>(
            valueListenable: UpdateService.latestUpdate,
            builder: (context, updateInfo, _) {
              final hasUpdate = updateInfo?.hasUpdate == true;
              return IconButton(
                icon: Badge(
                  key: hasUpdate ? const Key('settings_update_dot') : null,
                  isLabelVisible: hasUpdate,
                  smallSize: 8,
                  backgroundColor: const Color(0xFFEF4444),
                  child: const Icon(Icons.settings),
                ),
                tooltip: hasUpdate ? 'Settings (Update available)' : 'Settings',
                onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) =>
                            SettingsPage(store: sl<SettingsStore>()))),
              );
            },
          ),
          PopupMenuButton<String>(
            tooltip: 'More actions',
            icon: const Icon(Icons.more_vert),
            onSelected: (value) async {
              switch (value) {
                case 'github':
                  await Navigator.push(context,
                      MaterialPageRoute(builder: (_) => const GitHubPage()));
                  break;
                case 'extensions':
                  await Navigator.push(context,
                      MaterialPageRoute(builder: (_) => const ExtensionsPage()));
                  break;
                case 'downloads':
                  await Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => const ExtensionsPage(initialTab: 1)));
                  break;
                case 'save_all':
                  await tabs.saveAll();
                  break;
                case 'export_file':
                  final path = tabs.active?.filePath;
                  if (path != null) await exportFileToDevice(context, path);
                  break;
                case 'close_all':
                  await _closeAllWithConfirm();
                  break;
                case 'go_to_line':
                  _goToLine();
                  break;
                case 'command_palette':
                  CommandPalette.show(context);
                  break;
                case 'global_search':
                  GlobalSearchPage.show(context);
                  break;
                case 'open_file':
                  _importAndOpenFile();
                  break;
                case 'open_folder':
                  _importFolder();
                  break;
                case 'extract_archive':
                  _importAndExtractArchive();
                  break;
                case 'export_project':
                  _exportProject();
                  break;
                case 'terminal':
                  ConsolePanel.show(context, initialIndex: ConsolePanel.tabTerminal);
                  break;
                case 'live_server':
                  _toggleLiveServer();
                  break;
                case 'dev_servers':
                  ServerPanel.show(context);
                  break;
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(
                height: 40,
                value: 'command_palette',
                child: _MenuItem(icon: Icons.bolt, label: 'Command palette'),
              ),
              const PopupMenuItem(
                height: 40,
                value: 'global_search',
                child: _MenuItem(
                    icon: Icons.manage_search, label: 'Search in all files'),
              ),
              const PopupMenuDivider(),
              const PopupMenuItem(
                height: 40,
                value: 'terminal',
                child: _MenuItem(icon: Icons.terminal, label: 'Terminal'),
              ),
              const PopupMenuItem(
                height: 40,
                value: 'extensions',
                child: _MenuItem(icon: Icons.extension, label: 'Extensions'),
              ),
              const PopupMenuItem(
                height: 40,
                value: 'downloads',
                child: _MenuItem(
                    icon: Icons.memory,
                    label: 'Runtimes (Python, Java, C…)'),
              ),
              const PopupMenuItem(
                height: 40,
                value: 'github',
                child: _MenuItem(icon: Mdi.github, label: 'Git & GitHub'),
              ),
              const PopupMenuItem(
                height: 40,
                value: 'dev_servers',
                child: _MenuItem(
                    icon: Icons.dns, label: 'Ports & live URLs'),
              ),
              PopupMenuItem(
                height: 40,
                value: 'live_server',
                child: _MenuItem(
                  icon: Icons.wifi_tethering,
                  label: _liveServer?.isRunning == true
                      ? 'Stop live server'
                      : 'Start live server',
                ),
              ),
              const PopupMenuDivider(),
              const PopupMenuItem(
                height: 40,
                value: 'open_file',
                child: _MenuItem(
                    icon: Icons.insert_drive_file, label: 'Open a file'),
              ),
              const PopupMenuItem(
                height: 40,
                value: 'open_folder',
                child: _MenuItem(
                    icon: Icons.folder_open, label: 'Open a folder'),
              ),
              const PopupMenuItem(
                height: 40,
                value: 'extract_archive',
                child: _MenuItem(
                    icon: Icons.folder_zip, label: 'Unzip a project'),
              ),
              const PopupMenuItem(
                height: 40,
                value: 'export_project',
                child: _MenuItem(
                    icon: Icons.archive_outlined, label: 'Export project'),
              ),
              PopupMenuItem(
                height: 40,
                value: 'export_file',
                enabled: tab != null,
                child: const _MenuItem(
                    icon: Icons.ios_share, label: 'Export current file'),
              ),
              PopupMenuItem(
                height: 40,
                value: 'go_to_line',
                enabled: tab != null,
                child: const _MenuItem(
                    icon: Icons.numbers, label: 'Go to line'),
              ),
              PopupMenuItem(
                height: 40,
                value: 'save_all',
                enabled: tabs.hasUnsavedChanges,
                child: const _MenuItem(
                    icon: Icons.save, label: 'Save all files'),
              ),
              PopupMenuItem(
                height: 40,
                value: 'close_all',
                enabled: tabs.tabs.isNotEmpty,
                child: const _MenuItem(
                    icon: Icons.close_fullscreen, label: 'Close all tabs'),
              ),
            ],
          ),
        ],
      ),
      drawer: Drawer(
        width: 300,
        child: FileExplorer(
          key: ValueKey(sl<FsService>().rootPath),
          fs: sl(),
          prefs: sl<ExplorerPrefs>(),
          controller: _explorerController,
          onFileTap: (path) {
            Navigator.pop(context);
            _openPath(path);
          },
          onChanged: () {},
          activeFile: tab?.filePath,
        ),
      ),
      body: Stack(
        children: [
          Column(
            children: [
              if (tabs.tabs.isNotEmpty)
                TabBar(
                  controller: _tabController,
                  isScrollable: true,
                  tabAlignment: TabAlignment.start,
                  tabs: [
                    for (var i = 0; i < tabs.tabs.length; i++)
                      Tab(
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _tabIcon(tabs.tabs[i].filePath),
                            const SizedBox(width: 4),
                            Semantics(
                              label:
                                  '${tabs.tabs[i].name}${tabs.tabs[i].dirty ? ", unsaved" : ""}',
                              child: Text(tabs.tabs[i].name),
                            ),
                            if (tabs.tabs[i].dirty) const Text(' •'),
                            Semantics(
                              button: true,
                              label: 'Close tab ${tabs.tabs[i].name}',
                              child: Tooltip(
                                message: 'Close tab',
                                child: InkWell(
                                  onTap: () => _closeTabWithConfirm(i),
                                  borderRadius: BorderRadius.circular(18),
                                  child: const SizedBox(
                                    width: 36,
                                    height: 36,
                                    child: Center(
                                      child: Icon(Icons.close, size: 16),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              if (_showFind && tab != null)
                FindReplaceBar(controller: tab.findController),
              Expanded(
                child: tab == null
                    ? _EmptyState(
                        onOpenFile: _importAndOpenFile,
                        onOpenFolder: _importFolder,
                        onExtractArchive: _importAndExtractArchive,
                        onExportProject: _exportProject,
                      )
                    : Focus(
                        onKeyEvent: _onKeyEvent,
                        child: _buildCodeView(tab),
                      ),
              ),
              if (tab != null && _diagnostics.isNotEmpty)
                DiagnosticsBar(
                  diagnostics: _diagnostics,
                  onSelect: (diagnostic) {
                    tab.revealAt(diagnostic.offset);
                    _editorFocus.requestFocus();
                  },
                ),
              if (tab != null)
                _StatusBar(
                  tab: tab,
                  langName: _langName(tab.languageId, tab.name.contains('.') ? tab.name.split('.').last.toLowerCase() : ''),
                  showShortcuts: sl<SettingsStore>().showShortcutBar,
                  onToggleShortcuts: () =>
                      sl<SettingsStore>().showShortcutBar = !sl<SettingsStore>().showShortcutBar,
                ),
              if (tab != null)
                AutocompleteBar(
                  engine: _autocomplete,
                  controller: tab.controller,
                ),
              if (tab != null && sl<SettingsStore>().showShortcutBar)
                FutureBuilder<int>(
                  future: _indentFutureFor(tab.languageId),
                  builder: (context, snapshot) => EditorShortcutBar(
                    controller: tab.controller,
                    indentWidth: snapshot.data ?? 2,
                    onFind: () => setState(() => _showFind = true),
                    onSave: tabs.save,
                    onToggle: () => sl<SettingsStore>().showShortcutBar = false,
                    languageId: tab.languageId,
                  ),
                ),
            ],
          ),
        ],
      ),

        ),
      ),
    ),
    );
  }

  Widget _tabIcon(String path) {
    return FileTypeIcon(spec: fileSpec(path), size: 14);
  }

  Future<void> _closeAllWithConfirm() async {
    final tabs = sl<TabManager>();
    if (tabs.hasUnsavedChanges) {
      final result = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Unsaved changes'),
          content: const Text('Some files have unsaved changes. Save all before closing?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'discard'),
              child: const Text('Discard all'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'cancel'),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, 'save'),
              child: const Text('Save all'),
            ),
          ],
        ),
      );
      if (result == 'save') {
        await tabs.saveAll();
        await tabs.closeAll(discardDrafts: true);
      } else if (result == 'discard') {
        await tabs.closeAll(discardDrafts: true);
      }
    } else {
      await tabs.closeAll(discardDrafts: true);
    }
  }

  Future<void> _closeTabWithConfirm(int index) async {
    Haptics.onTabClose();
    final tabs = sl<TabManager>();
    final tab = tabs.tabs[index];
    if (tab.dirty) {
      final result = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Unsaved changes'),
          content: Text('"${tab.name}" has unsaved changes. What would you like to do?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'discard'),
              child: const Text('Discard'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'cancel'),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, 'save'),
              child: const Text('Save'),
            ),
          ],
        ),
      );
      if (result == 'save') {
        await tabs.save(tab);
        await tabs.close(index, discardDraft: true);
      } else if (result == 'discard') {
        await tabs.close(index, discardDraft: true);
      }
    } else {
      await tabs.close(index);
    }
  }
}

/// Compact icon+label row. `ListTile` has a 56dp minimum height, which pushed
/// the lower half of the overflow menu off screen and buried Settings.
class _MenuItem extends StatelessWidget {
  final IconData icon;
  final String label;

  const _MenuItem({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      child: Row(
        children: [
          Icon(icon, size: 18, color: cs.onSurfaceVariant),
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 14),
            ),
          ),
        ],
      ),
    );
  }
}

class _StatusBar extends StatefulWidget {
  final EditorTab tab;
  final String langName;
  final bool showShortcuts;
  final VoidCallback onToggleShortcuts;

  const _StatusBar({
    required this.tab,
    required this.langName,
    required this.showShortcuts,
    required this.onToggleShortcuts,
  });

  @override
  State<_StatusBar> createState() => _StatusBarState();
}

class _StatusBarState extends State<_StatusBar> {
  _DocumentStats? _stats;
  String? _statsText;
  Timer? _statsTimer;
  int _line = 1;
  int _col = 1;
  int _lastCaretPos = -1;
  String? _lastCaretText;

  /// The exact controller listener this widget attached. A background tab can
  /// be unloaded while its status bar is still being swapped out, and asking
  /// the tab for its controller then would throw.
  CodeController? _controller;

  @override
  void initState() {
    super.initState();
    _attach();
  }

  @override
  void didUpdateWidget(covariant _StatusBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(_controller, widget.tab.controller)) _attach();
  }

  void _updateCaretMetrics(CodeController controller) {
    final text = controller.text;
    final sel = controller.selection;
    final pos = sel.start >= 0 ? sel.start : 0;
    if (pos == _lastCaretPos && identical(text, _lastCaretText)) return;
    _lastCaretPos = pos;
    _lastCaretText = text;
    final limit = pos < text.length ? pos : text.length;
    var line = 1;
    var lastNl = -1;
    for (var i = 0; i < limit; i++) {
      if (text.codeUnitAt(i) == 10) {
        line++;
        lastNl = i;
      }
    }
    _line = line;
    _col = limit - lastNl;
  }

  void _attach() {
    _statsTimer?.cancel();
    final controller = widget.tab.controller;
    if (!identical(_controller, controller)) {
      _controller?.removeListener(_onChanged);
      _controller = controller;
      controller.addListener(_onChanged);
    }
    final text = controller.text;
    _statsText = text;
    _stats = _DocumentStats.of(text);
    _updateCaretMetrics(controller);
  }

  void _onChanged() {
    if (!mounted) return;
    final controller = _controller;
    if (controller == null) return;
    final prevLine = _line;
    final prevCol = _col;
    _updateCaretMetrics(controller);
    if (_line != prevLine || _col != prevCol) {
      setState(() {});
    }
    if (identical(controller.text, _statsText)) return;
    _statsTimer?.cancel();
    _statsTimer = Timer(const Duration(milliseconds: 200), () {
      if (!mounted ||
          !widget.tab.isLoaded ||
          !identical(_controller, widget.tab.controller)) {
        return;
      }
      final text = controller.text;
      setState(() {
        _statsText = text;
        _stats = _DocumentStats.of(text);
      });
    });
  }

  @override
  void dispose() {
    _controller?.removeListener(_onChanged);
    _statsTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tab = widget.tab;
    final text = tab.controller.text;
    final stats = _stats ?? _DocumentStats.of(text);
    final langName = widget.langName;
    final plainText = tab.controller.plainTextFallback;
    final cs = Theme.of(context).colorScheme;

    return Container(
      color: cs.surfaceContainerHighest,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
      child: DefaultTextStyle(
        style: TextStyle(
          fontSize: 11,
          color: cs.onSurface.withValues(alpha: 0.78),
        ),
        child: Row(
          children: [
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    Text('Ln $_line, Col $_col'),
                    const SizedBox(width: 8),
                    Text('${stats.lineCount} lines'),
                    if (plainText) ...[
                      const SizedBox(width: 8),
                      Tooltip(
                        message:
                            'Large file: syntax colouring is off so typing stays '
                            'responsive.',
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.low_priority_rounded,
                                size: 13,
                                color: cs.onSurface.withValues(alpha: 0.78)),
                            const SizedBox(width: 3),
                            const Text('Plain text'),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(langName),
            const SizedBox(width: 8),
            Text(stats.lineEnding),
            const SizedBox(width: 4),
            Semantics(
              button: true,
              label: widget.showShortcuts
                  ? 'Hide shortcut keys'
                  : 'Show shortcut keys',
              child: Tooltip(
                message: widget.showShortcuts
                    ? 'Hide shortcut bar'
                    : 'Show shortcut bar',
                child: InkWell(
                  onTap: widget.onToggleShortcuts,
                  borderRadius: BorderRadius.circular(6),
                  child: SizedBox(
                    width: 36,
                    height: 32,
                    child: Center(
                      child: Icon(
                        widget.showShortcuts
                            ? Icons.keyboard_hide_outlined
                            : Icons.keyboard_outlined,
                        size: 16,
                        color: widget.showShortcuts
                            ? cs.primary
                            : cs.onSurface.withValues(alpha: 0.72),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Document-wide counts, computed in one pass.
///
/// The previous implementation split the whole file three times (lines, words,
/// `\r`/`\n` regexes) for every status-bar rebuild.
class _DocumentStats {
  final int lineCount;
  final int wordCount;
  final String lineEnding;

  const _DocumentStats(this.lineCount, this.wordCount, this.lineEnding);

  static _DocumentStats of(String text) {
    var lines = 1;
    var words = 0;
    var crlf = 0;
    var lf = 0;
    var cr = 0;
    var inWord = false;

    for (var i = 0; i < text.length; i++) {
      final c = text.codeUnitAt(i);
      if (c == 10) {
        lines++;
        if (i > 0 && text.codeUnitAt(i - 1) == 13) {
          crlf++;
        } else {
          lf++;
        }
        inWord = false;
      } else if (c == 13) {
        if (i + 1 >= text.length || text.codeUnitAt(i + 1) != 10) cr++;
        inWord = false;
      } else if (c == 32 || c == 9 || c == 11 || c == 12 || c == 0xA0) {
        inWord = false;
      } else if (!inWord) {
        inWord = true;
        words++;
      }
    }

    final kinds = [crlf, lf, cr].where((n) => n > 0).length;
    final ending = kinds == 0
        ? 'LF'
        : kinds > 1
            ? 'Mixed'
            : crlf > 0
                ? 'CRLF'
                : cr > 0
                    ? 'CR'
                    : 'LF';
    return _DocumentStats(lines, words, ending);
  }
}

class _EmptyState extends StatefulWidget {
  final VoidCallback onOpenFile;
  final VoidCallback onOpenFolder;
  final VoidCallback onExtractArchive;
  final VoidCallback onExportProject;
  const _EmptyState({
    required this.onOpenFile,
    required this.onOpenFolder,
    required this.onExtractArchive,
    required this.onExportProject,
  });

  @override
  State<_EmptyState> createState() => _EmptyStateState();
}

class _EmptyStateState extends State<_EmptyState> {
  List<String> _recentFiles = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final files = await RecentFilesService.instance.getAll();
    if (mounted) setState(() => _recentFiles = files);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tabs = sl<TabManager>();
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.code_rounded, size: 72, color: cs.onSurface.withValues(alpha: 0.12)),
            const SizedBox(height: 20),
            Text(
              'Kriya',
              style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                fontWeight: FontWeight.w800,
                color: cs.onSurface.withValues(alpha: 0.75),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Open a file or folder to start editing',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: cs.onSurface.withValues(alpha: 0.65),
              ),
            ),
            const SizedBox(height: 28),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              alignment: WrapAlignment.center,
              children: [
                FilledButton.icon(
                  onPressed: widget.onOpenFile,
                  icon: const Icon(Icons.file_open_rounded, size: 18),
                  label: const Text('Open File'),
                ),
                FilledButton.tonalIcon(
                  onPressed: widget.onOpenFolder,
                  icon: const Icon(Icons.folder_open_rounded, size: 18),
                  label: const Text('Open Folder'),
                ),
                OutlinedButton.icon(
                  onPressed: widget.onExtractArchive,
                  icon: const Icon(Icons.folder_zip_outlined, size: 18),
                  label: const Text('Unzip Project'),
                ),
                OutlinedButton.icon(
                  onPressed: widget.onExportProject,
                  icon: const Icon(Icons.archive_outlined, size: 18),
                  label: const Text('Export Project'),
                ),
                OutlinedButton.icon(
                  onPressed: () async {
                    final name = await _promptForNewFileName(context);
                    if (name == null || !context.mounted) return;
                    final relative = _safeRelativeFileName(name);
                    if (relative == null) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text(
                            'That is not a valid file name. Use a plain name with no path separators.',
                          ),
                        ),
                      );
                      return;
                    }
                    await sl<FsService>().writeFile(relative, '');
                    if (!context.mounted) return;
                    await tabs.open(relative);
                  },
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('New File'),
                ),
              ],
            ),
            if (_recentFiles.isNotEmpty) ...[
              const SizedBox(height: 32),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'RECENT FILES',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.2,
                    color: cs.primary,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              ...(_recentFiles.take(8).map((path) {
                final name = path.split('/').last;
                final dir = path.contains('/')
                    ? path.substring(0, path.lastIndexOf('/'))
                    : path;
                final shortDir = dir.length > 40
                    ? '…${dir.substring(dir.length - 38)}'
                    : dir;
                return Card(
                  elevation: 0,
                  color: cs.surfaceContainerHighest,
                  margin: const EdgeInsets.only(bottom: 6),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  child: ListTile(
                    dense: true,
                    leading: FileTypeIcon(spec: fileSpec(path), size: 18),
                    title: Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: Text(shortDir, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                    onTap: () async {
                      try {
                        await tabs.open(path);
                      } catch (e) {
                        if (!context.mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              e is StateError ? e.message : 'Could not open $name: $e',
                            ),
                          ),
                        );
                      }
                    },
                  ),
                );
              })),
            ],
          ],
        ),
      ),
    );
  }
}


class _AiToolbarBadge extends StatelessWidget {
  const _AiToolbarBadge();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: const Color(0xFF10B981).withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: const Color(0xFF10B981).withValues(alpha: 0.35),
          width: 1,
        ),
      ),
      child: const Icon(
        Icons.smart_toy_rounded,
        color: Color(0xFF00E676),
        size: 20,
      ),
    );
  }
}

/// Prompts for a new file name. Shared by the editor toolbar and the empty state
/// so both validate identically.
Future<String?> _promptForNewFileName(BuildContext context) {
  return showDialog<String>(
    context: context,
    builder: (_) => const _TextPromptDialog(
      title: 'New File',
      hintText: 'filename.dart',
      confirmLabel: 'Create',
    ),
  );
}

class _TextPromptDialog extends StatefulWidget {
  final String title;
  final String hintText;
  final String confirmLabel;
  final TextInputType? keyboardType;
  final bool Function(String)? validator;

  const _TextPromptDialog({
    required this.title,
    required this.hintText,
    required this.confirmLabel,
    this.keyboardType,
    this.validator,
  });

  @override
  State<_TextPromptDialog> createState() => _TextPromptDialogState();
}

class _TextPromptDialogState extends State<_TextPromptDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final value = _controller.text.trim();
    if (widget.validator != null && !widget.validator!(value)) return;
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        keyboardType: widget.keyboardType,
        autofocus: true,
        decoration: InputDecoration(
          hintText: widget.hintText,
          border: const OutlineInputBorder(),
        ),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: Text(widget.confirmLabel)),
      ],
    );
  }
}

/// Reduces user input to a single, safe path component.
///
/// The New File dialog used to build `'${fs.rootPath}/$name'` and hand that to
/// `writeFile`. Because the result is an *absolute* path, it bypassed the
/// workspace containment check, so typing `../../databases/app.db` created and
/// truncated a file outside the workspace. Returning a bare name and letting
/// `FsService.resolve` treat it as workspace-relative closes that.
///
/// Returns null when the input is not a plain file name.
String? _safeRelativeFileName(String raw) {
  final name = raw.trim();
  if (name.isEmpty) return null;
  if (name == '.' || name == '..') return null;
  if (name.contains('/') || name.contains('\\')) return null;
  if (name.contains('\u0000')) return null;
  return name;
}

/// Reports the line ending a buffer actually uses.
///
/// Mixed files report `Mixed`: claiming LF for a file that also contains CRLF would
/// send the reader hunting for a problem that is not there.
String detectLineEnding(String text) {
  final crlf = '\r\n'.allMatches(text).length;
  final lf = RegExp(r'(?<!\r)\n').allMatches(text).length;
  final cr = RegExp(r'\r(?!\n)').allMatches(text).length;
  final kinds = [crlf, lf, cr].where((n) => n > 0).length;
  if (kinds == 0) return 'LF';
  if (kinds > 1) return 'Mixed';
  if (crlf > 0) return 'CRLF';
  if (cr > 0) return 'CR';
  return 'LF';
}
