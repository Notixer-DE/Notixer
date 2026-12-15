import 'customization.dart' show folderSymbol;
import 'landscape_cover.dart';
import '../data/display_preferences.dart';
import 'dart:async';
import '../data/media_gateway.dart';
import 'notebook_cover.dart';
import 'media_acquisition.dart';
import 'media_page.dart';
import '../data/media.dart';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../data/flashcard_deck.dart';
import 'flashcard_deck_page.dart';
import 'note_picker.dart';
import 'package:flutter/rendering.dart'
    show SliverConstraints, SliverGridLayout;
import 'package:path/path.dart' as p;
import '../data/notebook.dart';
import '../data/keyboard_shortcuts.dart';
import '../data/file_gateway.dart';
import '../data/file_date_filter.dart';
import 'file_date_filter_button.dart';
import '../data/paper.dart';
import '../data/templates.dart';
import 'editor.dart';
import 'organize_dialog.dart';
import 'sync_page.dart';
import '../sync/sync_controller.dart';
import 'recovery_page.dart';
import 'notebook_preview.dart';
import 'noter_theme.dart';
import 'library_navigation.dart';
import 'study_page.dart';
import '../data/markdown_library.dart';
import '../data/todo_list.dart';
import 'markdown_editor.dart';
import 'todo_list_page.dart';
import 'template_library.dart';
import 'workspace_chrome.dart';
import 'sync_button.dart';
import 'document_tab.dart';
import 'library_graph_page.dart';
import 'knowledge_page.dart';
import 'quick_todo_dialog.dart';
import 'inbox_capture_dialog.dart';
import '../live/live_host_page.dart';
import '../data/knowledge.dart';
import '../data/markdown_document.dart';
import '../editor/operations.dart' show exportPdfBytesAsync;
import '../sync/library_extras_sync.dart';
import '../sync/notebook_sync.dart' show SettingsConflictNote;
import 'busy_progress.dart';

enum _FileSort {
  recent('Most recently modified first'),
  oldest('Oldest modified first'),
  title('Title A–Z');

  const _FileSort(this.label);
  final String label;
}

