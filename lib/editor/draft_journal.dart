import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

class TabDraft {
  final String filePath;
  final String? text;
  final int selectionBase;
  final int selectionExtent;
  final double scrollOffset;

  const TabDraft({
    required this.filePath,
    this.text,
    this.selectionBase = 0,
    this.selectionExtent = 0,
    this.scrollOffset = 0,
  });
}

/// Persists dirty editor buffers, cursor positions, and scroll offsets in
/// app-private storage, separate from real workspace files.
class DraftJournal {
  static const int maxDraftBytes = 2 * 1024 * 1024;
  final String directoryPath;
  int _tempSeq = 0;

  DraftJournal(this.directoryPath);

  String _keyFor(String filePath) =>
      sha256.convert(utf8.encode(filePath)).toString();

  File _metaFile(String key) => File(p.join(directoryPath, '$key.meta.json'));
  File _bodyFile(String key) => File(p.join(directoryPath, '$key.draft'));

  Future<void> _writeAtomic(File target, String content) async {
    await Directory(directoryPath).create(recursive: true);
    final temp = File(
      '${target.path}.${DateTime.now().microsecondsSinceEpoch}_${++_tempSeq}.tmp',
    );
    try {
      await temp.writeAsString(content, flush: true);
      await temp.rename(target.path);
    } catch (_) {
      if (await temp.exists()) {
        try {
          await temp.delete();
        } catch (_) {}
      }
      rethrow;
    }
  }

  Future<void> saveDraft(TabDraft draft) async {
    final key = _keyFor(draft.filePath);
    final bodyFile = _bodyFile(key);
    final metaFile = _metaFile(key);

    final text = draft.text;
    if (text != null && text.length <= maxDraftBytes) {
      await _writeAtomic(bodyFile, text);
    } else if (await bodyFile.exists()) {
      await bodyFile.delete();
    }

    final meta = jsonEncode({
      'path': draft.filePath,
      'hasBody': text != null && text.length <= maxDraftBytes,
      'base': draft.selectionBase,
      'extent': draft.selectionExtent,
      'scroll': draft.scrollOffset,
    });
    await _writeAtomic(metaFile, meta);
  }

  Future<TabDraft?> readDraft(String filePath) async {
    final key = _keyFor(filePath);
    final metaFile = _metaFile(key);
    if (!await metaFile.exists()) return null;
    try {
      final raw = jsonDecode(await metaFile.readAsString());
      if (raw is! Map) return null;
      if (raw['path'] != filePath) return null;
      String? body;
      if (raw['hasBody'] == true) {
        final bodyFile = _bodyFile(key);
        if (await bodyFile.exists()) {
          body = await bodyFile.readAsString();
        }
      }
      return TabDraft(
        filePath: filePath,
        text: body,
        selectionBase: (raw['base'] as num?)?.toInt() ?? 0,
        selectionExtent: (raw['extent'] as num?)?.toInt() ?? 0,
        scrollOffset: (raw['scroll'] as num?)?.toDouble() ?? 0,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> clearBody(String filePath) async {
    final key = _keyFor(filePath);
    final bodyFile = _bodyFile(key);
    try {
      if (await bodyFile.exists()) await bodyFile.delete();
      final metaFile = _metaFile(key);
      if (await metaFile.exists()) {
        final raw = jsonDecode(await metaFile.readAsString());
        if (raw is Map && raw['hasBody'] == true) {
          raw['hasBody'] = false;
          await _writeAtomic(metaFile, jsonEncode(raw));
        }
      }
    } catch (_) {}
  }

  Future<void> deleteDraft(String filePath) async {
    final key = _keyFor(filePath);
    for (final file in [_bodyFile(key), _metaFile(key)]) {
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
  }
}
