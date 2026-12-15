import 'media_acquisition.dart';
import 'media_page.dart';
import '../data/media.dart';
import 'markdown_mermaid.dart';
import 'markdown_zoom_surface.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import '../data/file_gateway.dart';
import '../data/markdown_document.dart';
import '../data/markdown_library.dart';
import '../data/markdown_session.dart';
import '../data/notebook.dart';
import '../data/keyboard_shortcuts.dart';
import '../sync/notebook_sync.dart' show SettingsConflictNote;
import 'editor.dart';
import 'noter_theme.dart';
import 'markdown_preview.dart';
import 'todo_list_page.dart';
import 'markdown_source_edit.dart';
import 'workspace_chrome.dart';
import 'document_tab.dart';
import 'flashcard_capture_dialog.dart';
import 'library_graph_page.dart';
import 'organize_dialog.dart';
import '../data/knowledge.dart';
import '../data/document_task.dart';
import '../data/linked_tasks.dart';
import '../data/quick_todos.dart';
import 'knowledge_page.dart';
import 'wiki_link_suggestions.dart';
import 'busy_progress.dart';
import 'action_error.dart';
import 'template_library.dart' show askTemplateName;
import 'plan_todo_dialog.dart';
import 'todo_timer.dart';

List<TextRange> _findInSource((String, String) search) {
  final (query, source) = search;
  final pattern = RegExp(
    RegExp.escape(query),
    caseSensitive: false,
    unicode: true,
  );
  final comments = documentTaskComments(source).iterator;
  var hasComment = comments.moveNext();
  final matches = <TextRange>[];
  for (final match in pattern.allMatches(source)) {
    while (hasComment && comments.current.end <= match.start) {
      hasComment = comments.moveNext();
    }
    if (!hasComment || match.end <= comments.current.start) {
      matches.add(TextRange(start: match.start, end: match.end));
    }
  }
  return matches;
}

String? _applyReplacements((String, String, List<TextRange>) request) {
  final (source, replacement, ranges) = request;
  var length = source.length;
  for (final range in ranges) {
    length += replacement.length - (range.end - range.start);
  }
  if (length > MarkdownDocument.maxTextBytes) return null;
  final result = StringBuffer();
  var offset = 0;
  for (final range in ranges) {
    result
      ..write(source.substring(offset, range.start))
      ..write(replacement);
    offset = range.end;
  }
  result.write(source.substring(offset));
  final updated = result.toString();
  return utf8.encode(updated).length <= MarkdownDocument.maxTextBytes
      ? updated
      : null;
}

class MarkdownEditorPage extends StatefulWidget {
  const MarkdownEditorPage({
    super.key,
    required this.note,
    required this.bytes,
    required this.repository,
    this.initialAnchor,
    this.tabController,
    this.onLibrary,
    this.backLabel = 'Back to library',
    this.onOpenNotebook,
    this.onQuickTodosChanged,
    this.onJournalChanged,
  });
  final Notebook note;
  final Uint8List bytes;
  final LocalNotebookRepository repository;
  final String? initialAnchor;
  final DocumentTabController? tabController;
  final Future<void> Function()? onLibrary;
  final String backLabel;
  final OpenNotebookTab? onOpenNotebook;
  final Future<void> Function()? onQuickTodosChanged;
  final Future<void> Function(Notebook?)? onJournalChanged;

  @override
  State<MarkdownEditorPage> createState() => _MarkdownLoaderState();
}

class _MarkdownLoaderState extends State<MarkdownEditorPage> {
  late final _document = decodeMarkdownAsync(widget.bytes);
  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _document,
    builder: (context, snapshot) {
      if (!snapshot.hasData) {
        return Scaffold(
          appBar: AppBar(title: const Text('Open Markdown note')),
          body: Center(
            child: snapshot.hasError
                ? Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'Could not load Markdown note: ${snapshot.error}',
                    ),
                  )
                : const CircularProgressIndicator(),
          ),
        );
      }
      return _LoadedMarkdownEditor(
        note: widget.note,
        document: snapshot.data!,
        repository: widget.repository,
        initialAnchor: widget.initialAnchor,
        tabController: widget.tabController,
        onLibrary: widget.onLibrary,
        backLabel: widget.backLabel,
        onOpenNotebook: widget.onOpenNotebook,
        onQuickTodosChanged: widget.onQuickTodosChanged,
        onJournalChanged: widget.onJournalChanged,
      );
    },
  );
}

class _LoadedMarkdownEditor extends StatefulWidget {
  const _LoadedMarkdownEditor({
    required this.note,
    required this.document,
    required this.repository,
    required this.initialAnchor,
    this.tabController,
    this.onLibrary,
    this.backLabel = 'Back to library',
    this.onOpenNotebook,
    this.onQuickTodosChanged,
    this.onJournalChanged,
  });
  final Notebook note;
  final MarkdownDocument document;
  final LocalNotebookRepository repository;
  final String? initialAnchor;
  final DocumentTabController? tabController;
  final Future<void> Function()? onLibrary;
  final String backLabel;
  final OpenNotebookTab? onOpenNotebook;
  final Future<void> Function()? onQuickTodosChanged;
  final Future<void> Function(Notebook?)? onJournalChanged;
  @override
  State<_LoadedMarkdownEditor> createState() => _MarkdownEditorPageState();
}