class LibraryPage extends StatefulWidget {
  const LibraryPage({
    super.key,
    required this.repository,
    this.syncController,
    this.onOpenNotebook,
    this.workspaceController,
    this.onSettings,
    this.shortcuts,
    this.isNotebookOpen,
    this.hasOpenDocuments,
    this.onOpenDestination,
    this.onSearch,
    this.onChangeTask,
    this.onRefreshDocuments,
    this.onWorkspaceSection,
    this.beforeStudy,
    this.workspaceSessions,
    this.active = true,
    this.recentIds = const [],
  });
  final List<String> recentIds;
  final bool active;
  final void Function(String)? onWorkspaceSection;
  final Future<bool> Function()? beforeStudy;
  final WorkspacePdfSessions? workspaceSessions;
  final OpenNotebookTab? onOpenDestination;
  final ValueChanged<KnowledgeView>? onSearch;
  final Future<KnowledgeTask?> Function(KnowledgeTask)? onChangeTask;
  final Future<void> Function()? onRefreshDocuments;
  final LocalNotebookRepository repository;
  final SyncController? syncController;
  final Future<void> Function(Notebook, {bool newlyCreated})? onOpenNotebook;
  final LibraryWorkspaceController? workspaceController;
  final Future<void> Function()? onSettings;
  final KeyboardShortcuts? shortcuts;
  final bool Function(String id)? isNotebookOpen;
  final bool Function()? hasOpenDocuments;
  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  late final SyncController _sync =
      widget.syncController ?? SyncController(widget.repository);
  late final _previews = NotebookPreviewCache(widget.repository);
  List<Notebook> _notes = [];
  String _query = '';
  String? _folderFilter, _tagFilter;
  FileDateFilter? _dateFilter;
  String _kind = 'all';
  DisplayPreferences get _display =>
      widget.repository.catalog.displayPreferences;
  bool _grid = false;
  String _collection = 'Library';
  bool _marked(Notebook n, String key) => _display.flag('$key.${n.id}', false);
  Future<void> _mark(Notebook n, String key) async {
    try {
      await _display.set('$key.${n.id}', !_marked(n, key));
      if (mounted) setState(() {});
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save file preference.')),
        );
      }
    }
  }

  Widget _progress(Notebook note) {
    final count = _display.number('pages.${note.id}');
    if (!note.isPdf || count < 1) return const SizedBox.shrink();
    final page =
        widget.repository.catalog.readingPositions.pageFor(note.id, count) + 1;
    return Tooltip(
      message: 'Page $page / $count',
      child: LinearProgressIndicator(
        value: page / count,
        minHeight: 3,
        semanticsLabel: 'Page $page of $count',
      ),
    );
  }

  Widget _typeMenu() {
    final types = {
      'all': 'All types',
      'markdown': 'Markdown',
      'todo': 'To-do lists',
      if (_notes.any((note) => note.isFlashcardDeck) || _kind == 'flashcards')
        'flashcards': 'Flashcard decks',
      'notes': 'Notebooks',
      'pdf': 'PDFs',
      'media': 'Media',
      if (_notes.any(_isConflict) || _kind == 'conflicts')
        'conflicts': 'Conflicts',
    };
    return PopupMenuButton<String>(
      tooltip: 'Filter by type',
      onSelected: (id) => setState(() => _kind = id),
      itemBuilder: (_) => [
        for (final e in types.entries)
          CheckedPopupMenuItem(
            value: e.key,
            checked: e.key == _kind,
            child: Text(e.value),
          ),
      ],
      child: Chip(
        avatar: const Icon(Icons.filter_list, size: 17),
        label: Text(types[_kind] ?? 'All types'),
      ),
    );
  }

  Widget _folderStrip() {
    final folders = widget.repository.catalog.folders;
    if (folders.isEmpty ||
        _folderFilter != null ||
        _selecting ||
        _collection != 'Library' ||
        _hasFilters) {
      return const SizedBox.shrink();
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final (index, f) in folders.indexed)
            Padding(
              padding: const EdgeInsets.only(top: 12, right: 10),
              child: Material(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(14),
                child: InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: () => setState(() => _folderFilter = f.id),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 9, 18, 9),
                    child: Row(
                      children: [
                        WorkspaceBadge(
                          folderSymbol(_display, f.id).icon!,
                          index,
                          tint: folderSymbol(_display, f.id).color,
                        ),
                        const SizedBox(width: 10),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 175),
                          child: Text(
                            f.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _collections() => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    child: Row(
      children: [
        for (final (label, icon) in [
          ('Library', Icons.folder_copy_outlined),
          ('Recent', Icons.history),
          ('Favorites', Icons.star_border),
          ('Pinned', Icons.push_pin_outlined),
        ])
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: ChoiceChip(
              label: Text(label),
              avatar: Icon(icon, size: 16),
              selected: _collection == label,
              onSelected: (_) => setState(() => _collection = label),
            ),
          ),
      ],
    ),
  );

  _FileSort _sort = _FileSort.recent;
  bool _showNavigation = true;
  String? _previewId;
  bool _canPreview = false;
  List<String> _recoverableCaptures = [];
  final _scaffold = GlobalKey<ScaffoldState>();
  final _searchFocus = FocusNode();
  final _filesScroll = ScrollController();
  final _gridPreviewsReady = ValueNotifier(true);
  Timer? _gridPreviewSettle;
  final _searchText = TextEditingController();
  final _selectedNotes = <String>{};
  bool _selecting = false;
  String? _error;
  bool _loading = true, _actionBusy = false;
  late bool _syncBusy;
  late bool _settingsSync;
  bool get _busy => _actionBusy;
  Timer? _retry;
  void _scheduleRetry() {
    _retry?.cancel();
    if (!_sync.offline ||
        !_sync.automatic ||
        !_sync.enabled ||
        _sync.cancelled) {
      return;
    }
    _retry = Timer(const Duration(minutes: 1), () {
      if (mounted && !_sync.busy && _sync.offline && _sync.automatic) {
        unawaited(_backgroundFullSync());
      }
    });
  }

  Future<void> _backgroundFullSync() async {
    await _sync.synchronize();
    if (mounted) await _refresh();
  }

  bool get _hasOpenDocuments => widget.hasOpenDocuments?.call() ?? false;
  bool _isOpen(Notebook note) => widget.isNotebookOpen?.call(note.id) ?? false;
  @override
  void initState() {
    super.initState();
    if (widget.workspaceController case final workspace?) {
      workspace.refresh = _refresh;
      workspace.syncQuickTodos = _syncQuickTodos;
      workspace.syncJournal = _syncChangedNote;
      workspace.syncFiles = _syncFiles;
      workspace.addQuickTodo = _quickTodo;
      workspace.openFolder = (id) {
        if (!mounted) return;
        _searchText.clear();
        setState(() {
          _collection = 'Library';
          _folderFilter = id;
          _tagFilter = null;
          _query = '';
          _kind = 'all';
          _dateFilter = null;
        });
        if (_filesScroll.hasClients) _filesScroll.jumpTo(0);
      };
      workspace.actions = {
        LibraryWorkspaceAction.markdown: () => _create(type: 'markdown'),
        LibraryWorkspaceAction.deck: () => _create(type: 'flashcards'),
        LibraryWorkspaceAction.capture: _captureInbox,
        LibraryWorkspaceAction.addMedia: _addMedia,
        LibraryWorkspaceAction.liveCanvas: _liveCanvas,
        LibraryWorkspaceAction.conflicts: _showConflicts,
        LibraryWorkspaceAction.recoverMedia: _recoverCapture,
        LibraryWorkspaceAction.trash: _recovery,
        LibraryWorkspaceAction.history: _findHistory,
      };
      workspace.commands = {
        AppShortcut.knowledgeSearch: () => _knowledge(autofocusSearch: true),
        AppShortcut.importFile: _import,
        AppShortcut.newNote: _create,
        AppShortcut.quickTodo: _quickTodo,
        AppShortcut.searchLibrary: _focusSearch,
        AppShortcut.graph: _graphView,
        AppShortcut.study: _study,
        AppShortcut.templates: _templates,
        AppShortcut.syncSettings: _syncSettings,
        AppShortcut.syncNow: _syncNow,
        AppShortcut.knowledgeTasks: () => _knowledge(section: 'Tasks'),
        AppShortcut.knowledgeJournal: () => _knowledge(section: 'Journal'),
        AppShortcut.knowledgeCapture: () =>
            _knowledge(section: 'Inbox', sharedText: ''),
        AppShortcut.knowledgeViews: () => _knowledge(section: 'Views'),
        AppShortcut.knowledgeBackups: () => _knowledge(section: 'Backups'),
      };
    }
    _syncBusy = _sync.busy;
    _settingsSync = _sync.settingsSync;
    _sync.addListener(_syncChanged);
    MediaGateway.recoveredCapture.addListener(_captureRecovered);
    FileGateway.sharedText.addListener(_sharedCapture);
    WidgetsBinding.instance.addPostFrameCallback((_) => _sharedCapture());
    _initializeSync();
  }

  void _captureRecovered() {
    if (mounted) _refresh();
  }

  void _syncChanged() {
    if (!_sync.busy) {
      _resumeAutoSync();
      _scheduleRetry();
    }
    // The banner handles progress without rebuilding the file list.
    if (!mounted ||
        (_syncBusy == _sync.busy && _settingsSync == _sync.settingsSync)) {
      return;
    }
    final settingsChanged = _settingsSync != _sync.settingsSync;
    setState(() {
      _syncBusy = _sync.busy;
      _settingsSync = _sync.settingsSync;
    });
    if (settingsChanged) _updateConflicts(_notes);
  }

  Future<void> _initializeSync() async {
    await Future.wait([
      _display.load(),
      widget.repository.catalog.readingPositions.load(),
    ]);
    if (!mounted) return;
    _grid = _display.flag('libraryGrid', false);
    await _refresh();
    if (!mounted) return;
    await _sync.load();
    if (mounted && _sync.enabled && _sync.automatic && !_sync.busy) {
      await _backgroundFullSync();
    }
  }

  Future<void> _autoSync(Map<String, String> before) async {
    if (_sync.enabled && _sync.automatic) {
      final after = await _noteStates();
      final changed = {
        for (final id in {...before.keys, ...after.keys})
          if (before[id] != after[id]) id,
      };
      unawaited(_syncFiles(changed, preferences: true));
    }
  }

  // Metadata includes the persisted save timestamp, so autosaves and edits in
  // secondary panes are included without reading/hashing every document.
  Future<Map<String, String>> _noteStates() async {
    await widget.repository.catalog.load();
    return {
      for (final note in await widget.repository.list())
        note.id: jsonEncode(
          note
              .copy(
                folderName: widget.repository.catalog.folderName(note.folderId),
                clearFolder: note.folderId == null,
              )
              .toJson(),
        ),
    };
  }

  Future<void> _backgroundSync = Future.value();
  Completer<void>? _waitingForSync;

  void _resumeAutoSync() {
    final waiting = _waitingForSync;
    _waitingForSync = null;
    waiting?.complete();
  }

  Future<void> _syncQuickTodos() => _syncChangedNote(null);

  Future<void> _enqueueAutoSync(Future<void> Function() action) {
    if (!mounted || !_sync.enabled || !_sync.automatic) return Future.value();
    final generation = _sync.syncGeneration;
    return _backgroundSync = _backgroundSync
        .then((_) async {
          while (mounted && generation == _sync.syncGeneration && _sync.busy) {
            final waiting = _waitingForSync = Completer<void>();
            await waiting.future;
          }
          if (!mounted ||
              generation != _sync.syncGeneration ||
              !_sync.enabled ||
              !_sync.automatic) {
            return;
          }
          await action();
          if (mounted) await _refresh();
        })
        .catchError((Object error) {
          if (mounted) {
            setState(() => _error = 'Could not sync changes: $error');
          }
        });
  }

  Future<void> _syncFiles(Iterable<String> ids, {bool preferences = false}) {
    final changes = ids.toSet();
    if (_sync.enabled) _sync.queueNotes(changes);
    if (_sync.offline && _retry?.isActive == true) return Future.value();
    unawaited(
      _enqueueAutoSync(() async {
        for (final id in changes) {
          if (!mounted) return;
          if (!(widget.isNotebookOpen?.call(id) ?? false)) {
            await _sync.synchronize(noteId: id, onlyIfChanged: true);
            // Preserve the first failure instead of clearing it on the next ID.
            if (_sync.cancelled || _sync.error != null) return;
          }
        }
        if (mounted && preferences) await _sync.synchronizePreferences();
      }),
    );
    return Future.value();
  }

  Future<void> _syncChangedNote(Notebook? note) =>
      _syncFiles([if (note != null) note.id], preferences: note == null);

  Future<void> _syncSettings() async {
    await _perform(() async {
      await _sync.load();
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => SyncPage(
            controller: _sync,
            shortcuts: widget.shortcuts,
            hasOpenDocuments: _hasOpenDocuments,
          ),
        ),
      );
      await _refresh();
    }, autoSync: false);
  }

  void _focusSearch() {
    final searchContext = _searchFocus.context;
    if (searchContext != null) Scrollable.ensureVisible(searchContext);
    _searchFocus.requestFocus();
  }

  Future<void> _syncNow() async {
    if (_hasOpenDocuments || _busy || _sync.busy) return;
    await _sync.load();
    if (!mounted) return;
    if (!_sync.enabled) {
      await _syncSettings();
      return;
    }
    if (!_sync.busy) await _backgroundFullSync();
  }

  @override
  void dispose() {
    _retry?.cancel();
    _resumeAutoSync();
    widget.workspaceController?.refresh = null;
    widget.workspaceController?.syncQuickTodos = null;
    widget.workspaceController?.syncJournal = null;
    widget.workspaceController?.commands = const {};
    widget.workspaceController?.actions = const {};
    widget.workspaceController?.addQuickTodo = null;
    _sync.removeListener(_syncChanged);
    MediaGateway.recoveredCapture.removeListener(_captureRecovered);
    FileGateway.sharedText.removeListener(_sharedCapture);
    if (widget.syncController == null) _sync.dispose();
    _previews.dispose();
    _gridPreviewSettle?.cancel();
    _gridPreviewsReady.dispose();
    _filesScroll.dispose();
    _searchText.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  bool _isConflict(Notebook note) =>
      (_settingsSync &&
          note.isSettingsConflict &&
          !note.isArchivedSettingsConflict) ||
      note.isUnresolvedFileConflict;

  void _updateConflicts(List<Notebook> notes) {
    final conflicts = widget.workspaceController?.conflicts;
    if (conflicts != null) conflicts.value = notes.where(_isConflict).length;
  }

  void _showConflicts() {
    _searchFocus.unfocus();
    setState(() {
      _query = '';
      _searchText.clear();
      _folderFilter = null;
      _tagFilter = null;
      _dateFilter = null;
      _kind = 'conflicts';
    });
  }

  Future<void> _refresh() async {
    try {
      await widget.repository.catalog.load();
      var notes = await widget.repository.list();
      String? migrationWarning;
      var migrated = false;
      try {
        migrated = await KnowledgeStore(widget.repository).migrateQuickTodos(
          notes,
          isOpen: (id) => widget.isNotebookOpen?.call(id) ?? false,
        );
        if (migrated) notes = await widget.repository.list();
      } catch (error) {
        notes = await widget.repository.list();
        migrationWarning = 'Could not move older quick to-dos: $error';
      }
      final captures = MediaGateway.canCapture
          ? await MediaGateway.pendingCaptures()
          : const <String>[];
      if (mounted) {
        _updateConflicts(notes);
        final availableCaptures =
            widget.workspaceController?.hasRecoverableMedia;
        if (availableCaptures != null) {
          availableCaptures.value = captures.isNotEmpty;
        }
        setState(() {
          _notes = _sorted(notes, _sort);
          final available = {for (final note in notes) note.id};
          _selectedNotes.removeWhere((id) => !available.contains(id));
          _recoverableCaptures = captures;
          _showNavigation = widget.repository.catalog.displayPreferences.flag(
            'librarySidebar',
            true,
          );
          if (_tagFilter != null &&
              !notes.any((n) => n.tags.contains(_tagFilter))) {
            _tagFilter = null;
          }
          _loading = false;
          _error = widget.repository.readErrors.isEmpty
              ? migrationWarning ?? widget.repository.catalog.loadWarning
              : 'Some files could not be read: ${widget.repository.readErrors.join(', ')}';
        });
        if (migrated) widget.workspaceController?.onLegacyTasksMigrated?.call();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'Could not load notes: $e';
          _loading = false;
        });
      }
    }
  }

  Future<void> _perform(
    Future<void> Function() action, {
    bool autoSync = true,
  }) async {
    if (!mounted || _actionBusy) return;
    setState(() => _actionBusy = true);
    try {
      final before = autoSync && _sync.enabled && _sync.automatic
          ? await _noteStates()
          : null;
      if (!mounted) return;
      await action();
      if (before != null && mounted) await _autoSync(before);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Action failed: $e'),
            duration: const Duration(seconds: 8),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _actionBusy = false);
    }
  }

  Future<void> _recoverCapture() async {
    final path = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Unfinished media imports'),
        content: SizedBox(
          width: 400,
          height: 280,
          child: _recoverableCaptures.isEmpty
              ? const Center(child: Text('No unfinished media imports.'))
              : ListView(
                  children: [
                    for (final path in _recoverableCaptures)
                      ListTile(
                        leading: const Icon(Icons.perm_media_outlined),
                        title: Text(p.basename(path)),
                        onTap: () => Navigator.pop(context, path),
                        trailing: IconButton(
                          tooltip: 'Discard captured file',
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () async {
                            await MediaGateway.discardCapture(path);
                            if (context.mounted) Navigator.pop(context);
                            await _refresh();
                          },
                        ),
                      ),
                  ],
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
    if (path == null || !mounted) return;
    try {
      await _addMedia(recoverPath: path);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not recover captured media: $error')),
        );
      }
    }
  }

  NotebookPlacement get _placement => NotebookPlacement(
    overrideFolder: _folderFilter != null,
    folder: widget.repository.catalog.folders
        .where((folder) => folder.id == _folderFilter)
        .firstOrNull,
    tag: _tagFilter,
  );

  Future<void> _addMedia({String? recoverPath, String? title}) =>
      _perform(() async {
        final placement = _placement;
        final media = recoverPath == null
            ? await acquireMedia(context)
            : await MediaGateway.consumeCapture(recoverPath);
        if (media == null || !mounted) return;
        final Notebook note;
        final recoverable = media.temporaryPath;
        try {
          note = await widget.repository.create(
            title?.isNotEmpty == true
                ? title!
                : p.basenameWithoutExtension(media.name),
            media.bytes,
            paper: 'media:${media.format.extension}',
            placement: placement,
          );
        } catch (error) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('Media could not be saved: $error'),
                action: recoverable != null
                    ? SnackBarAction(
                        label: 'Retry',
                        onPressed: () =>
                            _addMedia(recoverPath: recoverable, title: title),
                      )
                    : null,
              ),
            );
          }
          return;
        }
        await media.release();
        await _refresh();
        if (mounted) await _open(note);
      });

  Future<void> _open(Notebook note, {bool newlyCreated = false}) async {
    if (widget.onOpenNotebook != null) {
      await widget.onOpenNotebook!(note, newlyCreated: newlyCreated);
      return;
    }
    final bytes = await widget.repository.load(note.id);
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => note.isMedia
            ? MediaPage(
                name: note.title,
                bytes: bytes,
                format: note.mediaFormat!,
                note: note,
                repository: widget.repository,
              )
            : note.isFlashcardDeck
            ? FlashcardDeckPage(
                note: note,
                bytes: bytes,
                repository: widget.repository,
              )
            : note.isTodoList
            ? TodoListPage(
                note: note,
                bytes: bytes,
                repository: widget.repository,
              )
            : note.isMarkdown
            ? MarkdownEditorPage(
                note: note,
                bytes: bytes,
                repository: widget.repository,
                initialAnchor: newlyCreated ? 'edit:end' : null,
              )
            : EditorPage(
                note: note,
                bytes: bytes,
                repository: widget.repository,
                shortcuts: widget.shortcuts,
                startDrawing: newlyCreated && note.paper != 'pdf',
              ),
      ),
    );
    await _refresh();
  }

  Future<void> _searchPdfs() =>
      _knowledge(initialView: const KnowledgeView('PDFs', kind: 'pdf'));

  Future<void> _study() => _perform(() async {
    if (!(await widget.beforeStudy?.call() ?? true) || !mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => StudyPage(
          repository: widget.repository,
          shortcuts: widget.shortcuts,
          workspaceSessions: widget.workspaceSessions,
        ),
      ),
    );
    if (!mounted) return;
    await widget.onRefreshDocuments?.call();
    await _refresh();
  });

  Future<void> _templates() => _perform(() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) =>
            TemplateLibrary(repository: widget.repository.templates),
      ),
    );
  });

  Future<void> _create({String type = "notebook"}) async {
    final choice = await showDialog<_NewFileChoice>(
      context: context,
      animationStyle: MediaQuery.disableAnimationsOf(context)
          ? AnimationStyle.noAnimation
          : const AnimationStyle(duration: Duration(milliseconds: 120)),
      builder: (_) => _NewNoteDialog(repository: widget.repository, type: type),
    );
    if (choice == null || !mounted) return;
    if (choice.paper == 'media') {
      await _addMedia(title: choice.title);
      return;
    }
    final placement = _placement;
    await _perform(() async {
      final repository = widget.repository;
      final template = choice.pdfTemplate == null
          ? null
          : await repository.templates.instantiateEditable(
              choice.pdfTemplate!.id,
            );
      final note = switch (choice.paper) {
        'markdown' => await repository.create(
          choice.title,
          MarkdownDocument(
            choice.markdownTemplate?.render(DateTime.now(), choice.title) ?? '',
          ).encode(),
          paper: 'markdown',
          placement: placement,
        ),
        'flashcards' => await createFlashcardDeck(
          repository,
          choice.title,
          placement: placement,
        ),
        'todo' => await createTodoList(
          repository,
          choice.title,
          placement: placement,
        ),
        _ => await repository.create(
          choice.title,
          template?.bytes ??
              await createPaper(choice.paper, lineColor: choice.lineColor),
          paper: template == null ? choice.paper : 'pdf',
          lineColor: choice.lineColor,
          placement: placement,
          ink: template?.ink.strokes.isNotEmpty == true ? template!.ink : null,
        ),
      };
      await _refresh();
      await _open(note, newlyCreated: true);
    });
  }

  Future<void> _import({VoidCallback? onImported}) => _perform(() async {
    final placement = _placement;
    final file = await FileGateway().pick();
    if (file == null) return;
    if (await file.length() > 256 * 1024 * 1024) {
      throw const FormatException('The file is too large (maximum 256 MB).');
    }
    final bytes = await file.readAsBytes();
    final extension = p.extension(file.name).toLowerCase();
    final repository = widget.repository;
    final markdown = MarkdownLibrary(repository);
    final mediaFormat = MediaFormat.of(extension);
    final note = switch (extension) {
      '.zip' => (await markdown.importBundle(
        bytes,
        placement: placement,
      )).first,
      '.md' || '.markdown' || '.txt' => await markdown.importText(
        file.name,
        bytes,
        placement: placement,
      ),
      '.noter' => await repository.importArchive(bytes, placement: placement),
      _ => await repository.create(
        p.basenameWithoutExtension(file.name),
        bytes,
        paper: mediaFormat == null ? 'pdf' : 'media:${mediaFormat.extension}',
        placement: placement,
      ),
    };
    await _refresh();
    onImported?.call();
    await _open(note);
  });
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (FileGateway.sharedText.value != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _sharedCapture());
    }
  }

  bool _handlingShare = false;
  void _sharedCapture() {
    if (!mounted ||
        _handlingShare ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final text = FileGateway.sharedText.value;
    if (text == null) return;
    _handlingShare = true;
    _presentSharedText(text);
  }

  Future<void> _presentSharedText(String text) async {
    var opened = false;
    try {
      await _knowledge(
        section: 'Inbox',
        sharedText: text,
        onOpening: () {
          opened = true;
          if (FileGateway.sharedText.value == text) {
            FileGateway.sharedText.value = null;
          }
        },
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not open capture: $error')),
        );
      }
    } finally {
      _handlingShare = false;
      if (mounted && !opened && FileGateway.sharedText.value != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text(
              'Shared text is pending. Save your open notes, then retry.',
            ),
            action: SnackBarAction(
              label: 'Retry capture',
              onPressed: _sharedCapture,
            ),
          ),
        );
      } else if (mounted && opened && FileGateway.sharedText.value != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _sharedCapture());
      }
    }
  }

  Future<void> _captureInbox() async {
    final capture = await showInboxCaptureDialog(context);
    if (capture == null || !mounted) return;
    Notebook? captured;
    await _perform(() async {
      captured = await KnowledgeStore(
        widget.repository,
      ).capture(capture.$1, capture.$2);
      await _refresh();
    });
    if (!mounted || captured == null) return;
    await _syncChangedNote(captured);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('Saved to Inbox'),
        action: SnackBarAction(
          label: 'Open Inbox',
          onPressed: () => _openWorkspaceSection('Inbox'),
        ),
      ),
    );
  }

  void _openWorkspaceSection(String section) {
    if (widget.onWorkspaceSection case final open?) {
      open(section);
    } else {
      unawaited(_knowledge(section: section));
    }
  }

  Widget _knowledgeLinks() {
    final inbox = _notes
        .where((note) => note.tags.any((tag) => tag.toLowerCase() == 'inbox'))
        .length;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          ActionChip(
            avatar: const Icon(Icons.inbox_outlined),
            label: Text(inbox == 0 ? 'Inbox' : 'Inbox · $inbox'),
            onPressed: _busy ? null : () => _openWorkspaceSection('Inbox'),
          ),
          if (widget.onWorkspaceSection == null) ...[
            const SizedBox(width: 8),
            ActionChip(
              avatar: const Icon(Icons.checklist),
              label: const Text('Tasks'),
              onPressed: _busy ? null : () => _openWorkspaceSection('Tasks'),
            ),
            const SizedBox(width: 8),
            ActionChip(
              avatar: const Icon(Icons.calendar_today_outlined),
              label: const Text('Journal'),
              onPressed: _busy ? null : () => _openWorkspaceSection('Journal'),
            ),
          ],
          const SizedBox(width: 8),
          ActionChip(
            avatar: const Icon(Icons.sell_outlined),
            label: const Text('Tags'),
            onPressed: _busy ? null : () => _openWorkspaceSection('Tags'),
          ),
          if (widget.onWorkspaceSection != null) ...[
            const SizedBox(width: 8),
            ActionChip(
              avatar: const Icon(Icons.delete_outline),
              label: const Text('Trash'),
              onPressed: _busy ? null : _recovery,
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _knowledge({
    String section = 'Search',
    String? sharedText,
    VoidCallback? onOpening,
    bool autofocusSearch = false,
    KnowledgeView? initialView,
  }) async {
    if (!await FileGateway.prepareClose() || !mounted) return;
    if ((onOpening != null || autofocusSearch) &&
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    onOpening?.call();
    final destination = await Navigator.push<KnowledgeDestination>(
      context,
      MaterialPageRoute(
        builder: (_) => KnowledgePage(
          repository: widget.repository,
          includeNote: _settingsSync ? null : _sync.includesNote,
          initialSection: section,
          savedView: initialView,
          sharedText: sharedText,
          onChangeTask: (task) async {
            final updated =
                await (widget.onChangeTask ??
                    KnowledgeStore(widget.repository).changeTask)(task);
            if (task.deleting) await _syncChangedNote(task.note);
            return updated;
          },
          autofocusSearch: autofocusSearch,
          shortcuts: widget.shortcuts,
          onImportFile: (onImported) => _import(onImported: onImported),
          onQuickTodo: _quickTodo,
          onQuickTodosChanged: _syncQuickTodos,
          onJournalChanged: _syncChangedNote,
          onTagsChanged: (ids) => _syncFiles(ids, preferences: true),
          onTaskPlanned: _syncChangedNote,
        ),
      ),
    );
    await widget.onRefreshDocuments?.call();
    if (!mounted) return;
    await _refresh();
    if (destination == null || !mounted) return;
    if (widget.onOpenDestination != null) {
      await widget.onOpenDestination!(
        destination.note,
        anchor: destination.anchor,
      );
      return;
    }
    final bytes = await widget.repository.load(destination.note.id);
    if (!mounted) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => destination.note.isMedia
            ? MediaPage(
                name: destination.note.title,
                bytes: bytes,
                format: destination.note.mediaFormat!,
                note: destination.note,
                repository: widget.repository,
              )
            : destination.note.isFlashcardDeck
            ? FlashcardDeckPage(
                note: destination.note,
                bytes: bytes,
                repository: widget.repository,
                initialAnchor: destination.anchor,
              )
            : destination.note.isTodoList
            ? TodoListPage(
                note: destination.note,
                bytes: bytes,
                repository: widget.repository,
                initialAnchor: destination.anchor,
              )
            : destination.note.isMarkdown
            ? MarkdownEditorPage(
                note: destination.note,
                bytes: bytes,
                repository: widget.repository,
                initialAnchor: destination.anchor,
              )
            : EditorPage(
                note: destination.note,
                bytes: bytes,
                repository: widget.repository,
                shortcuts: widget.shortcuts,
                initialQuery: markdownPdfQuote(destination.anchor),
                initialPage: markdownPdfPage(destination.anchor) == null
                    ? null
                    : markdownPdfPage(destination.anchor)! - 1,
              ),
      ),
    );
    await _refresh();
  }

  Future<bool> _quickTodo() async {
    var added = false;
    await _perform(() async {
      added = await showQuickTodoDialog(context, widget.repository);
      if (added && mounted) await _refresh();
    });
    if (added && mounted && ModalRoute.of(context)?.isCurrent == true) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('To-do added.'),
          action: SnackBarAction(
            label: 'View to-dos',
            onPressed: () => _openWorkspaceSection(unsortedTodos),
          ),
        ),
      );
    }
    return added;
  }

  Future<void> _graphView() async {
    final note = await Navigator.push<Notebook>(
      context,
      MaterialPageRoute(
        builder: (_) => LibraryGraphPage(repository: widget.repository),
      ),
    );
    if (note != null && mounted) await _perform(() => _open(note));
  }

  Future<void> _organize(Notebook note) async {
    final updated = await showDialog<Notebook>(
      context: context,
      builder: (_) => OrganizeDialog(note: note, repository: widget.repository),
    );
    if (updated == null) return;
    await _perform(() async {
      await widget.repository.save(
        updated,
        await widget.repository.load(note.id),
      );
      await _refresh();
    });
  }

  Future<void> _folders() => _perform(() async {
    await showDialog<void>(
      context: context,
      builder: (_) => FolderManager(repository: widget.repository),
    );
    if (_folderFilter != null &&
        _folderFilter!.isNotEmpty &&
        widget.repository.catalog.folderName(_folderFilter) == null) {
      _folderFilter = null;
    }
    await _refresh();
  });

  Future<void> _rename(Notebook note) async {
    final title = await showDialog<String>(
      context: context,
      builder: (_) => _TitleDialog(initial: note.title),
    );
    if (title == null) return;
    await _perform(() async {
      await widget.repository.save(
        note.copy(title: title),
        await widget.repository.load(note.id),
      );
      await _refresh();
    });
  }

  Future<void> _exportFile(Notebook note) => _perform(() async {
    final repository = widget.repository;
    final Uint8List bytes;
    if (note.isTodoList) {
      bytes = await repository.exportArchive(note);
    } else if (note.isPdf) {
      final pdf = await repository.loadPdf(note.id);
      bytes = await exportPdfBytesAsync(pdf);
    } else {
      final stored = await repository.load(note.id);
      bytes = note.isMarkdown
          ? utf8.encode((await decodeMarkdownAsync(stored)).source)
          : stored;
    }
    if (!mounted) return;
    final mime =
        note.mediaFormat?.mime ??
        (note.isTodoList
            ? 'application/zip'
            : note.isPdf
            ? 'application/pdf'
            : 'text/markdown');
    final name = FileGateway.exportName(
      note.title,
      note.isTodoList ? 'noter' : note.extension,
    );
    if (await FileGateway().save(name, bytes, mime) && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('File saved.')));
    }
  }, autoSync: false);

  Future<void> _resolveSettingConflict(Notebook note, {required bool accept}) =>
      _perform(() async {
        if (accept && _hasOpenDocuments) {
          throw StateError(
            'Close open tabs before applying the alternative setting.',
          );
        }
        await LibraryExtrasSync.resolveSettingConflict(
          widget.repository,
          note.id,
          accept: accept,
        );
        await _refresh();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                accept
                    ? 'Alternative setting applied. Conflict archived.'
                    : 'Conflict archived. Current setting kept.',
              ),
            ),
          );
        }
      });

  Future<bool> _confirmDelete({Notebook? note, required int count}) async {
    final subject = note == null
        ? '$count ${count == 1 ? 'file' : 'files'}'
        : '“${note.title}”';
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            scrollable: true,
            title: Text(
              note == null ? 'Move selected files to trash?' : 'Delete file?',
            ),
            content: Text(
              '$subject will be moved to the local trash. '
              '${_sync.enabled ? 'The deletion will reach other devices on the next server sync.' : 'Items in the trash can be restored as copies.'}',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.error,
                  foregroundColor: Theme.of(context).colorScheme.onError,
                ),
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Delete'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _delete(Notebook note) async {
    if (!await _confirmDelete(note: note, count: 1) || !mounted) return;
    await _perform(() async {
      await widget.repository.delete(note.id);
      await _refresh();
    });
  }

  void _closeSelection() => setState(() {
    _selecting = false;
    _selectedNotes.clear();
  });

  void _toggleSelection(Notebook note) {
    if (_busy || _isOpen(note)) return;
    setState(() {
      _selecting = true;
      if (!_selectedNotes.add(note.id)) _selectedNotes.remove(note.id);
    });
  }

  List<Notebook> get _selection =>
      _notes.where((note) => _selectedNotes.contains(note.id)).toList();

  List<Notebook> _sorted(List<Notebook> notes, _FileSort sort) {
    if (sort == _FileSort.recent) return notes;
    final sorted = List<Notebook>.of(notes);
    sorted.sort((a, b) {
      final value = sort == _FileSort.title
          ? a.title.toLowerCase().compareTo(b.title.toLowerCase())
          : a.modified.compareTo(b.modified);
      return value == 0 ? a.id.compareTo(b.id) : value;
    });
    return sorted;
  }

  void _sortFiles(_FileSort sort) {
    setState(() {
      _sort = sort;
      _notes = sort == _FileSort.recent
          ? (List<Notebook>.of(_notes)
              ..sort((a, b) => b.modified.compareTo(a.modified)))
          : _sorted(_notes, sort);
    });
  }

  void _clearTitleSearch() {
    _searchText.clear();
    setState(() => _query = '');
  }

  void _resetFilters() {
    _searchText.clear();
    setState(() {
      _query = '';
      _folderFilter = null;
      _tagFilter = null;
      _dateFilter = null;
      _kind = 'all';
    });
  }

  Future<void> _changeFileMetadata(
    String id,
    Notebook Function(Notebook) change,
  ) async {
    final repository = widget.repository;
    final snapshot = await repository.snapshotForSync(id);
    if (snapshot == null) {
      throw const FormatException('The note was removed.');
    }
    final (note, bytes, ink) = await LocalNotebookRepository.decodeInkValidated(
      snapshot.archive,
    );
    final changed = change(note);
    if (identical(changed, note)) return;
    final archive = await LocalNotebookRepository.encodeAsync(
      changed.copy(modified: DateTime.now()),
      bytes,
      ink: ink,
    );
    await repository.applySync(id, snapshot.raw, archive);
  }

  Future<void> _tagSelected() async {
    final selection = _selection;
    if (_busy || selection.isEmpty) return;
    final tag = await showDialog<String>(
      context: context,
      builder: (_) => const _TitleDialog(
        initial: '',
        title: 'Add tag to selected files',
        label: 'Tag',
        submitLabel: 'Add tag',
      ),
    );
    if (!mounted || tag == null) return;
    await _applySelection(
      selection,
      'tagged',
      (id) => _changeFileMetadata(id, (note) {
        if (note.tags.any(
          (value) => value.toLowerCase() == tag.toLowerCase(),
        )) {
          return note;
        }
        return note.copy(tags: [...note.tags, tag]);
      }),
    );
  }

  Future<void> _moveSelected() async {
    final selection = _selection;
    if (_busy || selection.isEmpty) return;
    final folder = await pickMoveFolder(
      context,
      widget.repository.catalog.folders,
    );
    if (folder == null || !mounted) return;
    final repository = widget.repository;
    final name = repository.catalog.folderName(folder);
    if (folder.isNotEmpty && name == null) return;
    await _applySelection(
      selection,
      'moved',
      (id) => _changeFileMetadata(id, (note) {
        if (note.folderId == (folder.isEmpty ? null : folder)) return note;
        return note.copy(
          folderId: folder.isEmpty ? null : folder,
          folderName: name,
          clearFolder: folder.isEmpty,
        );
      }),
    );
  }

  Future<void> _deleteSelected() async {
    final selection = _selection;
    if (_busy ||
        selection.isEmpty ||
        !await _confirmDelete(count: selection.length) ||
        !mounted) {
      return;
    }
    await _applySelection(
      selection,
      'moved to trash',
      widget.repository.delete,
    );
  }

  Future<void> _applySelection(
    List<Notebook> selection,
    String result,
    Future<void> Function(String id) action,
  ) => _perform(() async {
    final failures = <String>[];
    var completed = 0;
    for (final note in selection) {
      try {
        if (_isOpen(note)) {
          throw const FormatException('Close the note before changing it.');
        }
        await action(note.id);
        _selectedNotes.remove(note.id);
        completed++;
      } catch (error) {
        failures.add('${note.title}: $error');
      }
    }
    await _refresh();
    if (!mounted) return;
    if (_selectedNotes.isEmpty) _closeSelection();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '$completed ${completed == 1 ? 'note' : 'notes'} $result.'
          '${failures.isEmpty ? '' : '\nCould not change ${failures.length}. ${failures.join('. ')}'}',
        ),
      ),
    );
  });

  Future<void> _findHistory() async {
    final notes = await widget.repository.list();
    if (!mounted) return;
    final note = await showNotePicker(
      context,
      title: 'Version history',
      notes: notes.where(_sync.includesNote).toList(),
    );
    if (mounted && note != null) await _recovery(note: note);
  }

  Future<void> _recovery({Notebook? note}) => _perform(() async {
    final restored = await Navigator.of(context).push<Notebook>(
      MaterialPageRoute(
        builder: (_) => RecoveryPage(repository: widget.repository, note: note),
      ),
    );
    await _refresh();
    if (restored != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            note == null ? 'Restored from Trash.' : 'Restored as a new note.',
          ),
        ),
      );
      await _open(restored);
    }
  });

  @override
  Widget build(BuildContext context) {
    final query = _query.toLowerCase();
    final filtered = _notes
        .where(_sync.includesNote)
        .where((n) => query.isEmpty || n.title.toLowerCase().contains(query))
        .where(
          (n) =>
              !n.isArchivedSettingsConflict ||
              _query.isNotEmpty ||
              _folderFilter != null ||
              _tagFilter != null,
        )
        .where(
          (n) =>
              _folderFilter == null ||
              (_folderFilter == ''
                  ? widget.repository.catalog.folderName(n.folderId) == null
                  : n.folderId == _folderFilter),
        )
        .where((n) => _tagFilter == null || n.tags.contains(_tagFilter))
        .where((n) => _dateFilter?.matches(n) ?? true)
        .where(
          (n) =>
              _kind == 'all' ||
              (_kind == 'conflicts' && _isConflict(n)) ||
              (_kind == 'markdown' &&
                  n.isMarkdown &&
                  !n.isTodoList &&
                  !n.isFlashcardDeck) ||
              (_kind == 'todo' && n.isTodoList) ||
              (_kind == 'flashcards' && n.isFlashcardDeck) ||
              (_kind == 'pdf' && n.paper == 'pdf') ||
              (_kind == 'notes' && n.isPdf && n.paper != 'pdf') ||
              (_kind == 'media' && n.isMedia),
        )
        .toList();
    final visible = switch (_collection) {
      'Recent' => [
        for (final id in widget.recentIds) ...filtered.where((n) => n.id == id),
      ],
      'Favorites' => filtered.where((n) => _marked(n, 'favorite')).toList(),
      'Pinned' => filtered.where((n) => _marked(n, 'pin')).toList(),
      _ => [
        ...filtered.where((n) => _marked(n, 'pin')),
        ...filtered.where((n) => !_marked(n, 'pin')),
      ],
    };
    final hiddenSelection = _selectedNotes.isEmpty
        ? 0
        : _selectedNotes.length -
              visible.where((note) => _selectedNotes.contains(note.id)).length;
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide =
            constraints.maxWidth >= 760 && constraints.maxHeight >= 440;
        final phone = NoterTheme.mobileLayout(constraints.maxWidth);
        const foldersWidth = 220.0, previewWidth = 262.0;
        final showFolders = wide && _showNavigation;
        final filesWidth =
            constraints.maxWidth -
            (showFolders ? foldersWidth : 0) -
            previewWidth;
        _canPreview = wide && filesWidth >= 660 && constraints.maxHeight >= 480;
        final preview = _canPreview && !_selecting
            ? visible.where((note) => note.id == _previewId).firstOrNull
            : null;
        final content = Scaffold(
          key: _scaffold,
          drawer: wide
              ? null
              : Drawer(child: SafeArea(child: _navigation(showDivider: false))),
          appBar: widget.onWorkspaceSection != null
              ? null
              : AppBar(
                  leadingWidth: DocumentTabsChrome.leadingWidth(context),
                  leading: DocumentNavigation(child: _selectionOrFolders(wide)),
                  toolbarHeight: NoterTheme.headerHeight(context),
                  titleSpacing: _selecting ? 4 : null,
                  title: _selecting
                      ? Text(
                          '${_selectedNotes.length} selected',
                          overflow: TextOverflow.ellipsis,
                        )
                      : const Text('Notixer'),
                  actions: _selecting
                      ? _selectionActions(visible)
                      : [
                          IconButton(
                            tooltip:
                                widget.shortcuts?.tooltip(
                                  'Add to-do',
                                  AppShortcut.quickTodo,
                                ) ??
                                'Add to-do',
                            onPressed: _busy ? null : _quickTodo,
                            icon: const Icon(Icons.playlist_add),
                          ),
                          IconButton(
                            tooltip: 'Capture to Inbox',
                            onPressed: _busy ? null : _captureInbox,
                            icon: const Icon(Icons.move_to_inbox_outlined),
                          ),
                          if (!_hasOpenDocuments)
                            SyncButton(
                              controller: _sync,
                              disabled: _busy,
                              onSynchronized: _refresh,
                              onOpenDetails: _syncSettings,
                            ),
                          IconButton(
                            tooltip:
                                widget.shortcuts?.tooltip(
                                  'Knowledge hub',
                                  AppShortcut.knowledgeSearch,
                                ) ??
                                'Knowledge hub',
                            onPressed: _busy ? null : _knowledge,
                            icon: const Icon(Icons.manage_search),
                          ),
                          _libraryActions(),
                        ],
                ),
          body: SafeArea(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (showFolders)
                  SizedBox(width: foldersWidth, child: _navigation()),
                Expanded(
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1120),
                      child: _fileScroller(
                        context,
                        slivers: [
                          SliverPadding(
                            padding: EdgeInsets.all(phone ? 16 : 20),
                            sliver: SliverToBoxAdapter(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (widget.onWorkspaceSection != null)
                                    _embeddedFileHeader(context, visible, wide)
                                  else
                                    _libraryHeading(context, visible.length),
                                  if (!_selecting &&
                                      widget.onWorkspaceSection != null)
                                    _collections(),
                                  if (!_selecting &&
                                      widget.onWorkspaceSection == null) ...[
                                    const SizedBox(height: 10),
                                    _knowledgeLinks(),
                                  ],
                                  const SizedBox(height: 16),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: TextField(
                                          controller: _searchText,
                                          focusNode: _searchFocus,
                                          decoration: InputDecoration(
                                            hintText: 'Filter by file title',
                                            prefixIcon: const Icon(
                                              Icons.search,
                                            ),
                                            suffixIcon: _query.isEmpty
                                                ? null
                                                : IconButton(
                                                    tooltip:
                                                        'Clear title search',
                                                    onPressed:
                                                        _clearTitleSearch,
                                                    icon: const Icon(
                                                      Icons.clear,
                                                    ),
                                                  ),
                                          ),
                                          onChanged: (value) =>
                                              setState(() => _query = value),
                                          onSubmitted: (_) => _searchContents(),
                                        ),
                                      ),
                                      IconButton(
                                        tooltip: 'Search file contents',
                                        onPressed: _busy
                                            ? null
                                            : _searchContents,
                                        icon: const Icon(Icons.manage_search),
                                      ),
                                      if (!_selecting)
                                        IconButton(
                                          tooltip: 'Select files',
                                          onPressed:
                                              _busy || visible.every(_isOpen)
                                              ? null
                                              : () => setState(
                                                  () => _selecting = true,
                                                ),
                                          icon: const Icon(
                                            Icons.check_box_outlined,
                                          ),
                                        ),
                                      PopupMenuButton<_FileSort>(
                                        tooltip: 'Sort files',
                                        initialValue: _sort,
                                        onSelected: _sortFiles,
                                        icon: const Icon(Icons.sort),
                                        itemBuilder: (_) => [
                                          for (final sort in _FileSort.values)
                                            PopupMenuItem(
                                              value: sort,
                                              child: Text(sort.label),
                                            ),
                                        ],
                                      ),
                                      IconButton(
                                        tooltip: _grid
                                            ? 'List view'
                                            : 'Grid view',
                                        onPressed: () {
                                          _gridPreviewSettle?.cancel();
                                          _gridPreviewsReady.value = true;
                                          setState(() => _grid = !_grid);
                                          unawaited(
                                            _display.set('libraryGrid', _grid),
                                          );
                                        },
                                        icon: Icon(
                                          _grid
                                              ? Icons.view_list_outlined
                                              : Icons.grid_view_outlined,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 12),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [
                                      _typeMenu(),
                                      if (_tagFilter != null)
                                        InputChip(
                                          label: Text('#$_tagFilter'),
                                          deleteButtonTooltipMessage:
                                              'Clear tag filter',
                                          onDeleted: () =>
                                              setState(() => _tagFilter = null),
                                        ),
                                      FileDateFilterButton(
                                        value: _dateFilter,
                                        compact: true,
                                        onChanged: _busy
                                            ? null
                                            : (value) => setState(
                                                () => _dateFilter = value,
                                              ),
                                      ),
                                      if (_hasFilters)
                                        ActionChip(
                                          label: const Text('Reset filters'),
                                          onPressed: _resetFilters,
                                        ),
                                    ],
                                  ),
                                  if (!showFolders &&
                                      widget.onWorkspaceSection != null)
                                    _folderStrip(),
                                  if ((_selecting && visible.any(_isOpen)) ||
                                      (!_selecting &&
                                          visible.isNotEmpty &&
                                          visible.every(_isOpen)))
                                    const Padding(
                                      padding: EdgeInsets.only(top: 8),
                                      child: Text(
                                        'Close open tabs to select those files.',
                                      ),
                                    ),
                                  if (hiddenSelection > 0)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 8),
                                      child: Text(
                                        '$hiddenSelection selected outside the current filters.',
                                        style: Theme.of(
                                          context,
                                        ).textTheme.bodySmall,
                                      ),
                                    ),
                                  ListenableBuilder(
                                    listenable: _sync,
                                    builder: (context, _) =>
                                        _sync.enabled || _sync.error != null
                                        ? Padding(
                                            padding: const EdgeInsets.only(
                                              top: 12,
                                            ),
                                            child: Semantics(
                                              liveRegion: true,
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    _sync.error ?? _sync.status,
                                                    style: TextStyle(
                                                      color: _sync.error == null
                                                          ? null
                                                          : Theme.of(
                                                              context,
                                                            ).colorScheme.error,
                                                    ),
                                                  ),
                                                  SyncDetails(
                                                    controller: _sync,
                                                  ),
                                                  if (_sync.error != null)
                                                    TextButton(
                                                      onPressed: _busy
                                                          ? null
                                                          : _syncSettings,
                                                      child: const Text(
                                                        'Open sync details',
                                                      ),
                                                    ),
                                                ],
                                              ),
                                            ),
                                          )
                                        : const SizedBox.shrink(),
                                  ),
                                  BusyProgress(busy: _busy),
                                  if (_error != null)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 12),
                                      child: Text(
                                        _error!,
                                        style: TextStyle(
                                          color: Theme.of(
                                            context,
                                          ).colorScheme.error,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                          if (_loading)
                            const SliverFillRemaining(
                              hasScrollBody: false,
                              child: Center(child: CircularProgressIndicator()),
                            )
                          else if (visible.isEmpty)
                            SliverFillRemaining(
                              hasScrollBody: false,
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Center(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.edit_note,
                                        size: 64,
                                        color: Theme.of(
                                          context,
                                        ).colorScheme.primary,
                                      ),
                                      const SizedBox(height: 12),
                                      Text(
                                        _hasFilters
                                            ? 'No matching files found.'
                                            : 'Your first page is waiting for you.',
                                        textAlign: TextAlign.center,
                                        style: Theme.of(
                                          context,
                                        ).textTheme.titleLarge,
                                      ),
                                      const SizedBox(height: 8),
                                      if (_hasFilters)
                                        const Text(
                                          'Change or clear your filters.',
                                          textAlign: TextAlign.center,
                                        )
                                      else if (widget.onWorkspaceSection !=
                                          null)
                                        Wrap(
                                          spacing: 8,
                                          runSpacing: 8,
                                          alignment: WrapAlignment.center,
                                          children: [
                                            FilledButton.icon(
                                              onPressed: _busy ? null : _create,
                                              icon: const Icon(Icons.add),
                                              label: const Text(
                                                'Create a file',
                                              ),
                                            ),
                                            OutlinedButton.icon(
                                              onPressed: _busy ? null : _import,
                                              icon: const Icon(Icons.file_open),
                                              label: const Text(
                                                'Import a file',
                                              ),
                                            ),
                                          ],
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            )
                          else if (!_grid)
                            SliverPadding(
                              padding: EdgeInsets.fromLTRB(
                                phone ? 12 : 20,
                                0,
                                phone ? 12 : 20,
                                24,
                              ),
                              sliver: SliverList.builder(
                                itemCount: visible.length,
                                itemBuilder: (context, index) =>
                                    _noteRow(visible[index], compact: phone),
                              ),
                            )
                          else
                            SliverPadding(
                              padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
                              sliver: SliverGrid.builder(
                                gridDelegate: _FileGridDelegate(
                                  phone: phone,
                                  textSize: MediaQuery.textScalerOf(
                                    context,
                                  ).scale(16),
                                ),
                                itemCount: visible.length,
                                itemBuilder: (context, index) =>
                                    _noteCard(visible[index], compact: phone),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                if (preview != null)
                  WorkspaceSidebar(
                    trailing: true,
                    child: SizedBox(
                      width: previewWidth,
                      child: ListView(
                        padding: const EdgeInsets.all(12),
                        children: [
                          ListTile(
                            title: const Text('Preview'),
                            trailing: IconButton(
                              tooltip: 'Close file preview',
                              icon: const Icon(Icons.close),
                              onPressed: () =>
                                  setState(() => _previewId = null),
                            ),
                          ),
                          NotebookPreview(
                            key: ValueKey(preview.id),
                            note: preview,
                            cache: _previews,
                            height: 280,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            preview.title,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton.icon(
                              onPressed: _noteTap(preview),
                              icon: const Icon(Icons.open_in_new),
                              label: const Text('Open file'),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
        return PopScope(
          canPop: !widget.active || !_selecting,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && widget.active && _selecting && !_busy) {
              _closeSelection();
            }
          },
          child: !_selecting || widget.onWorkspaceSection == null
              ? content
              : Stack(
                  children: [
                    Positioned.fill(
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 60),
                        child: content,
                      ),
                    ),
                    Positioned(
                      left: 8,
                      bottom: 4,
                      right: 8,
                      child: Center(
                        child: Material(
                          elevation: 4,
                          borderRadius: BorderRadius.circular(18),
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: _selectionActions(visible),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
        );
      },
    );
  }

  List<Widget> _selectionActions(List<Notebook> visible) {
    final ids = visible.where((note) => !_isOpen(note)).map((note) => note.id);
    final allSelected = ids.every(_selectedNotes.contains);
    return [
      IconButton(
        tooltip: allSelected && ids.isNotEmpty
            ? 'Deselect visible files'
            : 'Select all visible files',
        onPressed: _busy || ids.isEmpty
            ? null
            : () => setState(() {
                if (allSelected) {
                  _selectedNotes.removeAll(ids);
                } else {
                  _selectedNotes.addAll(ids);
                }
              }),
        icon: Icon(
          allSelected && ids.isNotEmpty ? Icons.deselect : Icons.select_all,
        ),
      ),
      IconButton(
        tooltip: 'Move selected files',
        onPressed: _busy || _selectedNotes.isEmpty ? null : _moveSelected,
        icon: const Icon(Icons.drive_file_move_outline),
      ),
      IconButton(
        tooltip: 'Add tag to selected files',
        onPressed: _busy || _selectedNotes.isEmpty ? null : _tagSelected,
        icon: const Icon(Icons.sell_outlined),
      ),
      IconButton(
        tooltip: 'Move selected files to trash',
        onPressed: _busy || _selectedNotes.isEmpty ? null : _deleteSelected,
        icon: const Icon(Icons.delete_outline),
      ),
    ];
  }

  Widget _selectionOrFolders(bool wide) => _selecting
      ? IconButton(
          tooltip: 'Close selection',
          onPressed: _busy ? null : _closeSelection,
          icon: const Icon(Icons.close),
        )
      : IconButton(
          tooltip: wide && _showNavigation ? 'Hide folders' : 'Show folders',
          icon: Icon(
            wide && _showNavigation
                ? Icons.folder_open_outlined
                : Icons.folder_outlined,
          ),
          onPressed: () {
            if (!wide) {
              _scaffold.currentState?.openDrawer();
              return;
            }
            setState(() => _showNavigation = !_showNavigation);
            widget.repository.catalog.displayPreferences
                .set('librarySidebar', _showNavigation)
                .catchError((Object _) {});
          },
        );

  void _searchContents() {
    final view = KnowledgeView(
      'Files',
      query: _query,
      kind: switch (_kind) {
        'todo' || 'markdown' || 'pdf' || 'media' => _kind,
        _ => 'all',
      },
      folder: _folderFilter == '' ? KnowledgeView.unfiled : _folderFilter ?? '',
      tag: _tagFilter ?? '',
      dateFilter: _dateFilter,
    );
    if (widget.onSearch case final search?) {
      search(view);
    } else {
      unawaited(_knowledge(initialView: view));
    }
  }

  Widget _embeddedFileHeader(
    BuildContext context,
    List<Notebook> visible,
    bool wide,
  ) => Wrap(
    crossAxisAlignment: WrapCrossAlignment.center,
    spacing: 6,
    children: [
      _selectionOrFolders(wide),
      if (_selecting) ...[
        Text('${_selectedNotes.length} selected'),
      ] else ...[
        _libraryHeading(context, visible.length),
        IconButton(
          tooltip: 'Reload files',
          onPressed: _busy ? null : _refresh,
          icon: const Icon(Icons.refresh),
        ),
      ],
    ],
  );

  Widget _libraryHeading(BuildContext context, int count) {
    final theme = Theme.of(context);
    final folder = _folderFilter == ''
        ? 'Unfiled'
        : widget.repository.catalog.folderName(_folderFilter) ?? 'All files';
    return Wrap(
      spacing: 20,
      runSpacing: 12,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_folderFilter != null)
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  TextButton(
                    onPressed: () => setState(() => _folderFilter = null),
                    child: const Text('Files'),
                  ),
                  for (final f
                      in widget.repository.catalog.folders
                          .where((f) => folder.startsWith('${f.name}/'))
                          .toList()
                        ..sort(
                          (a, b) => a.name.length.compareTo(b.name.length),
                        )) ...[
                    const Icon(Icons.chevron_right, size: 14),
                    TextButton(
                      onPressed: () => setState(() => _folderFilter = f.id),
                      child: Text(f.name.split('/').last),
                    ),
                  ],
                  const Icon(Icons.chevron_right, size: 14),
                ],
              ),
            Text(
              folder,
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '$count ${count == 1 ? 'file' : 'files'}'
              ' · ${_sort.label}',
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
        if (widget.onWorkspaceSection == null)
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: _busy ? null : _create,
                icon: const Icon(Icons.add),
                label: const Text('New file'),
              ),
              OutlinedButton.icon(
                onPressed: _busy ? null : _import,
                icon: const Icon(Icons.file_open_outlined),
                label: const Text('Import file'),
              ),
            ],
          ),
      ],
    );
  }

  Future<void> _liveCanvas() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => LiveHostPage(
          repository: widget.repository,
          sync: _sync,
          onSaved: (note) => unawaited(_syncChangedNote(note)),
        ),
      ),
    );
    if (mounted) await _refresh();
  }

  Widget _libraryActions() => PopupMenuButton<VoidCallback>(
    tooltip: 'Library actions',
    onSelected: (action) => action(),
    itemBuilder: (_) => [
      PopupMenuItem(
        value: _liveCanvas,
        enabled: !_busy,
        child: const Text('Live Canvas'),
      ),
      PopupMenuItem(
        value: _searchPdfs,
        enabled: !_busy && _notes.any((n) => n.isPdf),
        child: const Text('Search PDFs'),
      ),
      PopupMenuItem(
        value: _graphView,
        enabled: !_busy,
        child: const Text('Graph view'),
      ),
      PopupMenuItem(
        value: _study,
        enabled: !_busy,
        child: const Text('Study today'),
      ),
      PopupMenuItem(
        value: _templates,
        enabled: !_busy,
        child: const Text('Notebook templates'),
      ),
      const PopupMenuDivider(),
      if (_recoverableCaptures.isNotEmpty)
        PopupMenuItem(
          value: _recoverCapture,
          enabled: !_busy,
          child: const Text('Recover captured media'),
        ),
      PopupMenuItem(
        value: _recovery,
        enabled: !_busy,
        child: const Text('Trash'),
      ),
      PopupMenuItem(
        value: _refresh,
        enabled: !_busy,
        child: const Text('Reload files'),
      ),
      const PopupMenuDivider(),
      PopupMenuItem(
        value: _syncSettings,
        enabled: !_busy && !_hasOpenDocuments,
        child: Text(
          _hasOpenDocuments
              ? 'Sync settings (close open tabs)'
              : 'Sync settings',
        ),
      ),
      if (widget.onSettings != null)
        PopupMenuItem(
          value: widget.onSettings,
          enabled: !_busy,
          child: const Text('Settings'),
        ),
    ],
  );

  Widget _navigation({bool showDivider = true}) => LibraryNavigation(
    display: _display,
    showDivider: showDivider,
    notes: _settingsSync ? _notes : _notes.where(_sync.includesNote).toList(),
    folders: widget.repository.catalog.folders,
    folder: _folderFilter,
    tag: _tagFilter,
    enabled: !_busy,
    onInbox: widget.onWorkspaceSection == null
        ? null
        : () => _openFromSidebar('Inbox'),
    onTags: widget.onWorkspaceSection == null
        ? null
        : () => _openFromSidebar('Tags'),
    onTrash: widget.onWorkspaceSection == null
        ? null
        : () {
            _scaffold.currentState?.closeDrawer();
            _recovery();
          },
    onFolder: (value) {
      setState(() => _folderFilter = value);
      _scaffold.currentState?.closeDrawer();
    },
    onTag: (value) {
      setState(() => _tagFilter = value);
      _scaffold.currentState?.closeDrawer();
    },
    onManage: () {
      _scaffold.currentState?.closeDrawer();
      _folders();
    },
  );

  void _openFromSidebar(String section) {
    _scaffold.currentState?.closeDrawer();
    _openWorkspaceSection(section);
  }

  bool get _hasFilters =>
      _query.isNotEmpty ||
      _folderFilter != null ||
      _tagFilter != null ||
      _dateFilter != null ||
      _kind != 'all';

  Widget _noteActions(Notebook note) => PopupMenuButton<String>(
    tooltip: _isOpen(note)
        ? 'Open note: actions available after closing the tab'
        : 'File actions',
    enabled: !_busy && !_isOpen(note),
    onSelected: (value) => switch (value) {
      'pin' => _mark(note, 'pin'),
      'favorite' => _mark(note, 'favorite'),
      'accept-conflict' => _resolveSettingConflict(note, accept: true),
      'archive-conflict' => _resolveSettingConflict(note, accept: false),
      'export' => _exportFile(note),
      'rename' => _rename(note),
      'organize' => _organize(note),
      'history' => _recovery(note: note),
      'preview' => setState(() => _previewId = note.id),
      _ => _delete(note),
    },
    itemBuilder: (_) => [
      if (note.isSettingsConflict && !note.isArchivedSettingsConflict) ...[
        const PopupMenuItem(
          value: 'accept-conflict',
          child: Text('Apply alternative setting'),
        ),
        const PopupMenuItem(
          value: 'archive-conflict',
          child: Text('Keep current setting and archive'),
        ),
      ],
      PopupMenuItem(
        value: 'pin',
        child: Text(_marked(note, 'pin') ? 'Unpin file' : 'Pin file'),
      ),
      PopupMenuItem(
        value: 'favorite',
        child: Text(
          _marked(note, 'favorite')
              ? 'Remove from favorites'
              : 'Add to favorites',
        ),
      ),
      if (_canPreview)
        const PopupMenuItem(value: 'preview', child: Text('Preview')),
      PopupMenuItem(
        value: 'export',
        child: Text(note.isTodoList ? 'Export Notixer archive' : 'Export file'),
      ),
      const PopupMenuItem(value: 'rename', child: Text('Rename')),
      const PopupMenuItem(value: 'organize', child: Text('Folder and tags')),
      const PopupMenuItem(value: 'history', child: Text('Version history')),
      const PopupMenuItem(value: 'delete', child: Text('Delete')),
    ],
  );

  Widget _fileScroller(BuildContext context, {required List<Widget> slivers}) =>
      Scrollbar(
        controller: _filesScroll,
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
          child: NotificationListener<ScrollNotification>(
            onNotification: (notification) {
              if (!_grid || notification.depth != 0) return false;
              if (notification is ScrollStartNotification ||
                  notification is ScrollUpdateNotification ||
                  notification is OverscrollNotification) {
                _gridPreviewSettle?.cancel();
                _gridPreviewsReady.value = false;
              } else if (notification is ScrollEndNotification) {
                _gridPreviewSettle?.cancel();
                // Wheel events can each report an immediate scroll end.
                _gridPreviewSettle = Timer(
                  const Duration(milliseconds: 120),
                  () {
                    _gridPreviewsReady.value = true;
                  },
                );
              }
              return false;
            },
            child: CustomScrollView(controller: _filesScroll, slivers: slivers),
          ),
        ),
      );

  Widget _noteControl(Notebook note) {
    if (!_selecting) return _noteActions(note);
    return Checkbox(
      semanticLabel: _isOpen(note)
          ? 'Close the open note to select it'
          : 'Select ${note.title}',
      value: _selectedNotes.contains(note.id),
      onChanged: _busy || _isOpen(note) ? null : (_) => _toggleSelection(note),
    );
  }

  VoidCallback? _noteTap(Notebook note) => _busy
      ? null
      : _selecting
      ? (_isOpen(note) ? null : () => _toggleSelection(note))
      : () => _perform(
          () => _open(note),
          autoSync: widget.onOpenNotebook == null,
        );

  Widget _noteRow(Notebook note, {required bool compact}) {
    final date = note.modified.toLocal();
    final organization = [
      if (note.folderId != null)
        widget.repository.catalog.folderName(note.folderId) ?? 'Unfiled',
      ...note.tags.map((tag) => '#$tag'),
    ].join(' · ');
    final type = note.isMedia
        ? note.mediaFormat!.kindLabel
        : note.isTodoList
        ? 'To-do list'
        : note.isFlashcardDeck
        ? 'Flashcard deck'
        : note.isMarkdown
        ? 'Markdown'
        : note.paper == 'pdf'
        ? 'PDF'
        : note.paper == 'lined'
        ? 'Ruled'
        : note.paper == 'grid'
        ? 'Grid'
        : 'Blank';
    final density = _display.density;
    final gap = density == null
        ? 10.0
        : (density.index == 2
              ? 4.0
              : density.index == 1
              ? 8.0
              : 12.0);
    final card = Card(
      key: ValueKey('library-row-${note.id}'),
      color: _selectedNotes.contains(note.id)
          ? Theme.of(context).colorScheme.primaryContainer
          : null,
      shape: const RoundedRectangleBorder(),
      child: InkWell(
        onTap: _noteTap(note),
        onLongPress: _busy || _isOpen(note)
            ? null
            : () => _toggleSelection(note),
        hoverColor: Theme.of(context).colorScheme.surfaceContainerHighest,
        focusColor: Theme.of(context).colorScheme.primaryContainer,
        child: Container(
          constraints: BoxConstraints(
            minHeight: density == null
                ? (compact ? 76 : 64)
                : density.height + 8,
          ),
          padding: EdgeInsets.symmetric(horizontal: gap, vertical: gap / 2),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: Theme.of(context).colorScheme.outlineVariant,
              ),
            ),
          ),
          child: Row(
            children: [
              if (_display.flag('landscapes', true) &&
                  !note.isMedia &&
                  !note.isTodoList &&
                  !note.isFlashcardDeck)
                SizedBox(
                  width: density?.height ?? 40,
                  height: density?.height ?? 48,
                  child: LandscapeCover(note.id),
                )
              else
                Container(
                  width: density?.height ?? 36,
                  height: density?.height ?? 40,
                  decoration: BoxDecoration(
                    color: Theme.of(
                      context,
                    ).colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Icon(
                    note.isMedia
                        ? mediaIcon(note.mediaFormat!)
                        : note.isTodoList
                        ? Icons.checklist
                        : note.isMarkdown
                        ? Icons.description_outlined
                        : Icons.picture_as_pdf_outlined,
                    size: density?.icon ?? 20,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      note.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    _progress(note),
                    SizedBox(height: gap / 2),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (_marked(note, 'pin'))
                          const Icon(
                            Icons.push_pin,
                            size: 15,
                            semanticLabel: 'Pinned',
                          ),
                        if (_marked(note, 'favorite'))
                          const Icon(
                            Icons.star,
                            size: 15,
                            semanticLabel: 'Favorite',
                          ),
                        DocumentTypeBadge(type),
                        if (compact)
                          Text(
                            MaterialLocalizations.of(
                              context,
                            ).formatShortDate(date),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                      ],
                    ),
                    if (organization.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          organization,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                  ],
                ),
              ),
              if (!compact)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Text(
                    MaterialLocalizations.of(context).formatShortDate(date),
                    semanticsLabel:
                        'Modified on ${MaterialLocalizations.of(context).formatShortDate(date)}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              _noteControl(note),
            ],
          ),
        ),
      ),
    );
    return Semantics(
      selected: _selecting ? _selectedNotes.contains(note.id) : null,
      child: card,
    );
  }

  Widget _noteCard(Notebook note, {required bool compact}) {
    final date = note.modified.toLocal();
    final card = Card(
      color: _selectedNotes.contains(note.id)
          ? Theme.of(context).colorScheme.primaryContainer
          : null,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _noteTap(note),
        onLongPress: _busy || _isOpen(note)
            ? null
            : () => _toggleSelection(note),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Stack(
              children: [
                if (note.isPdf)
                  NotebookGridPdfPreview(
                    key: ValueKey(note.id),
                    note: note,
                    cache: _previews,
                    height: compact ? 146 : 206,
                    active: widget.active,
                    ready: _gridPreviewsReady,
                  )
                else
                  NotebookPreview(
                    key: ValueKey(note.id),
                    note: note,
                    cache: _previews,
                    height: compact ? 146 : 206,
                  ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: _progress(note),
                ),
                if (_marked(note, 'pin') || _marked(note, 'favorite'))
                  Positioned(
                    left: 6,
                    top: 6,
                    child: Material(
                      shape: const StadiumBorder(),
                      child: Padding(
                        padding: const EdgeInsets.all(5),
                        child: Row(
                          children: [
                            if (_marked(note, 'pin'))
                              const Icon(Icons.push_pin, size: 16),
                            if (_marked(note, 'favorite'))
                              const Icon(Icons.star, size: 16),
                          ],
                        ),
                      ),
                    ),
                  ),
                Positioned(
                  top: 4,
                  right: 4,
                  child: Material(
                    color: Theme.of(context).colorScheme.surface,
                    shape: const StadiumBorder(),
                    child: _noteControl(note),
                  ),
                ),
              ],
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      note.title,
                      maxLines: compact ? 1 : 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const Spacer(),
                    if (note.folderId != null || note.tags.isNotEmpty)
                      Text(
                        [
                          if (note.folderId != null)
                            widget.repository.catalog.folderName(
                                  note.folderId,
                                ) ??
                                'Unfiled',
                          ...note.tags.map((t) => '#$t'),
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    const SizedBox(height: 6),
                    Text(
                      MaterialLocalizations.of(context).formatShortDate(date),
                      semanticsLabel:
                          'Modified on ${MaterialLocalizations.of(context).formatShortDate(date)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
    return Semantics(
      selected: _selecting ? _selectedNotes.contains(note.id) : null,
      child: card,
    );
  }
}

class _FileGridDelegate extends SliverGridDelegate {
  const _FileGridDelegate({required this.phone, required this.textSize});

  final bool phone;
  final double textSize;

  @override
  SliverGridLayout getLayout(SliverConstraints constraints) {
    final width = constraints.crossAxisExtent;
    return SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: textSize > 24 || width < 300 ? 1 : (width < 840 ? 2 : 3),
      mainAxisExtent: (phone ? 276 : 340) + (textSize / 16 - 1) * 100,
      mainAxisSpacing: 16,
      crossAxisSpacing: 12,
    ).getLayout(constraints);
  }

  @override
  bool shouldRelayout(_FileGridDelegate oldDelegate) =>
      phone != oldDelegate.phone || textSize != oldDelegate.textSize;
}

typedef _NewFileChoice = ({
  String title,
  String paper,
  NoteTemplate? pdfTemplate,
  MarkdownTemplate? markdownTemplate,
  int lineColor,
});

class _NewNoteDialog extends StatefulWidget {
  const _NewNoteDialog({required this.repository, required this.type});
  final String type;
  final LocalNotebookRepository repository;
  @override
  State<_NewNoteDialog> createState() => _NewNoteDialogState();
}

class _NewNoteDialogState extends State<_NewNoteDialog> {
  static const _lineColors = {
    0xDCE4EC: 'Light gray',
    0x77889F: 'Slate',
    0xA5C6EB: 'Blue',
    0xA7CDAC: 'Green',
    0xE6B5B5: 'Rose',
  };
  final _title = TextEditingController();
  final _hexColor = TextEditingController(text: 'DCE4EC');
  late String _type = widget.type;
  String _paper = 'blank';
  int _lineColor = 0xDCE4EC;
  bool _customColor = false, _choosingTemplate = false;
  NoteTemplate? _pdfTemplate;
  MarkdownTemplate? _markdownTemplate;
  bool get _showColor =>
      _type == 'notebook' && _pdfTemplate == null && _paper != 'blank';
  int? get _customValue {
    final hex = _hexColor.text.trim().replaceFirst('#', '');
    return RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(hex)
        ? int.parse(hex, radix: 16)
        : null;
  }

  @override
  void dispose() {
    _title.dispose();
    _hexColor.dispose();
    super.dispose();
  }

  void _submit({bool media = false}) {
    if (!media && _showColor && _customColor && _customValue == null) return;
    final title = _title.text.trim();
    Navigator.pop(context, (
      title: title.isEmpty && !media ? 'Untitled' : title,
      paper: media ? 'media' : (_type == 'notebook' ? _paper : _type),
      pdfTemplate: _type == 'notebook' ? _pdfTemplate : null,
      markdownTemplate: _type == 'markdown' ? _markdownTemplate : null,
      lineColor: _showColor
          ? (_customColor ? _customValue ?? _lineColor : _lineColor)
          : 0xDCE4EC,
    ));
  }

  Future<void> _chooseTemplate() async {
    final type = _type;
    setState(() => _choosingTemplate = true);
    try {
      if (type == 'notebook') {
        final chosen = await pickTemplate(context, widget.repository.templates);
        if (mounted && _type == type && chosen != null) {
          setState(() => _pdfTemplate = chosen);
        }
        return;
      }
      final store = KnowledgeStore(widget.repository);
      await store.load();
      if (!mounted || _type != type) return;
      final chosen = await showDialog<MarkdownTemplate>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('Choose Markdown template'),
          children: [
            for (final template in store.templates)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, template),
                child: Text(template.name),
              ),
            if (store.templates.isEmpty)
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text('Create templates in More → Templates.'),
              ),
          ],
        ),
      );
      if (mounted && _type == type && chosen != null) {
        setState(() => _markdownTemplate = chosen);
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not load templates: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _choosingTemplate = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final templateName = switch (_type) {
      'notebook' when _pdfTemplate != null =>
        '${_pdfTemplate!.name} · ${_pdfTemplate!.pageCount} ${_pdfTemplate!.pageCount == 1 ? 'page' : 'pages'}',
      'markdown' => _markdownTemplate?.name,
      _ => null,
    };
    return AlertDialog(
      scrollable: true,
      title: const Text('New file'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _title,
              autofocus: switch (Theme.of(context).platform) {
                TargetPlatform.android || TargetPlatform.iOS => false,
                _ => true,
              },
              maxLength: 120,
              decoration: const InputDecoration(
                labelText: 'Title',
                hintText: 'Untitled',
              ),
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _submit(),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              key: const ValueKey('new-file-type'),
              initialValue: _type,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'File type'),
              items: const [
                DropdownMenuItem(value: 'notebook', child: Text('Notebook')),
                DropdownMenuItem(value: 'markdown', child: Text('Markdown')),
                DropdownMenuItem(value: 'todo', child: Text('To-do list')),
                DropdownMenuItem(
                  value: 'flashcards',
                  child: Text('Flashcard deck'),
                ),
              ],
              onChanged: (value) => setState(() => _type = value!),
            ),
            if (_type == 'notebook' && _pdfTemplate == null) ...[
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                key: const ValueKey('new-file-paper'),
                initialValue: _paper,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Paper'),
                items: const [
                  DropdownMenuItem(value: 'blank', child: Text('Blank')),
                  DropdownMenuItem(value: 'lined', child: Text('Ruled')),
                  DropdownMenuItem(value: 'grid', child: Text('Grid')),
                ],
                onChanged: (value) => setState(() => _paper = value!),
              ),
            ],
            if (_showColor) ...[
              const SizedBox(height: 12),
              DropdownButtonFormField<int>(
                initialValue: _customColor ? -1 : _lineColor,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Line color'),
                items: [
                  for (final entry in _lineColors.entries)
                    DropdownMenuItem(
                      value: entry.key,
                      child: Row(
                        children: [
                          Icon(
                            Icons.square_rounded,
                            color: Color(0xFF000000 | entry.key),
                          ),
                          const SizedBox(width: 8),
                          Text(entry.value),
                        ],
                      ),
                    ),
                  const DropdownMenuItem(value: -1, child: Text('Custom')),
                ],
                onChanged: (value) => setState(() {
                  _customColor = value == -1;
                  if (!_customColor) _lineColor = value!;
                }),
              ),
              if (_customColor)
                TextField(
                  controller: _hexColor,
                  decoration: InputDecoration(
                    labelText: 'Custom line color',
                    errorText: _customValue == null
                        ? 'Enter six hexadecimal digits'
                        : null,
                  ),
                  onChanged: (_) => setState(() {}),
                ),
            ],
            if (templateName != null) ...[
              const SizedBox(height: 12),
              Text(templateName),
              TextButton(
                onPressed: () => setState(() {
                  if (_type == 'notebook') {
                    _pdfTemplate = null;
                  } else {
                    _markdownTemplate = null;
                  }
                }),
                child: const Text('Remove template'),
              ),
            ],
            if (_type != 'todo')
              TextButton.icon(
                onPressed: _choosingTemplate ? null : _chooseTemplate,
                icon: const Icon(Icons.dashboard_customize_outlined),
                label: const Text('Choose template'),
              ),
            TextButton.icon(
              onPressed: () => _submit(media: true),
              icon: const Icon(Icons.add_photo_alternate_outlined),
              label: const Text('Add media'),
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
          onPressed: _showColor && _customColor && _customValue == null
              ? null
              : _submit,
          child: const Text('Create'),
        ),
      ],
    );
  }
}

class _TitleDialog extends StatefulWidget {
  const _TitleDialog({
    required this.initial,
    this.title = 'Rename file',
    this.label = 'Title',
    this.submitLabel = 'Save',
  });
  final String initial, title, label, submitLabel;
  @override
  State<_TitleDialog> createState() => _TitleDialogState();
}

class _TitleDialogState extends State<_TitleDialog> {
  late final _text = TextEditingController(text: widget.initial);
  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(widget.title),
    content: TextField(
      controller: _text,
      autofocus: true,
      maxLength: 120,
      decoration: InputDecoration(labelText: widget.label),
      onChanged: (_) => setState(() {}),
      onSubmitted: (value) {
        if (value.trim().isNotEmpty) Navigator.pop(context, value.trim());
      },
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: _text.text.trim().isEmpty
            ? null
            : () => Navigator.pop(context, _text.text.trim()),
        child: Text(widget.submitLabel),
      ),
    ],
  );
}
