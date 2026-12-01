import 'dart:async';

import 'package:flutter/foundation.dart';

import 'markdown_document.dart';
import 'notebook.dart';

/// The editor keeps the latest source even when a write fails. A close/navigation
/// waits for *all* edits, including edits made during an in-flight save.
class MarkdownSession extends ChangeNotifier {
  MarkdownSession(
    this.note,
    this.document,
    this.repository, {
    this.beforeAutosave,
    this.persist,
  });
  Notebook note;
  MarkdownDocument document;
  final NotebookRepository repository;
  final VoidCallback? beforeAutosave;
  final Future<Notebook> Function(Notebook note, Uint8List bytes)? persist;
  Timer? _timer;
  Future<bool>? _saving;
  int _revision = 0, _saved = 0;
  bool _disposed = false;
  String? error;
  bool get dirty => _saved != _revision;
  bool get saving => _saving != null;
  String get status => error != null
      ? 'Not saved'
      : saving
      ? 'Saving …'
      : dirty
      ? 'Unsaved changes'
      : 'Saved locally';

  void update(MarkdownDocument value) {
    document = value;
    _changed();
  }

  Future<bool> saveDocument(MarkdownDocument value) async {
    final previous = document;
    final previousRevision = _revision;
    update(value);
    final editRevision = previousRevision + 1;
    final saved = await save();
    if (!saved && _revision == editRevision && _saved < editRevision) {
      // This edit never reached disk. Preserve older pending edits and newer
      // edits made during the write, if any.
      document = previous;
      _revision = previousRevision;
      if (!_disposed) notifyListeners();
    }
    return saved;
  }

  void rename(String title) {
    note = note.copy(title: title);
    _changed();
  }

  void organize(Notebook metadata) {
    note = note.copy(
      folderId: metadata.folderId,
      folderName: metadata.folderName,
      clearFolder: metadata.folderId == null,
      tags: metadata.tags,
    );
    _changed();
  }

  void _changed() {
    _revision++;
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 600), () {
      beforeAutosave?.call();
      unawaited(save());
    });
    notifyListeners();
  }

  Future<bool> save() async {
    _timer?.cancel();
    var pending = _saving;
    if (pending == null) {
      pending = _write().whenComplete(() {
        _saving = null;
        if (!_disposed) notifyListeners();
      });
      _saving = pending;
      if (!_disposed) notifyListeners();
    }
    if (!await pending) return false;
    // A listener may have edited the note as this save was announced complete.
    return dirty ? save() : true;
  }

  Future<bool> _write() async {
    try {
      do {
        while (dirty) {
          final revision = _revision;
          final snapshot = note;
          final bytes = await encodeMarkdownAsync(
            document,
            removeOrphanedAssets: true,
          );
          final saved = await (persist ?? repository.save)(snapshot, bytes);
          // Preserve a rename made while this snapshot was being written.
          note = note.copy(modified: saved.modified);
          _saved = revision;
        }
        await repository.flush();
      } while (dirty);
      error = null;
      return true;
    } catch (e) {
      error = 'Could not save: $e';
      return false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}