class _MarkdownEditorPageState extends State<_LoadedMarkdownEditor>
    with WidgetsBindingObserver {
  Future<void> _captureFlashcard(TextSelection selection) async {
    final text = _text.text;
    if (!selection.isValid ||
        selection.isCollapsed ||
        selection.end > text.length) {
      return;
    }
    final quote = selection.textInside(text);
    final line = '\n'.allMatches(text.substring(0, selection.start)).length + 1;
    try {
      if (!await _session.save() || !mounted) return;
      final deck = await captureFlashcard(
        context,
        repository: widget.repository,
        source: _session.note,
        selectedText: quote,
        anchor: 'line=$line',
      );
      if (deck != null && mounted) await showCapturedFlashcard(context, deck);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not create a flashcard from this selection.'),
          ),
        );
      }
    }
  }

  late MarkdownSession _session;
  late final TextEditingController _text;
  late final TextEditingController _title;
  final _focus = FocusNode();
  final _wikiKey = GlobalKey<WikiLinkSuggestionsState>();
  var _undo = UndoHistoryController();
  var _titleUndo = UndoHistoryController();
  final _titleFocus = FocusNode();
  final _scroll = ScrollController();
  final _previewKey = GlobalKey<MarkdownPreviewState>();
  final _find = TextEditingController(), _replacement = TextEditingController();
  final _findFocus = FocusNode(), _replacementFocus = FocusNode();
  bool _showFind = false, _finding = false;
  Timer? _findDebounce;
  int _findRevision = 0, _match = 0;
  List<TextRange> _sourceMatches = [];
  List<int> _previewMatches = [];
  int get _matchCount =>
      _source ? _sourceMatches.length : _previewMatches.length;
  List<Notebook> _notes = [], _backlinks = [];
  String? _outlineSource;
  Future<List<MarkdownHeading>>? _outlineHeadings;
  List<LinkedTaskGroup> _linkedTasks = [];
  Map<String, bool> _lastLinkedTaskStates = {};
  Future<void> _linkedSyncQueue = Future.value();
  bool _applyingPeerLinkedSync = false;
  String? _folder, _message;
  String _query = '';
  bool _showNotes = false, _source = false, _busy = false, _canPop = false;
  bool _showChrome = true;
  bool _showSidebar = true;
  double _sourceZoom = 1;
  double _readingZoom = 1;
  double get _activeZoom => _source ? _sourceZoom : _readingZoom;
  Timer? _zoomSave;
  final _pendingZoom = <String, double>{};

  void _persistZoom() {
    final preferences = widget.repository.catalog.displayPreferences;
    for (final entry in _pendingZoom.entries) {
      unawaited(
        preferences.set(entry.key, entry.value).catchError((Object _) {}),
      );
    }
    _pendingZoom.clear();
  }

  void _setZoom(double value) {
    final zoom = value.clamp(.7, 2.5);
    if (zoom == _activeZoom) return;
    setState(() {
      if (_source) {
        _sourceZoom = zoom;
      } else {
        _readingZoom = zoom;
      }
    });
    _pendingZoom[_source ? 'sourceZoom' : 'readingZoom'] = zoom;
    _zoomSave?.cancel();
    _zoomSave = Timer(const Duration(milliseconds: 250), _persistZoom);
  }

  Future<void> _restoreDisplay() async {
    final prefs = widget.repository.catalog.displayPreferences;
    await prefs.load();
    if (!mounted) return;
    setState(() {
      _sourceZoom = prefs.zoom('sourceZoom');
      _readingZoom = prefs.zoom('readingZoom');
      _showSidebar = prefs.flag('markdownSidebar', true);
    });
  }

  bool _leaving = false;
  bool _loadingNotes = true;
  int _loadGeneration = 0;
  bool _updating = false;
  Future<bool> Function()? _previousClose;
  late final Future<bool> Function() _closeHandler = _saveBeforeClose;
  Future<bool> _saveDocument() {
    _propagateEditedLinkedTasks();
    return _session.save();
  }

  Map<String, bool> _linkedTaskStates(String source) {
    final states = <String, bool>{};
    for (final task in linkedDocumentTasks(source)) {
      states.putIfAbsent(task.linkId, () => task.done);
    }
    return states;
  }

  void _enqueueLinkedSync(String linkId, bool done) {
    _linkedSyncQueue = _linkedSyncQueue
        .then((_) async {
          if (!await _session.save() || !mounted) return;
          final stage = done ? TodoStage.done : TodoStage.planned;
          if (FileGateway.syncLinkedTask case final sync?) {
            await sync(
              linkId,
              done,
              stage: stage,
              excludeNoteId: _session.note.id,
            );
          } else {
            await syncLinkedTaskStatus(
              widget.repository,
              linkId,
              done: done,
              stage: stage,
              excludeNoteId: _session.note.id,
            );
          }
          if (mounted) await _reload();
        })
        .catchError((Object _) {});
  }

  void _propagateEditedLinkedTasks() {
    if (_applyingPeerLinkedSync) return;
    final tasks = linkedDocumentTasks(_text.text);
    final current = <String, bool>{};
    for (final task in tasks) {
      final previous = _lastLinkedTaskStates[task.linkId];
      if (previous != null && task.done != previous) {
        current[task.linkId] = task.done;
      } else {
        current.putIfAbsent(task.linkId, () => task.done);
      }
    }
    final changed = <String, bool>{};
    for (final entry in current.entries) {
      final previous = _lastLinkedTaskStates[entry.key];
      if (previous != null && previous != entry.value) {
        changed[entry.key] = entry.value;
      }
    }
    _lastLinkedTaskStates = current;
    for (final entry in changed.entries) {
      final synced = syncDocumentTasksByLinkId(
        _text.text,
        entry.key,
        done: entry.value,
        stage: entry.value ? TodoStage.done : TodoStage.planned,
        previousModified: _session.note.modified,
      );
      if (synced != _text.text) {
        _updating = true;
        final offset = _text.selection.extentOffset.clamp(0, synced.length);
        _text.value = TextEditingValue(
          text: synced,
          selection: TextSelection.collapsed(offset: offset),
        );
        _session.update(_session.document.copy(source: synced));
        _updating = false;
      }
      _enqueueLinkedSync(entry.key, entry.value);
    }
  }

  Future<bool> _syncLinkedTaskFromPeer(
    String linkId,
    bool done, {
    TodoStage? stage,
    bool reopenCompleted = true,
  }) async {
    if (!mounted) return false;
    final updated = syncDocumentTasksByLinkId(
      _text.text,
      linkId,
      done: done,
      stage: stage,
      reopenCompleted: reopenCompleted,
      previousModified: _session.note.modified,
    );
    if (updated == _text.text) return true;
    _applyingPeerLinkedSync = true;
    try {
      final selection = _text.selection;
      final nextSelection = selection.isValid
          ? TextSelection(
              baseOffset: selection.baseOffset.clamp(0, updated.length),
              extentOffset: selection.extentOffset.clamp(0, updated.length),
              affinity: selection.affinity,
              isDirectional: selection.isDirectional,
            )
          : TextSelection.collapsed(offset: updated.length);
      _updating = true;
      _text.value = TextEditingValue(text: updated, selection: nextSelection);
      _session.update(_session.document.copy(source: updated));
      _lastLinkedTaskStates = _linkedTaskStates(updated);
      _updating = false;
      if (!await _session.save()) {
        throw FormatException(
          _session.error ?? 'Could not save the linked task.',
        );
      }
      if (mounted) await _reload();
      return true;
    } finally {
      _applyingPeerLinkedSync = false;
    }
  }

  bool _copySourceSelection() {
    final selection = _text.selection;
    if (!selection.isValid || selection.isCollapsed) return false;
    final result = copyLinkedMarkdownSelection(
      _text.text,
      selection.start,
      selection.end,
      generateId: LocalNotebookRepository.newId,
    );
    if (!result.linked) return false;
    unawaited(Clipboard.setData(ClipboardData(text: result.clipboard)));
    if (result.source != _text.text) {
      final reversed = selection.baseOffset > selection.extentOffset;
      final nextSelection = TextSelection(
        baseOffset: reversed ? result.selectionEnd : result.selectionStart,
        extentOffset: reversed ? result.selectionStart : result.selectionEnd,
      );
      _updating = true;
      _text.value = TextEditingValue(
        text: result.source,
        selection: nextSelection,
      );
      _session.update(_session.document.copy(source: result.source));
      _lastLinkedTaskStates = _linkedTaskStates(result.source);
      _updating = false;
    }
    return true;
  }

  void _copyPreviewTask(int offset) {
    if (_busy || _leaving) return;
    final result = copyLinkedDocumentTask(
      _text.text,
      offset,
      generateId: LocalNotebookRepository.newId,
    );
    unawaited(Clipboard.setData(ClipboardData(text: result.clipboard)));
    if (result.source != _text.text) {
      _updating = true;
      final cursor = _text.selection.extentOffset.clamp(
        0,
        result.source.length,
      );
      _text.value = TextEditingValue(
        text: result.source,
        selection: TextSelection.collapsed(offset: cursor),
      );
      _session.update(_session.document.copy(source: result.source));
      _lastLinkedTaskStates = _linkedTaskStates(result.source);
      _updating = false;
      unawaited(_session.save());
    }
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Copied linked to-do.')));
  }

  Future<void> _previewTaskAction(
    MarkdownTaskAction action,
    int offset,
    String label,
  ) async {
    if (_busy || _leaving) return;
    if (action == MarkdownTaskAction.copy) {
      _copyPreviewTask(offset);
      return;
    }
    final source = _text.text;
    final note = _session.note;
    final task = KnowledgeTask(
      note,
      offset,
      '\n'.allMatches(source.substring(0, offset)).length + 1,
      label,
      markdownRevision(source),
      documentTodo: documentTask(
        source,
        offset,
        label,
        fallback: note.modified,
      ),
    );
    if (action == MarkdownTaskAction.trackTime) {
      await _trackPreviewTask(task);
      return;
    }
    final plan = await showTodoDueDateDialog(
      context,
      task: task.text,
      initialDate: DateTime.tryParse(task.due ?? ''),
    );
    if (!mounted || plan == null || _leaving) return;
    await _run(() async {
      if (_text.text != source || _session.note.id != note.id) {
        throw const FormatException('The task changed. Open its menu again.');
      }
      final updated = planDocumentTask(
        source,
        offset,
        keepProject: true,
        due: plan.due == null ? null : journalDate(plan.due!),
      );
      await _saveTaskSource(updated);
      FileGateway.taskTimerChanged?.call(
        task,
        task.afterDocumentTimerEdit(updated, _session.note.modified),
      );
    });
  }

  Future<void> _trackPreviewTask(KnowledgeTask task) async {
    var current = task;
    final todo = ValueNotifier(task.todo!);
    try {
      await showTodoFocusTimer(
        context,
        todo: todo,
        onChanged: ({timer, workTime, countdown}) async {
          if (!mounted || _leaving) return null;
          final updated = await _applyTask(
            current.withTimer(
              timer: timer,
              workTime: workTime,
              countdown: countdown,
            ),
          );
          FileGateway.taskTimerChanged?.call(current, updated);
          if (updated != null) current = updated;
          return updated?.todo;
        },
        onComplete: () async {
          if (!mounted || _leaving) return false;
          await _applyTask(current);
          FileGateway.taskTimerChanged?.call(current, null);
          return true;
        },
      );
    } finally {
      todo.dispose();
    }
  }

  ShortcutAction? _commandFor(AppShortcut action) {
    if (_busy || _leaving) return null;
    final undo = _titleFocus.hasFocus ? _titleUndo : _undo;
    final findFocused = _findFocus.hasFocus || _replacementFocus.hasFocus;
    return switch (action) {
      AppShortcut.undo ||
      AppShortcut.redo ||
      AppShortcut.markdownBold ||
      AppShortcut.markdownItalic ||
      AppShortcut.markdownChecklist ||
      AppShortcut.markdownLink when !_source || findFocused => null,
      AppShortcut.markdownBold ||
      AppShortcut.markdownItalic ||
      AppShortcut.markdownChecklist ||
      AppShortcut.markdownLink when !_focus.hasFocus => null,
      AppShortcut.export => () => _export('markdown'),
      AppShortcut.undo => undo.undo,
      AppShortcut.redo => undo.redo,
      AppShortcut.zoomIn => () => _setZoom(_activeZoom + .1),
      AppShortcut.zoomOut => () => _setZoom(_activeZoom - .1),
      AppShortcut.resetZoom => () => _setZoom(1),
      AppShortcut.outline => _outline,
      AppShortcut.searchLibrary => _openFind,
      AppShortcut.toolbars => () => setState(() => _showChrome = !_showChrome),
      AppShortcut.markdownPreview => () => _setSource(!_source),
      AppShortcut.markdownBold => () => _insert('**', '**'),
      AppShortcut.markdownItalic => () => _insert('*', '*'),
      AppShortcut.markdownChecklist => () => _insert('\n- [ ] ', '\n', 'Task'),
      AppShortcut.markdownLink => _linkDialog,
      _ => null,
    };
  }

  Future<void> _setSource(bool source) async {
    setState(() => _source = source);
    if (_showFind) {
      _refreshFind();
      _findFocus.requestFocus();
    }
    if (source) {
      if (!_showFind) _focus.requestFocus();
    } else {
      _focus.unfocus();
      _titleFocus.unfocus();
      await _saveDocument();
      await _linkedSyncQueue;
      if (mounted) await _reload();
    }
  }

  void _openFind() {
    if (!_showFind) {
      setState(() => _showFind = true);
      _refreshFind();
    }
    _find.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _find.text.length,
    );
    _findFocus.requestFocus();
  }

  void _closeFind() {
    _findDebounce?.cancel();
    _findRevision++;
    _previewKey.currentState?.clearSearchHighlight();
    setState(() {
      _showFind = false;
      _finding = false;
      _sourceMatches = [];
      _previewMatches = [];
    });
    if (_source) _focus.requestFocus();
  }

  void _refreshFind({int? afterOffset}) {
    if (!_showFind) return;
    final revision = ++_findRevision;
    final query = _find.text;
    final source = _text.text;
    _findDebounce?.cancel();
    _previewKey.currentState?.clearSearchHighlight();
    setState(() {
      _finding = query.isNotEmpty;
      _sourceMatches = [];
      _previewMatches = [];
      _match = 0;
    });
    if (query.isEmpty) return;
    _findDebounce = Timer(const Duration(milliseconds: 140), () async {
      if (!mounted || revision != _findRevision) return;
      final editing = _source;
      final search = (query, source);
      final edited = !editing
          ? const <TextRange>[]
          : source.length < 16384
          ? _findInSource(search)
          : await compute(
              _findInSource,
              search,
              debugLabel: 'noter:find-source',
            );
      final rendered = editing
          ? const <int>[]
          : await _previewKey.currentState?.findText(query) ?? const <int>[];
      if (!mounted || revision != _findRevision || editing != _source) return;
      final next = afterOffset == null
          ? 0
          : edited.indexWhere((range) => range.start >= afterOffset);
      setState(() {
        _sourceMatches = edited;
        _previewMatches = rendered;
        _finding = false;
        _match = next < 0 ? 0 : next;
      });
      _revealMatch();
    });
  }

  void _moveMatch(int direction) {
    if (_matchCount == 0) return;
    setState(() => _match = (_match + direction) % _matchCount);
    _revealMatch();
  }

  void _revealMatch() {
    if (_matchCount == 0) return;
    if (!_source) {
      _previewKey.currentState?.revealSearchMatch(_previewMatches[_match]);
      return;
    }
    final range = _sourceMatches[_match];
    _text.selection = TextSelection(
      baseOffset: range.start,
      extentOffset: range.end,
    );
    final position = TextPosition(offset: range.start);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _showFind &&
          _source &&
          _text.selection.start == range.start) {
        _focus.context
            ?.findAncestorStateOfType<EditableTextState>()
            ?.bringIntoView(position);
      }
    });
  }

  Future<void> _replaceMatches({bool all = false}) async {
    if (!_source || _busy || _leaving || _sourceMatches.isEmpty) return;
    final replacement = _replacement.text;
    final ranges = all ? _sourceMatches : [_sourceMatches[_match]];
    final source = _text.text;
    final revision = _findRevision;
    final request = (source, replacement, ranges);
    final next = source.length < 16384
        ? _applyReplacements(request)
        : await compute(
            _applyReplacements,
            request,
            debugLabel: 'noter:replace-source',
          );
    if (!mounted ||
        revision != _findRevision ||
        source != _text.text ||
        !_source ||
        _busy ||
        _leaving) {
      return;
    }
    if (next == null) {
      setState(
        () => _message = 'The replacements would make this note too large.',
      );
      return;
    }
    final nextOffset = ranges.first.start + replacement.length;
    _text.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: nextOffset),
    );
    _refreshFind(afterOffset: nextOffset);
  }

  Widget _findBar() {
    final count = _matchCount;
    final matchStatus = _find.text.isEmpty
        ? ''
        : _finding
        ? 'Searching…'
        : count == 0
        ? 'No matches'
        : '${_match + 1} of $count';
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _find,
                    focusNode: _findFocus,
                    decoration: const InputDecoration(hintText: 'Find in note'),
                    textInputAction: TextInputAction.search,
                    onChanged: (_) => _refreshFind(),
                    onEditingComplete: () => _moveMatch(1),
                  ),
                ),
                IconButton(
                  tooltip: 'Previous match',
                  onPressed: count == 0 ? null : () => _moveMatch(-1),
                  icon: const Icon(Icons.keyboard_arrow_up),
                ),
                IconButton(
                  tooltip: 'Next match',
                  onPressed: count == 0 ? null : () => _moveMatch(1),
                  icon: const Icon(Icons.keyboard_arrow_down),
                ),
                IconButton(
                  tooltip: 'Close find',
                  onPressed: _closeFind,
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            if (matchStatus.isNotEmpty)
              Semantics(liveRegion: true, child: Text(matchStatus)),
            if (_source)
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _replacement,
                      focusNode: _replacementFocus,
                      decoration: const InputDecoration(
                        hintText: 'Replace with',
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: count == 0 || _busy || _leaving
                        ? null
                        : _replaceMatches,
                    child: const Text('Replace'),
                  ),
                  TextButton(
                    onPressed: count == 0 || _busy || _leaving
                        ? null
                        : () => _replaceMatches(all: true),
                    child: const Text('Replace all'),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Future<bool> _saveBeforeClose() async {
    final noteId = _session.note.id;
    final offset = !_source && _scroll.hasClients ? _scroll.offset : null;
    final saved = await _saveDocument();
    await _linkedSyncQueue;
    if (offset != null) {
      try {
        await widget.repository.catalog.readingPositions.saveMarkdown(
          noteId,
          offset,
        );
      } catch (_) {
        if (mounted) {
          setState(() => _message = 'Could not save the reading position.');
        }
      }
    }
    return saved;
  }

  Future<void> _restorePosition() async {
    final id = _session.note.id;
    final positions = widget.repository.catalog.readingPositions;
    await positions.load();
    await _previewKey.currentState?.ready;
    if (!mounted || id != _session.note.id || !_scroll.hasClients) return;
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || id != _session.note.id || !_scroll.hasClients) return;
    _scroll.jumpTo(
      positions.markdownOffset(id).clamp(0, _scroll.position.maxScrollExtent),
    );
  }

  @override
  void initState() {
    super.initState();
    _session = MarkdownSession(
      widget.note,
      widget.document,
      widget.repository,
      beforeAutosave: _propagateEditedLinkedTasks,
    )..addListener(_changed);
    _text = TextEditingController(text: _session.document.source)
      ..addListener(_edited);
    _lastLinkedTaskStates = _linkedTaskStates(_text.text);
    _focus.onKeyEvent = (_, event) {
      if (!HardwareKeyboard.instance.isControlPressed &&
          !HardwareKeyboard.instance.isMetaPressed &&
          !HardwareKeyboard.instance.isAltPressed &&
          !HardwareKeyboard.instance.isShiftPressed &&
          (_wikiKey.currentState?.handleKey(event) ?? false)) {
        return KeyEventResult.handled;
      }
      final keyboard = HardwareKeyboard.instance;
      if (event is KeyDownEvent &&
          (keyboard.isControlPressed || keyboard.isMetaPressed) &&
          !keyboard.isAltPressed &&
          !keyboard.isShiftPressed &&
          (event.logicalKey == LogicalKeyboardKey.keyC ||
              (keyboard.isControlPressed &&
                  event.logicalKey == LogicalKeyboardKey.insert)) &&
          !_busy &&
          !_leaving &&
          _text.selection.isValid &&
          !_text.selection.isCollapsed &&
          _copySourceSelection()) {
        return KeyEventResult.handled;
      }
      if (widget.tabController?.shortcuts == null &&
          (keyboard.isControlPressed || keyboard.isMetaPressed) &&
          !keyboard.isAltPressed) {
        final key = event.logicalKey;
        final zoomIn = [
          LogicalKeyboardKey.equal,
          LogicalKeyboardKey.add,
          LogicalKeyboardKey.numpadAdd,
        ].contains(key);
        final zoomOut = [
          LogicalKeyboardKey.minus,
          LogicalKeyboardKey.numpadSubtract,
        ].contains(key);
        final reset =
            key == LogicalKeyboardKey.digit0 ||
            key == LogicalKeyboardKey.numpad0;
        if (zoomIn || zoomOut || reset) {
          if (event is KeyDownEvent || event is KeyRepeatEvent) {
            _setZoom(reset ? 1 : _sourceZoom + (zoomIn ? .1 : -.1));
          }
          return KeyEventResult.handled;
        }
      }
      if (event.logicalKey != LogicalKeyboardKey.tab ||
          HardwareKeyboard.instance.isControlPressed ||
          HardwareKeyboard.instance.isAltPressed ||
          HardwareKeyboard.instance.isMetaPressed ||
          _busy ||
          _leaving) {
        return KeyEventResult.ignored;
      }
      if (event is KeyDownEvent || event is KeyRepeatEvent) {
        _text.value = indentMarkdown(
          _text.value,
          outdent: HardwareKeyboard.instance.isShiftPressed,
        );
      }
      return KeyEventResult.handled;
    };
    _title = TextEditingController(text: widget.note.title);
    _source =
        widget.initialAnchor == null &&
        (_text.text.isEmpty || _text.text == '- [ ] First task\n');
    _previousClose = FileGateway.beforeClose;
    if (widget.tabController case final tab?) {
      tab.attach(this, save: _saveBeforeClose, anchor: _anchor);
      tab.changeTask = _applyTask;
      tab.currentSource = () => _text.text;
      tab.syncLinkedTask = _syncLinkedTaskFromPeer;
      tab.refreshLinks = _reload;
      tab.commandFor = _commandFor;
      tab.refreshMetadata = () async {
        final notes = await widget.repository.list();
        if (!mounted) return;
        final current = notes.where((n) => n.id == _session.note.id);
        if (current.isNotEmpty) {
          final note = current.first;
          if (_session.dirty || _session.saving) return;
          final previous = _session.note;
          if (note.modified != previous.modified) {
            final document = await decodeMarkdownAsync(
              await widget.repository.load(note.id),
            );
            if (!mounted ||
                !identical(_session.note, previous) ||
                _session.dirty ||
                _session.saving) {
              return;
            }
            final offset = _text.selection.extentOffset.clamp(
              0,
              document.source.length,
            );
            _updating = true;
            _session.document = document;
            _text.value = TextEditingValue(
              text: document.source,
              selection: TextSelection.collapsed(offset: offset),
            );
            _title.text = note.title;
            _lastLinkedTaskStates = _linkedTaskStates(document.source);
            _updating = false;
          }
          _session.note = note;
          _changed();
          await _reload();
        }
      };
    } else {
      FileGateway.beforeClose = _closeHandler;
    }
    WidgetsBinding.instance.addObserver(this);
    _undo.addListener(_changed);
    _titleUndo.addListener(_changed);
    _titleFocus.addListener(_changed);
    _restoreDisplay();
    _reload();
    if (widget.initialAnchor case final anchor?) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _anchor(anchor);
      });
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _restorePosition();
      });
    }
  }

  void _changed() {
    if (mounted) {
      widget.tabController?.update(
        _session.note.title,
        _session.dirty || _session.saving,
      );
      setState(() {});
    }
  }

  void _edited() {
    if (!_updating && _text.text != _session.document.source) {
      _session.update(_session.document.copy(source: _text.text));
      if (_showFind) _refreshFind();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      unawaited(_saveBeforeClose());
    }
  }

  @override
  Future<AppExitResponse> didRequestAppExit() async =>
      widget.tabController != null || await _saveBeforeClose()
      ? AppExitResponse.exit
      : AppExitResponse.cancel;

  Future<void> _reload() async {
    final generation = ++_loadGeneration;
    if (mounted) setState(() => _loadingNotes = true);
    try {
      final notes = await widget.repository.list();
      final backlinks = await MarkdownLibrary(
        widget.repository,
      ).backlinks(_session.note);
      final linkedTasks = await findLinkedTaskGroups(
        widget.repository,
        _session.note,
        _text.text,
        openSources: FileGateway.openMarkdownSources?.call() ?? const {},
      );
      if (mounted && generation == _loadGeneration) {
        setState(() {
          _notes = notes;
          _backlinks = backlinks;
          _linkedTasks = linkedTasks;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(
          () => _message = 'Could not load links. ${actionErrorMessage(e)}',
        );
      }
    } finally {
      if (mounted && generation == _loadGeneration) {
        setState(() => _loadingNotes = false);
      }
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await action();
    } catch (e) {
      if (mounted) {
        setState(() => _message = 'Action failed. ${actionErrorMessage(e)}');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _leave() async {
    if (_busy || _leaving) return;
    setState(() => _leaving = true);
    if (!await _saveBeforeClose() || !mounted) {
      if (mounted) setState(() => _leaving = false);
      return;
    }
    if (widget.onLibrary != null) {
      await widget.onLibrary!();
      if (mounted) setState(() => _leaving = false);
      return;
    }
    setState(() => _canPop = true);
    Navigator.pop(context);
  }

  Future<void> _open(Notebook note, {String? anchor}) => _run(() async {
    if (!await _saveBeforeClose() || !mounted) return;
    final current = (await widget.repository.list())
        .where((n) => n.id == note.id)
        .toList();
    if (current.isEmpty) {
      throw const FormatException('The note was deleted.');
    }
    note = current.single;
    final location = anchor ?? '';
    final page = note.isPdf ? markdownPdfPage(location) : null;
    if (note.isPdf && location.isNotEmpty) {
      if (page == null) {
        throw const FormatException(
          'Use #page= followed by a positive page number for PDF links.',
        );
      }
      final bytes = await widget.repository.load(note.id);
      if (!mounted) return;
      final count = await markdownPdfPageCount(bytes);
      if (!mounted) return;
      if (page > count) {
        throw FormatException('PDF page $page does not exist ($count pages).');
      }
    }
    if (widget.onOpenNotebook != null) {
      await widget.onOpenNotebook!(note, anchor: anchor);
      return;
    }
    if (note.isMedia) {
      final bytes = await widget.repository.load(note.id);
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => MediaPage(
            name: note.title,
            bytes: bytes,
            format: note.mediaFormat!,
            note: note,
            repository: widget.repository,
          ),
        ),
      );
      return;
    }
    if (note.isPdf) {
      final bytes = await widget.repository.load(note.id);
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => EditorPage(
            note: note,
            bytes: bytes,
            repository: widget.repository,
            initialPage: page == null ? null : page - 1,
            initialQuery: markdownPdfQuote(location),
          ),
        ),
      );
      // The PDF editor owns the desktop close handler while its route is open.
      FileGateway.beforeClose = _closeHandler;
      await _reload();
      return;
    }
    if (note.isTodoList) {
      final bytes = await widget.repository.load(note.id);
      if (!mounted) return;
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => TodoListPage(
            note: note,
            bytes: bytes,
            repository: widget.repository,
            initialAnchor: location,
          ),
        ),
      );
      if (mounted) await _reload();
      return;
    }
    final document = await decodeMarkdownAsync(
      await widget.repository.load(note.id),
    );
    if (!mounted) return;
    _session.removeListener(_changed);
    _session.dispose();
    _session = MarkdownSession(
      note,
      document,
      widget.repository,
      beforeAutosave: _propagateEditedLinkedTasks,
    )..addListener(_changed);
    final oldUndo = _undo, oldTitleUndo = _titleUndo;
    oldUndo.removeListener(_changed);
    oldTitleUndo.removeListener(_changed);
    _undo = UndoHistoryController()..addListener(_changed);
    _titleUndo = UndoHistoryController()..addListener(_changed);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      oldUndo.dispose();
      oldTitleUndo.dispose();
    });
    _updating = true;
    _text.text = document.source;
    _title.text = note.title;
    _lastLinkedTaskStates = _linkedTaskStates(document.source);
    _updating = false;
    _source = false;
    setState(() {});
    await _reload();
    if (anchor != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _anchor(anchor));
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => _restorePosition());
    }
  });

  Future<void> _follow(String href) async {
    final uri = Uri.tryParse(href);
    if (uri == null) return;
    if (uri.scheme == 'https' || uri.scheme == 'http') {
      await _run(() async {
        if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
          throw const FormatException('Could not open the link.');
        }
      });
      return;
    }
    final asset = markdownAssetPath(uri);
    if (asset != null && _session.document.assets.containsKey(asset)) {
      final format = MediaFormat.of(p.extension(asset));
      if (format != null) {
        await Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (_) => MediaPage(
              name: p.basename(asset),
              bytes: _session.document.assets[asset]!,
              format: format,
              fullResolutionImage: true,
            ),
          ),
        );
        return;
      }
    }
    final note = MarkdownLibrary.target(_notes, _session.note, href);
    if (note == null) {
      setState(() => _message = 'Link target not found or unsupported: $href');
      return;
    }
    if (note.id == _session.note.id) {
      await _anchor(uri.fragment);
    } else {
      await _open(note, anchor: uri.fragment);
    }
  }

  Future<void> _anchor(String anchor) async {
    if (!mounted) return;
    if (anchor == 'edit:end') {
      setState(() => _source = true);
      _text.selection = TextSelection.collapsed(offset: _text.text.length);
      await WidgetsBinding.instance.endOfFrame;
      if (mounted) {
        if (_scroll.hasClients) _scroll.jumpTo(0);
        _focus.requestFocus();
      }
      return;
    }
    final line = int.tryParse(
      anchor.startsWith('line=') ? anchor.substring(5) : '',
    );
    if (line != null && line > 0 && widget.tabController != null) {
      if (_source) {
        setState(() => _source = false);
        _focus.unfocus();
        _titleFocus.unfocus();
      }
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      final found = await _previewKey.currentState?.scrollToSourceLine(line);
      if (!mounted || found == true) return;
    }
    if (line != null && line > 0) {
      setState(() => _source = true);
      var offset = 0;
      for (var i = 1; i < line; i++) {
        final next = _text.text.indexOf('\n', offset);
        if (next < 0) break;
        offset = next + 1;
      }
      final end = _text.text.indexOf('\n', offset);
      _text.selection = TextSelection(
        baseOffset: offset,
        extentOffset: end < 0 ? _text.text.length : end,
      );
      await WidgetsBinding.instance.endOfFrame;
      if (mounted) {
        if (_scroll.hasClients) _scroll.jumpTo(0);
        _focus.requestFocus();
      }
      return;
    }
    if (_source) {
      setState(() => _source = false);
      _focus.unfocus();
      _titleFocus.unfocus();
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
    }
    if (anchor == 'resume:reading') {
      await _restorePosition();
      return;
    }
    if (anchor.isEmpty) {
      if (_scroll.hasClients) _scroll.jumpTo(0);
      return;
    }
    final found = await _previewKey.currentState?.scrollToHeading(anchor);
    if (found != true && mounted) {
      setState(() => _message = 'Heading not found: $anchor');
    }
  }

  void _insert(
    String before, [
    String after = '',
    String placeholder = 'Text',
  ]) {
    final selection = _text.selection;
    final start = selection.isValid ? selection.start : _text.text.length;
    final end = selection.isValid ? selection.end : start;
    final selected = start == end
        ? placeholder
        : _text.text.substring(start, end);
    final replacement = '$before$selected$after';
    _text.value = TextEditingValue(
      text: _text.text.replaceRange(start, end, replacement),
      selection: TextSelection(
        baseOffset: start + before.length,
        extentOffset: start + before.length + selected.length,
      ),
    );
    setState(() => _source = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  void _insertLiteral(String value) {
    final selection = _text.selection;
    final start = selection.isValid ? selection.start : _text.text.length;
    final end = selection.isValid ? selection.end : start;
    _text.value = TextEditingValue(
      text: _text.text.replaceRange(start, end, value),
      selection: TextSelection.collapsed(offset: start + value.length),
    );
    setState(() => _source = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  Future<void> _mermaid() async {
    final original = _text.text;
    final range = _text.selection;
    final selected = range.isValid ? range.textInside(original) : '';
    final code = await editMermaid(context, selected);
    if (!mounted ||
        code == null ||
        _busy ||
        _leaving ||
        _text.text != original) {
      return;
    }
    if (range.isValid) _text.selection = range;
    final fence = _fence(code);
    _insertLiteral('\n${fence}mermaid\n$code\n$fence\n');
  }

  String _fence(String selected) {
    var length = 3;
    for (final match in RegExp(r'`+').allMatches(selected)) {
      if (match.group(0)!.length >= length) length = match.group(0)!.length + 1;
    }
    return '`' * length;
  }

  void _codeBlock() {
    final selection = _text.selection;
    final selected = selection.isValid && !selection.isCollapsed
        ? _text.text.substring(selection.start, selection.end)
        : '';
    final fence = _fence(selected);
    _insert('\n$fence\n', '\n$fence\n', 'Code');
  }

  void _removeActiveTimer(int offset) {
    final notify = FileGateway.taskTimerChanged;
    if (notify == null) return;
    final source = _text.text;
    final todo = documentTask(
      source,
      offset,
      '',
      fallback: _session.note.modified,
    );
    if (todo.timerStartedAt == null) return;
    final line = '\n'.allMatches(source.substring(0, offset)).length + 1;
    notify(
      KnowledgeTask(
        _session.note,
        offset,
        line,
        todo.text,
        markdownRevision(source),
        documentTodo: todo,
      ),
      null,
    );
  }

  Future<KnowledgeTask?> _applyTask(KnowledgeTask task) async {
    if (task.note.id != _session.note.id) {
      throw const FormatException('The task changed. Reload the list first.');
    }
    final edit = task.documentEdit(_text.text);
    await _saveTaskSource(edit.source);
    if (edit.linkId case final link?) {
      await task.syncDocumentPeers(widget.repository, link);
    }
    if (!task.changesTimer && mounted) await _reload();
    return task.returnsUpdatedTask
        ? task.afterDocumentTimerEdit(
            edit.source,
            _session.note.modified,
            updatedOffset: edit.offset,
          )
        : null;
  }

  Future<void> _saveTaskSource(String source) async {
    _updating = true;
    _text.text = source;
    _lastLinkedTaskStates = _linkedTaskStates(source);
    final saving = _session.saveDocument(
      _session.document.copy(source: source),
    );
    _updating = false;
    if (await saving) return;
    if (mounted && _text.text != _session.document.source) {
      _updating = true;
      _text.text = _session.document.source;
      _lastLinkedTaskStates = _linkedTaskStates(_text.text);
      _updating = false;
    }
    throw FormatException(_session.error ?? 'Could not save the task.');
  }

  Future<void> _knowledge(String section) async {
    if (!await _saveBeforeClose() || !mounted) return;
    final destination = await Navigator.push<KnowledgeDestination>(
      context,
      MaterialPageRoute(
        builder: (_) => KnowledgePage(
          repository: widget.repository,
          initialSection: section,
          shortcuts: widget.tabController?.shortcuts,
          onQuickTodosChanged: widget.onQuickTodosChanged,
          onJournalChanged: widget.onJournalChanged,
          onTaskPlanned: (note) async {
            if (mounted && note.id == _session.note.id) {
              _session.note = note;
              _changed();
            }
          },
          onChangeTask: (task) async {
            if (task.note.id == _session.note.id) {
              return _applyTask(task);
            } else if (FileGateway.changeKnowledgeTask != null) {
              return FileGateway.changeKnowledgeTask!(task);
            } else {
              return KnowledgeStore(widget.repository).changeTask(task);
            }
          },
        ),
      ),
    );
    if (!mounted) return;
    await FileGateway.refreshOpenDocuments?.call();
    final notes = await widget.repository.list();
    final current = notes.where((n) => n.id == _session.note.id);
    if (current.isNotEmpty) _session.note = current.first;
    await _reload();
    if (destination != null && mounted) {
      await _open(destination.note, anchor: destination.anchor);
    }
  }

  Future<void> _outline() => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Note navigation'),
      content: SizedBox(
        width: 400,
        height: 360,
        child: _outlineAndBacklinks(dismiss: () => Navigator.of(context).pop()),
      ),
    ),
  );

  Future<void> _insertTemplate({bool saveCurrent = false}) => _run(() async {
    final store = KnowledgeStore(widget.repository);
    await store.load();
    if (!mounted) return;
    if (saveCurrent) {
      final title = _session.note.title;
      final name = await askTemplateName(
        context,
        initial: title.length > 120 ? title.substring(0, 120) : title,
      );
      if (name == null || !mounted) return;
      final existing = store.templates
          .where(
            (template) => template.name.toLowerCase() == name.toLowerCase(),
          )
          .firstOrNull;
      if (existing != null) {
        final replace = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text('Update “${existing.name}”?'),
            content: const Text(
              'Replace the template with this file’s Markdown.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Update template'),
              ),
            ],
          ),
        );
        if (replace != true || !mounted) return;
      }
      final updated = MarkdownTemplate(
        existing?.id ?? LocalNotebookRepository.newId(),
        name,
        _text.text,
      );
      await store.updateSettings((settings) {
        settings.templates = [
          for (final template in settings.templates)
            template.id == updated.id ? updated : template,
          if (existing == null) updated,
        ];
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Markdown template saved.'),
            showCloseIcon: true,
          ),
        );
      }
      return;
    }
    final template = await showDialog<MarkdownTemplate>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Insert Markdown template'),
        children: [
          for (final t in store.templates)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, t),
              child: Text(t.name),
            ),
          if (store.templates.isEmpty)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('Create templates in More → Templates.'),
            ),
        ],
      ),
    );
    if (template != null && mounted) {
      _insertLiteral(template.render(DateTime.now(), _session.note.title));
    }
  });

  Future<void> _graphView() async {
    final note = await Navigator.push<Notebook>(
      context,
      MaterialPageRoute(
        builder: (_) => LibraryGraphPage(
          repository: widget.repository,
          sourceOverrides: {_session.note.id: _text.text},
          focusNoteId: _session.note.id,
        ),
      ),
    );
    if (note != null && mounted) await _open(note);
  }

  Future<void> _organize() async {
    final note = await showDialog<Notebook>(
      context: context,
      builder: (_) =>
          OrganizeDialog(note: _session.note, repository: widget.repository),
    );
    if (note != null && mounted) {
      _session.organize(note);
      if (await _saveBeforeClose() && mounted) await _reload();
    }
  }

  Future<(String, String)?> _pdfPageLink(Notebook note) async {
    try {
      final bytes = await widget.repository.load(note.id);
      if (!mounted) return null;
      final count = await markdownPdfPageCount(bytes);
      if (!mounted) return null;
      final form = GlobalKey<FormState>();
      var page = '1';
      return await showDialog<(String, String)>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text('Link to PDF page: ${note.title}'),
          content: Form(
            key: form,
            child: TextFormField(
              initialValue: page,
              autofocus: true,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: InputDecoration(
                labelText: 'Page number',
                helperText: '1–$count',
              ),
              onChanged: (value) => page = value,
              validator: (value) {
                final number = int.tryParse(value ?? '');
                return number == null || number < 1 || number > count
                    ? 'Enter a page from 1 to $count.'
                    : null;
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                if (form.currentState!.validate()) {
                  final number = int.parse(page);
                  Navigator.pop(context, (
                    '${note.title} · Page $number',
                    Uri.parse(
                      MarkdownLibrary.linkTo(_session.note, note),
                    ).replace(fragment: 'page=$number').toString(),
                  ));
                }
              },
              child: const Text('Insert page link'),
            ),
          ],
        ),
      );
    } catch (error) {
      if (mounted) {
        setState(
          () => _message =
              'Could not load PDF pages. ${actionErrorMessage(error)}',
        );
      }
      return null;
    }
  }

  Future<(String, String)?> _headingLink(Notebook note) async {
    try {
      final source = note.id == _session.note.id
          ? _text.text
          : (await decodeMarkdownAsync(
              await widget.repository.load(note.id),
            )).source;
      final headings = markdownHeadingTargets(source);
      if (!mounted) return null;
      return await showDialog<(String, String)>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Link to heading: ${note.title}'),
          content: SizedBox(
            width: 400,
            height: 320,
            child: headings.isEmpty
                ? const Center(child: Text('This note has no headings yet.'))
                : ListView.builder(
                    itemCount: headings.length,
                    itemBuilder: (context, index) {
                      final heading = headings[index];
                      final base = note.id == _session.note.id
                          ? ''
                          : MarkdownLibrary.linkTo(_session.note, note);
                      final href = Uri.parse(
                        base,
                      ).replace(fragment: heading.slug).toString();
                      return ListTile(
                        title: Text(heading.title),
                        subtitle: Text('H${heading.level} · #${heading.slug}'),
                        onTap: () =>
                            Navigator.pop(context, (heading.title, href)),
                      );
                    },
                  ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
          ],
        ),
      );
    } catch (error) {
      if (mounted) {
        setState(
          () => _message =
              'Could not load headings. ${actionErrorMessage(error)}',
        );
      }
      return null;
    }
  }

  Future<void> _linkDialog() async {
    final url = TextEditingController();
    final label = TextEditingController();
    String query = '';
    String? urlError;
    final result = await showDialog<(String, String)>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) {
          final matches = _notes
              .where(
                (note) => note.title.toLowerCase().contains(
                  query.trim().toLowerCase(),
                ),
              )
              .take(13)
              .toList();
          void insertWebLink() {
            final uri = Uri.tryParse(url.text.trim());
            if (uri == null ||
                !const {'https', 'http'}.contains(uri.scheme) ||
                uri.host.isEmpty) {
              update(
                () => urlError =
                    'Enter a valid address beginning with https:// or http://.',
              );
              return;
            }
            Navigator.pop(context, (
              label.text.trim().isEmpty ? uri.toString() : label.text.trim(),
              uri.toString(),
            ));
          }

          return AlertDialog(
            scrollable: true,
            title: const Text('Insert link'),
            content: SizedBox(
              width: 400,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: label,
                    decoration: const InputDecoration(labelText: 'Link text'),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: url,
                    keyboardType: TextInputType.url,
                    onSubmitted: (_) => insertWebLink(),
                    onChanged: (_) {
                      if (urlError != null) update(() => urlError = null);
                    },
                    decoration: InputDecoration(
                      labelText: 'Web address (https://…)',
                      errorText: urlError,
                    ),
                  ),
                  const Divider(height: 24),
                  TextField(
                    decoration: const InputDecoration(labelText: 'Find note'),
                    onChanged: (v) => update(() => query = v),
                  ),
                  const SizedBox(height: 8),
                  ListTile(
                    leading: const Icon(Icons.segment),
                    title: const Text('Heading in this note'),
                    onTap: () async {
                      final result = await _headingLink(_session.note);
                      if (result != null && context.mounted) {
                        Navigator.pop(context, result);
                      }
                    },
                  ),
                  for (final note in matches.take(12))
                    ListTile(
                      dense: true,
                      title: Text(note.title),
                      subtitle: Text(
                        note.isMedia
                            ? note.mediaFormat!.kindLabel
                            : note.isMarkdown
                            ? 'Markdown'
                            : 'PDF / handwriting',
                      ),
                      trailing: note.isMedia
                          ? null
                          : note.isMarkdown
                          ? IconButton(
                              tooltip: 'Link to heading in ${note.title}',
                              icon: const Icon(Icons.segment),
                              onPressed: () async {
                                final result = await _headingLink(note);
                                if (result != null && context.mounted) {
                                  Navigator.pop(context, result);
                                }
                              },
                            )
                          : IconButton(
                              tooltip: 'Link to page in ${note.title}',
                              icon: const Icon(Icons.find_in_page_outlined),
                              onPressed: () async {
                                final result = await _pdfPageLink(note);
                                if (result != null && context.mounted) {
                                  Navigator.pop(context, result);
                                }
                              },
                            ),
                      onTap: () => Navigator.pop(context, (
                        note.title,
                        MarkdownLibrary.linkTo(_session.note, note),
                      )),
                    ),
                  if (matches.length > 12)
                    const Padding(
                      padding: EdgeInsets.all(8),
                      child: Text('Refine your search to find more notes.'),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: insertWebLink,
                child: const Text('Insert web link'),
              ),
            ],
          );
        },
      ),
    );
    // Dialog disposal finishes after the exit animation.
    await Future<void>.delayed(const Duration(milliseconds: 250));
    url.dispose();
    label.dispose();
    if (result != null && mounted) {
      final selection = _text.selection;
      final selected = selection.isValid && !selection.isCollapsed
          ? _text.text.substring(selection.start, selection.end)
          : result.$1;
      _insertLiteral('[${markdownLabel(selected)}](<${result.$2}>)');
    }
  }

  Future<void> _attachMedia() => _run(() async {
    if (!await _saveDocument() || !mounted) return;
    final media = await acquireMedia(
      context,
      limit: MarkdownDocument.maxAssetBytes,
    );
    if (media == null) return;
    final (document, path) = await addMarkdownAttachmentAsync(
      _session.document,
      media.bytes,
      media.format.extension,
    );
    if (!mounted) return;
    _session.update(document.copy(source: _text.text));
    final label = markdownLabel(p.basenameWithoutExtension(media.name));
    _insertLiteral('${media.format.kind == 'image' ? '!' : ''}[$label]($path)');
    if (await _saveDocument()) await media.release();
  });

  void _exportFeedback(String message) => ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(message), showCloseIcon: true));

  Future<void> _export(String kind) => _run(() async {
    if (kind == 'rescue') {
      final saved = await _saveDocument();
      final bytes = saved
          ? await widget.repository.exportArchive(_session.note)
          : await LocalNotebookRepository.encodeAsync(
              _session.note.copy(
                folderName: widget.repository.catalog.folderName(
                  _session.note.folderId,
                ),
              ),
              await encodeMarkdownAsync(_session.document),
            );
      final path = await FileGateway().save(
        FileGateway.exportName(_session.note.title, 'noter'),
        bytes,
        'application/zip',
      );
      if (mounted && path) {
        _exportFeedback('Notixer archive exported.');
      }
      return;
    }
    if (!await _saveDocument()) return;
    final bytes = kind == 'bundle'
        ? await MarkdownLibrary(widget.repository).exportBundle(_session.note)
        : Uint8List.fromList(utf8.encode(_text.text));
    final saved = await FileGateway().save(
      kind == 'bundle'
          ? '${_session.note.id}-markdown.zip'
          : FileGateway.exportName(_session.note.title, 'md'),
      bytes,
      kind == 'bundle' ? 'application/zip' : 'text/markdown',
    );
    if (saved && mounted) {
      _exportFeedback(
        kind == 'bundle'
            ? 'Markdown exported with linked notes and images.'
            : 'Markdown exported. Use ZIP export for local images and linked notes.',
      );
    }
  });

  Future<void> _newNote() => _run(() async {
    if (!await _saveDocument() || !mounted) return;
    final title = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('New Markdown note'),
        content: TextField(
          controller: title,
          autofocus: true,
          maxLength: 120,
          decoration: const InputDecoration(labelText: 'Title'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, title.text.trim()),
            child: const Text('Create'),
          ),
        ],
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 250));
    title.dispose();
    if (result == null || !mounted) return;
    final note = await MarkdownLibrary(
      widget.repository,
    ).create(result.isEmpty ? 'Markdown note' : result);
    await _reload();
    // End the current operation before opening through the guarded navigator.
    if (mounted) {
      setState(() => _busy = false);
      await _open(note);
      if (mounted) setState(() => _source = true);
    }
  });

  Future<Notebook> _createWikiNote(String title) async {
    if (_busy || _leaving) throw StateError('Another action is in progress.');
    setState(() => _busy = true);
    try {
      final notes = await widget.repository.list();
      final existing = notes
          .where((note) => note.title.toLowerCase() == title.toLowerCase())
          .toList();
      if (existing.length > 1) {
        throw StateError('Several notes already have this title.');
      }
      final note =
          existing.singleOrNull ??
          await MarkdownLibrary(widget.repository).create(title);
      if (mounted) {
        setState(() => _notes = existing.isEmpty ? [...notes, note] : notes);
      }
      return note;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _shortcutTooltip(String label, AppShortcut action, String fallback) =>
      widget.tabController?.shortcuts?.tooltip(label, action) ??
      '$label ($fallback)';

  Widget _toolbarContents() {
    final undo = _titleFocus.hasFocus ? _titleUndo : _undo;
    Widget tool(String label, IconData icon, VoidCallback? action) =>
        IconButton(
          tooltip: label,
          onPressed: _busy || _leaving ? null : action,
          icon: Icon(icon, size: 18),
        );
    return ListView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      children: [
        ...[
          tool(
            _shortcutTooltip('Zoom out', AppShortcut.zoomOut, 'Ctrl+-'),
            Icons.text_decrease,
            () => _setZoom(_activeZoom - .1),
          ),
          Tooltip(
            message: _shortcutTooltip(
              _source ? 'Reset editor zoom' : 'Reset reading zoom',
              AppShortcut.resetZoom,
              'Ctrl+0',
            ),
            child: TextButton(
              onPressed: () => _setZoom(1),
              child: Text('${(_activeZoom * 100).round()}%'),
            ),
          ),
          tool(
            _shortcutTooltip('Zoom in', AppShortcut.zoomIn, 'Ctrl++'),
            Icons.text_increase,
            () => _setZoom(_activeZoom + .1),
          ),
          const ToolbarSeparator(),
        ],
        tool('Outline and backlinks', Icons.list_alt_outlined, _outline),
        if (!_source && widget.tabController != null) ...[
          tool('Local graph', Icons.hub_outlined, _graphView),
        ] else ...[
          tool(
            _shortcutTooltip('Undo', AppShortcut.undo, 'Ctrl+Z'),
            Icons.undo,
            undo.value.canUndo ? undo.undo : null,
          ),
          tool(
            _shortcutTooltip('Redo', AppShortcut.redo, 'Ctrl+Shift+Z'),
            Icons.redo,
            undo.value.canRedo ? undo.redo : null,
          ),
          const ToolbarSeparator(),
          tool('Heading', Icons.title, () => _insert('\n## ', '\n', 'Heading')),
          tool('Bold', Icons.format_bold, () => _insert('**', '**')),
          tool('Italic', Icons.format_italic, () => _insert('*', '*')),
          const ToolbarSeparator(),
          tool(
            'Bullet list',
            Icons.format_list_bulleted,
            () => _insert('\n- ', '\n', 'List item'),
          ),
          tool(
            'Checklist',
            Icons.checklist,
            () => _insert('\n- [ ] ', '\n', 'Task'),
          ),
          tool(
            'Quote',
            Icons.format_quote,
            () => _insert('\n> ', '\n', 'Quote'),
          ),
          tool('Insert link', Icons.link, _linkDialog),
          tool('Add attachment', Icons.attach_file, _attachMedia),
          tool('Code', Icons.code, () => _insert('`', '`')),
          tool(
            'Code block',
            Icons.integration_instructions_outlined,
            _codeBlock,
          ),
          tool('Mermaid diagram', Icons.account_tree_outlined, _mermaid),
          if (widget.tabController != null)
            tool(
              'Insert template',
              Icons.dashboard_customize_outlined,
              _insertTemplate,
            ),
        ],
      ],
    );
  }

  Widget _toolbar() => WorkspaceToolbar(child: _toolbarContents());

  Widget _backlinkFooter() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 28),
        const Divider(),
        Text('Linked from', style: Theme.of(context).textTheme.titleSmall),
        if (_backlinks.isEmpty)
          Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
              'No backlinks yet.',
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        for (final note in _backlinks)
          TextButton.icon(
            onPressed: () => _open(note, anchor: ''),
            icon: const Icon(Icons.link, size: 16),
            label: Text(note.title),
          ),
        if (_linkedTasks.isNotEmpty) ...[
          const SizedBox(height: 20),
          const Divider(),
          Text('Linked to-dos', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 8),
          for (final group in _linkedTasks)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        group.done
                            ? Icons.check_box_outlined
                            : Icons.check_box_outline_blank,
                        size: 16,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          group.text.isEmpty ? '(Empty task)' : group.text,
                          style: TextStyle(
                            decoration: group.done
                                ? TextDecoration.lineThrough
                                : null,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      for (final occurrence in group.others)
                        TextButton.icon(
                          onPressed: () =>
                              _open(occurrence.note, anchor: occurrence.anchor),
                          icon: const Icon(Icons.checklist_outlined, size: 16),
                          label: Text(
                            '${occurrence.note.title} · Line ${occurrence.line}',
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
        ],
      ],
    );
  }

  Widget _outlineAndBacklinks({VoidCallback? dismiss}) {
    final source = _text.text;
    if (source != _outlineSource) {
      _outlineSource = source;
      _outlineHeadings = Future.delayed(const Duration(milliseconds: 160), () {
        if (!mounted || _outlineSource != source) return <MarkdownHeading>[];
        return compute(markdownHeadingTargets, source);
      });
    }
    return DefaultTabController(
      length: 2,
      child: Column(
        children: [
          const TabBar(
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            labelPadding: EdgeInsets.symmetric(horizontal: 12),
            tabs: [
              Tab(text: 'Outline'),
              Tab(text: 'Backlinks'),
            ],
          ),
          Expanded(
            child: TabBarView(
              children: [
                FutureBuilder<List<MarkdownHeading>>(
                  future: _outlineHeadings,
                  builder: (context, snapshot) {
                    if (snapshot.hasError) {
                      return const Center(
                        child: Text('Could not load headings.'),
                      );
                    }
                    final headings = snapshot.data;
                    if (headings == null) return const SizedBox.shrink();
                    if (headings.isEmpty) {
                      return const Center(child: Text('No headings yet.'));
                    }
                    return ListView.builder(
                      primary: false,
                      itemCount: headings.length,
                      itemBuilder: (context, index) {
                        final heading = headings[index];
                        return ListTile(
                          contentPadding: EdgeInsetsDirectional.only(
                            start: 12 + (heading.level - 1) * 8.0,
                            end: 12,
                          ),
                          title: Text(
                            heading.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: () {
                            dismiss?.call();
                            unawaited(_anchor(heading.slug));
                          },
                        );
                      },
                    );
                  },
                ),
                if (_backlinks.isEmpty)
                  const Center(child: Text('No backlinks yet.'))
                else
                  ListView.builder(
                    primary: false,
                    itemCount: _backlinks.length,
                    itemBuilder: (context, index) {
                      final note = _backlinks[index];
                      return ListTile(
                        leading: const Icon(Icons.link),
                        title: Text(
                          note.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onTap: () {
                          dismiss?.call();
                          unawaited(_open(note, anchor: ''));
                        },
                      );
                    },
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _documentSidebar() => WorkspaceSidebar(
    child: Material(
      type: MaterialType.transparency,
      child: _outlineAndBacklinks(),
    ),
  );

  void _toggleSidebar() {
    setState(() => _showSidebar = !_showSidebar);
    unawaited(
      widget.repository.catalog.displayPreferences
          .set('markdownSidebar', _showSidebar)
          .catchError((Object _) {}),
    );
  }

  void _toggleNoteList(bool desktop) {
    if (desktop) {
      setState(() => _showNotes = !_showNotes);
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => StatefulBuilder(
        builder: (context, update) {
          final height = MediaQuery.sizeOf(context).height * .7;
          return SizedBox(
            height: height,
            child: Column(
              children: [
                SizedBox(
                  height: (height * .4).clamp(0, 200).toDouble(),
                  child: _rail(
                    refresh: () => update(() {}),
                    closeOnCreate: true,
                  ),
                ),
                Expanded(
                  child: _list(refresh: () => update(() {}), closeOnTap: true),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _list({VoidCallback? refresh, bool closeOnTap = false}) {
    final notes = _notes.where(
      (n) =>
          (!n.isArchivedSettingsConflict ||
              _folder != null ||
              _query.isNotEmpty) &&
          (_folder == null || n.folderId == _folder) &&
          n.title.toLowerCase().contains(_query.toLowerCase()),
    );
    return WorkspaceSidebar(
      child: Material(
        color: Theme.of(context).colorScheme.surface,
        child: Column(
          children: [
            Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'Files',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: TextField(
                decoration: const InputDecoration(
                  hintText: 'Search file titles',
                  prefixIcon: Icon(Icons.search),
                ),
                onChanged: (value) {
                  setState(() => _query = value);
                  refresh?.call();
                },
              ),
            ),
            const SizedBox(height: 12),
            Expanded(
              child: ListView(
                children: [
                  for (final note in notes)
                    ListTile(
                      selected: note.id == _session.note.id,
                      selectedTileColor: Theme.of(
                        context,
                      ).colorScheme.primaryContainer,
                      dense: NoterTheme.desktopControls(context),
                      leading: Icon(
                        note.isMedia
                            ? Icons.perm_media_outlined
                            : note.isTodoList
                            ? Icons.checklist_outlined
                            : note.isMarkdown
                            ? Icons.description_outlined
                            : Icons.picture_as_pdf_outlined,
                        size: 18,
                      ),
                      title: Text(
                        note.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: DocumentTypeBadge(
                            note.isMedia
                                ? note.mediaFormat!.kindLabel
                                : note.isTodoList
                                ? 'To-do list'
                                : note.isMarkdown
                                ? 'Markdown'
                                : 'PDF / handwriting',
                          ),
                        ),
                      ),
                      onTap: _busy
                          ? null
                          : () {
                              if (closeOnTap) Navigator.pop(context);
                              _open(note);
                            },
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _rail({VoidCallback? refresh, bool closeOnCreate = false}) =>
      WorkspaceSidebar(
        child: Material(
          color: Theme.of(context).colorScheme.surface,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              const Padding(
                padding: EdgeInsets.all(12),
                child: Text(
                  'Notixer',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
                ),
              ),
              FilledButton.icon(
                onPressed: _busy
                    ? null
                    : () {
                        if (closeOnCreate) Navigator.pop(context);
                        _newNote();
                      },
                icon: const Icon(Icons.add),
                label: const Text('New Markdown note'),
              ),
              const SizedBox(height: 16),
              ListTile(
                title: const Text('All files'),
                leading: const Icon(Icons.grid_view_outlined),
                selected: _folder == null,
                onTap: () {
                  setState(() {
                    _folder = null;
                    _showNotes = true;
                  });
                  refresh?.call();
                },
              ),
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  'FOLDERS',
                  style: TextStyle(fontSize: 11, letterSpacing: 1.5),
                ),
              ),
              for (final folder in widget.repository.catalog.folders)
                ListTile(
                  title: Text(folder.name),
                  leading: const Icon(Icons.folder_outlined),
                  selected: _folder == folder.id,
                  onTap: () {
                    setState(() {
                      _folder = folder.id;
                      _showNotes = true;
                    });
                    refresh?.call();
                  },
                ),
              const Divider(),
              TextButton.icon(
                onPressed: _leave,
                icon: const Icon(Icons.arrow_back),
                label: Text(widget.backLabel),
              ),
            ],
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => MarkdownZoomSurface(
    enabled: !_source,
    zoom: _readingZoom,
    useDefaultShortcuts: widget.tabController?.shortcuts == null,
    onChanged: _setZoom,
    child: CallbackShortcuts(
      bindings: {
        if (_showFind)
          const SingleActivator(LogicalKeyboardKey.escape): _closeFind,
        if (widget.tabController?.shortcuts == null) ...{
          const SingleActivator(LogicalKeyboardKey.keyF, control: true):
              _openFind,
          const SingleActivator(LogicalKeyboardKey.keyF, meta: true): _openFind,
          const SingleActivator(LogicalKeyboardKey.keyS, control: true): () =>
              _saveDocument(),
          const SingleActivator(LogicalKeyboardKey.keyS, meta: true): () =>
              _saveDocument(),
        },
      },
      child: PopScope(
        canPop: widget.tabController != null || _canPop,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && widget.tabController == null) _leave();
        },
        child: LayoutBuilder(
          builder: (context, constraints) {
            final phone = NoterTheme.mobileLayout(constraints.maxWidth);
            final desktop =
                constraints.maxWidth >= 1000 &&
                NoterTheme.desktopControls(context);
            final inset = phone ? 18.0 : 36.0;
            final paper = Padding(
              padding: EdgeInsets.fromLTRB(
                phone ? 0 : 36,
                0,
                phone ? 0 : 36,
                0,
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: ColoredBox(
                    color: Theme.of(context).colorScheme.surface,
                    child: CustomScrollView(
                      controller: _scroll,
                      slivers: [
                        SliverPadding(
                          padding: EdgeInsets.fromLTRB(
                            inset,
                            phone ? 24 : 68,
                            inset,
                            0,
                          ),
                          sliver: SliverToBoxAdapter(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                const Align(
                                  alignment: Alignment.centerLeft,
                                  child: DocumentTypeBadge('Markdown'),
                                ),
                                const SizedBox(height: 16),
                                TextField(
                                  key: const ValueKey('markdown-title'),
                                  controller: _title,
                                  undoController: _titleUndo,
                                  focusNode: _titleFocus,
                                  readOnly: !_source || _busy || _leaving,
                                  maxLength: 120,
                                  minLines: 1,
                                  maxLines: null,
                                  inputFormatters: [
                                    FilteringTextInputFormatter
                                        .singleLineFormatter,
                                  ],
                                  style: Theme.of(context)
                                      .textTheme
                                      .headlineMedium
                                      ?.copyWith(
                                        fontSize: 30,
                                        height: 1.3,
                                        fontWeight: FontWeight.w500,
                                      ),
                                  decoration: const InputDecoration(
                                    hintText: 'Title',
                                    border: InputBorder.none,
                                    enabledBorder: InputBorder.none,
                                    focusedBorder: InputBorder.none,
                                    filled: false,
                                    isDense: true,
                                    contentPadding: EdgeInsets.zero,
                                    counterText: '',
                                  ),
                                  onChanged: (value) => _session.rename(
                                    value.trim().isEmpty
                                        ? 'Markdown note'
                                        : value.trim(),
                                  ),
                                ),
                                const SizedBox(height: 20),
                                Offstage(
                                  offstage: !_source,
                                  child: SizedBox(
                                    height: (constraints.maxHeight - 240).clamp(
                                      300.0,
                                      900.0,
                                    ),
                                    child: WikiLinkSuggestions(
                                      key: _wikiKey,
                                      controller: _text,
                                      note: _session.note,
                                      notes: _notes,
                                      repository: widget.repository,
                                      focusNode: _focus,
                                      onCreateNote: _createWikiNote,
                                      child: TextField(
                                        key: const ValueKey('markdown-source'),
                                        controller: _text,
                                        undoController: _undo,
                                        readOnly: _busy || _leaving,
                                        focusNode: _focus,
                                        maxLines: null,
                                        expands: true,
                                        keyboardType: TextInputType.multiline,
                                        contextMenuBuilder:
                                            (context, editableTextState) {
                                              final items = editableTextState
                                                  .contextMenuButtonItems
                                                  .map((item) {
                                                    if (item.type !=
                                                        ContextMenuButtonType
                                                            .copy) {
                                                      return item;
                                                    }
                                                    return ContextMenuButtonItem(
                                                      label: item.label,
                                                      type: item.type,
                                                      onPressed: () {
                                                        if (_copySourceSelection()) {
                                                          editableTextState
                                                              .hideToolbar();
                                                        } else {
                                                          item.onPressed
                                                              ?.call();
                                                        }
                                                      },
                                                    );
                                                  })
                                                  .toList();
                                              final selection = _text.selection;
                                              if (selection.isValid &&
                                                  !selection.isCollapsed) {
                                                items.add(
                                                  ContextMenuButtonItem(
                                                    label: 'Create flashcard',
                                                    onPressed: () {
                                                      editableTextState
                                                          .hideToolbar();
                                                      unawaited(
                                                        _captureFlashcard(
                                                          selection,
                                                        ),
                                                      );
                                                    },
                                                  ),
                                                );
                                              }
                                              return AdaptiveTextSelectionToolbar.buttonItems(
                                                anchors: editableTextState
                                                    .contextMenuAnchors,
                                                buttonItems: items,
                                              );
                                            },
                                        decoration: const InputDecoration(
                                          hintText: 'Write your note …',
                                          border: InputBorder.none,
                                          enabledBorder: InputBorder.none,
                                          focusedBorder: InputBorder.none,
                                          filled: false,
                                          contentPadding: EdgeInsets.zero,
                                        ),
                                        style: TextStyle(
                                          fontFamily: 'monospace',
                                          height: 1.7,
                                          fontSize: 14 * _sourceZoom,
                                          color: Theme.of(
                                            context,
                                          ).colorScheme.onSurface,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        if (!_source) ...[
                          SliverPadding(
                            padding: EdgeInsets.symmetric(horizontal: inset),
                            sliver: MarkdownPreview(
                              key: _previewKey,
                              zoom: _readingZoom,
                              document: _session.document,
                              scrollController: _scroll,
                              onFollow: _follow,
                              onTaskAction: _previewTaskAction,
                              onToggle: (offset, checked) {
                                if (_busy || _leaving) return;
                                if (checked) _removeActiveTimer(offset);
                                final linkId = documentTaskLinkId(
                                  _text.text,
                                  offset,
                                );
                                var updated = updateDocumentTask(
                                  _text.text,
                                  offset,
                                  done: checked,
                                );
                                if (linkId != null) {
                                  updated = syncDocumentTasksByLinkId(
                                    updated,
                                    linkId,
                                    done: checked,
                                    stage: checked
                                        ? TodoStage.done
                                        : TodoStage.planned,
                                  );
                                }
                                _text.text = updated;
                                _lastLinkedTaskStates = _linkedTaskStates(
                                  updated,
                                );
                                if (linkId != null) {
                                  _enqueueLinkedSync(linkId, checked);
                                }
                              },
                            ),
                          ),
                          SliverPadding(
                            padding: EdgeInsets.fromLTRB(inset, 0, inset, 48),
                            sliver: SliverToBoxAdapter(
                              child: _backlinkFooter(),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            );
            return Scaffold(
              backgroundColor: phone
                  ? Theme.of(context).colorScheme.surface
                  : Theme.of(context).colorScheme.surfaceContainerHighest,
              appBar: !_showChrome
                  ? null
                  : AppBar(
                      toolbarHeight: NoterTheme.headerHeight(context),
                      leadingWidth: DocumentTabsChrome.leadingWidth(context),
                      leading: DocumentNavigation(
                        child: IconButton(
                          tooltip: widget.backLabel,
                          icon: const Icon(Icons.arrow_back),
                          onPressed: _leave,
                        ),
                      ),
                      titleSpacing: 0,
                      title: Row(
                        children: [
                          if (desktop)
                            IconButton(
                              tooltip: widget.tabController != null
                                  ? (_showSidebar
                                        ? 'Hide sidebar'
                                        : 'Show sidebar')
                                  : (_showSidebar
                                        ? 'Hide folders'
                                        : 'Show folders'),
                              isSelected: _showSidebar,
                              icon: Icon(
                                widget.tabController != null
                                    ? Icons.view_sidebar_outlined
                                    : Icons.folder_outlined,
                              ),
                              selectedIcon: Icon(
                                widget.tabController != null
                                    ? Icons.view_sidebar
                                    : Icons.folder_open_outlined,
                              ),
                              onPressed: _toggleSidebar,
                            ),
                          if (!desktop || widget.tabController == null)
                            IconButton(
                              tooltip: desktop && _showNotes
                                  ? 'Hide file list'
                                  : 'Show file list',
                              isSelected: desktop ? _showNotes : null,
                              icon: const Icon(Icons.file_copy_outlined),
                              selectedIcon: const Icon(Icons.file_copy),
                              onPressed: () => _toggleNoteList(desktop),
                            ),
                          if (!DocumentTabsChrome.visible(context)) ...[
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _session.note.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ],
                      ),
                      actions: [
                        IconButton(
                          tooltip: 'Hide toolbars',
                          onPressed: () => setState(() => _showChrome = false),
                          icon: const Icon(Icons.fullscreen),
                        ),
                        Semantics(
                          label: 'Save',
                          child: IconButton(
                            key: const ValueKey('markdown-save'),
                            tooltip:
                                widget.tabController?.shortcuts?.tooltip(
                                  _session.status,
                                  AppShortcut.save,
                                ) ??
                                _session.status,
                            onPressed: _busy || _leaving || _session.saving
                                ? null
                                : _saveDocument,
                            icon: Icon(
                              _session.error != null
                                  ? Icons.error_outline
                                  : _session.saving
                                  ? Icons.sync
                                  : _session.dirty
                                  ? Icons.save_outlined
                                  : Icons.check_circle_outline,
                            ),
                          ),
                        ),
                        PopupMenuButton<String>(
                          tooltip: widget.tabController == null
                              ? 'File actions'
                              : 'File menu',
                          onSelected: (value) {
                            if (value == 'knowledge') {
                              _knowledge('Search');
                            } else if (value == 'outline') {
                              _outline();
                            } else if (value == 'find') {
                              _openFind();
                            } else if (value == 'template') {
                              _insertTemplate();
                            } else if (value == 'save-template') {
                              _insertTemplate(saveCurrent: true);
                            } else if (value == 'graph') {
                              _graphView();
                            } else if (value == 'organize') {
                              _organize();
                            } else {
                              _export(value);
                            }
                          },
                          itemBuilder: (_) => [
                            const PopupMenuItem(
                              value: 'find',
                              child: Text('Find in note'),
                            ),
                            const PopupMenuItem(
                              value: 'outline',
                              child: Text('Outline and backlinks'),
                            ),
                            const PopupMenuItem(
                              value: 'organize',
                              child: Text('Folder and tags'),
                            ),
                            const PopupMenuDivider(),
                            if (_source || widget.tabController == null)
                              const PopupMenuItem(
                                value: 'template',
                                child: Text('Insert Markdown template'),
                              ),
                            const PopupMenuItem(
                              value: 'save-template',
                              child: Text('Save as Markdown template'),
                            ),
                            const PopupMenuDivider(),
                            const PopupMenuItem(
                              value: 'md',
                              child: Text('Export Markdown (.md)'),
                            ),
                            const PopupMenuItem(
                              value: 'bundle',
                              child: Text(
                                'Export with links and images (.zip)',
                              ),
                            ),
                            const PopupMenuItem(
                              value: 'rescue',
                              child: Text('Export Notixer archive'),
                            ),
                            const PopupMenuDivider(),
                            if (widget.tabController == null)
                              const PopupMenuItem(
                                value: 'knowledge',
                                child: Text('Knowledge hub'),
                              ),
                            const PopupMenuItem(
                              value: 'graph',
                              child: Text('Graph view'),
                            ),
                          ],
                        ),
                      ],
                    ),
              body: Stack(
                children: [
                  SafeArea(
                    child: Row(
                      children: [
                        if (desktop && _showChrome && _showSidebar)
                          SizedBox(
                            width: 196,
                            child: widget.tabController == null
                                ? _rail()
                                : _documentSidebar(),
                          ),
                        if (desktop &&
                            widget.tabController == null &&
                            _showChrome &&
                            _showNotes)
                          SizedBox(width: 244, child: _list()),
                        Expanded(
                          child: Column(
                            children: [
                              BusyProgress(busy: _busy || _loadingNotes),
                              if (_showChrome)
                                WorkspaceToolbar(
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                    ),
                                    child: Row(
                                      children: [
                                        if (!phone) ...[
                                          Expanded(
                                            flex: 2,
                                            child: _toolbarContents(),
                                          ),
                                          const ToolbarSeparator(),
                                        ],
                                        Expanded(
                                          child: SingleChildScrollView(
                                            scrollDirection: Axis.horizontal,
                                            child: SegmentedButton<bool>(
                                              showSelectedIcon: false,
                                              style: ButtonStyle(
                                                visualDensity:
                                                    VisualDensity.compact,
                                                minimumSize:
                                                    WidgetStatePropertyAll(
                                                      Size(
                                                        0,
                                                        NoterTheme.desktopControls(
                                                              context,
                                                            )
                                                            ? 32
                                                            : 44,
                                                      ),
                                                    ),
                                                iconSize:
                                                    const WidgetStatePropertyAll(
                                                      16,
                                                    ),
                                              ),
                                              segments: [
                                                ButtonSegment(
                                                  value: false,
                                                  label: Text('Read'),
                                                  icon: Icon(
                                                    Icons.article_outlined,
                                                  ),
                                                ),
                                                ButtonSegment(
                                                  value: true,
                                                  label: Text('Edit'),
                                                  icon: Icon(Icons.code),
                                                ),
                                              ],
                                              selected: {_source},
                                              onSelectionChanged: (value) =>
                                                  _setSource(value.single),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              if (_session.error != null || _message != null)
                                Padding(
                                  padding: const EdgeInsets.all(12),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          _session.error ?? _message!,
                                          maxLines: 4,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: Theme.of(
                                              context,
                                            ).colorScheme.error,
                                          ),
                                        ),
                                      ),
                                      if (_session.error != null)
                                        TextButton(
                                          onPressed: () => _saveDocument(),
                                          child: const Text('Retry'),
                                        ),
                                      if (_message != null)
                                        IconButton(
                                          tooltip: 'Dismiss message',
                                          onPressed: () =>
                                              setState(() => _message = null),
                                          icon: const Icon(Icons.close),
                                        ),
                                    ],
                                  ),
                                ),
                              if (_showFind) _findBar(),
                              Expanded(child: paper),
                              if (phone && _showChrome) _toolbar(),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!_showChrome)
                    PositionedDirectional(
                      top: 8,
                      end: 8,
                      child: SafeArea(
                        child: IconButton.filledTonal(
                          tooltip: 'Show toolbars',
                          onPressed: () => setState(() => _showChrome = true),
                          icon: const Icon(Icons.fullscreen_exit),
                        ),
                      ),
                    ),
                  if (!_showChrome &&
                      DocumentTabsChrome.action(context) != null)
                    Positioned(
                      left: 8,
                      top: 8,
                      child: SafeArea(
                        child: IconButton.filledTonal(
                          tooltip: 'Show document tabs',
                          onPressed: DocumentTabsChrome.action(context),
                          icon: const Icon(Icons.tab),
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    ),
  );

  @override
  void dispose() {
    _zoomSave?.cancel();
    _persistZoom();
    widget.tabController?.detach(this);
    WidgetsBinding.instance.removeObserver(this);
    if (identical(FileGateway.beforeClose, _closeHandler)) {
      FileGateway.beforeClose = _previousClose;
    }
    _session.removeListener(_changed);
    _session.dispose();
    _findDebounce?.cancel();
    _find.dispose();
    _replacement.dispose();
    _findFocus.dispose();
    _replacementFocus.dispose();
    _text.dispose();
    _title.dispose();
    _focus.dispose();
    _undo.dispose();
    _titleUndo.dispose();
    _titleFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }
}
