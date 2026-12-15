import 'customization.dart';
import '../data/display_preferences.dart';
import 'media_page.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/file_gateway.dart';
import '../data/linked_tasks.dart';
import '../data/notebook.dart';
import '../data/knowledge.dart';
import '../data/keyboard_shortcuts.dart';
import '../data/markdown_document.dart';
import '../data/quick_todos.dart';
import '../input/stylus_eraser.dart';
import '../live/desktop_live_broadcasts.dart';
import '../sync/sync_controller.dart';
import 'document_tab.dart';
import 'workspace_chrome.dart';
import 'editor.dart';
import 'flashcard_deck_page.dart';
import 'flashcard_profiles_page.dart';
import 'library.dart';
import 'keyboard_settings.dart';
import 'journal_template_dialog.dart';
import 'markdown_editor.dart';
import 'todo_list_page.dart';
import 'todo_timer.dart';
import 'knowledge_page.dart';
import 'study_page.dart';
import 'sync_page.dart';
import 'workspace_navigation.dart';
import 'quick_switcher.dart';
import 'note_picker.dart';
import 'workspace_today.dart';
import 'action_error.dart';

enum _FileConflictAction { replace, keepBoth, delete }

class _OpenDocument {
  _OpenDocument(
    this.note,
    this.bytes,
    this.anchor,
    KeyboardShortcuts shortcuts, {
    required this.startDrawing,
  }) : controller = DocumentTabController(note.title, shortcuts: shortcuts);
  final Notebook note;
  final Uint8List bytes;
  final String? anchor;
  final bool startDrawing;
  int? get initialPdfPage {
    final page = markdownPdfPage(anchor ?? '');
    return page == null ? null : page - 1;
  }

  final DocumentTabController controller;
}

/// Tabs own mounted editor instances, including undo, zoom and unsaved changes.
class DocumentWorkspace extends StatefulWidget {
  const DocumentWorkspace({
    super.key,
    required this.repository,
    this.initialArea = WorkspaceArea.today,
    this.onAppearanceChanged,
  });
  final LocalNotebookRepository repository;
  final WorkspaceArea initialArea;
  final ValueChanged<ThemeMode>? onAppearanceChanged;
  @override
  State<DocumentWorkspace> createState() => DocumentWorkspaceState();
}

class DocumentWorkspaceState extends State<DocumentWorkspace>
    with WidgetsBindingObserver {
  final _tabs = <_OpenDocument>[];
  final _library = LibraryWorkspaceController();
  final _workspaceFocus = FocusNode(debugLabel: 'Document workspace');
  late final _shortcuts = KeyboardShortcuts(
    File('${widget.repository.directory.path}/${KeyboardShortcuts.fileName}'),
  );
  String? _opening;
  late final _sync = SyncController(widget.repository)
    ..isOpen = (id) =>
        id == _opening ||
        _pdfSessions.contains(id) ||
        _tabs.any((tab) => tab.note.id == id);
  late final _pdfSessions = WorkspacePdfSessions(widget.repository);
  static const _destinations = [
    WorkspaceArea.today,
    WorkspaceArea.files,
    WorkspaceArea.tasks,
    WorkspaceArea.board,
    WorkspaceArea.study,
    WorkspaceArea.journal,
    WorkspaceArea.views,
    WorkspaceArea.more,
  ];
  late WorkspaceArea _area = widget.initialArea;
  final _areaHistory = <WorkspaceArea>[];
  late final Set<WorkspaceArea> _visited = {WorkspaceArea.files, _area};
  int _homeRevision = 0, _request = 0;
  String? _requestedTaskView;
  String _settingsQuery = '';
  bool _addJournalEntry = false, _showJournalToday = false;
  DateTime? _lastSyncedAt;
  bool _settingsSync = true;
  List<String> _recent = [];
  bool _hasOpenedDocument = false;
  Future<void> _recentWrites = Future.value();
  File get _recentFile =>
      File('${widget.repository.directory.path}/.workspace-recent.json');
  int _selected = -1;
  bool _busy = false, _showTabs = true;
  bool _shortcutRunning = false;
  Future<bool> Function()? _previousClose, _previousWorkspaceClose;
  StylusEraser? Function(PointerEvent)? _previousResolver;
  bool Function(PointerEvent)? _previousInterceptor;
  late final Future<bool> Function() _closeHandler = saveAll;
  late final StylusEraser? Function(PointerEvent) _resolver = _resolve;
  late final bool Function(PointerEvent) _interceptor = _intercept;
  List<String> get openNotebookIds =>
      List.unmodifiable(_tabs.map((tab) => tab.note.id));
  String? get activeNotebookId =>
      _selected < 0 ? null : _tabs[_selected].note.id;

  final _runningTimers = <String, KnowledgeTask>{};
  final _timerChanges = <String, int>{};
  int _timerRevision = 0, _timerDiscovery = 0;
  bool _discoveringTimers = false;
  late final _timerListener = _timerChanged;

  String _timerKey(KnowledgeTask task) => '${task.note.id}:${task.anchor}';

  void _timerChanged(KnowledgeTask previous, KnowledgeTask? current) {
    if (!mounted) return;
    final key = _timerKey(previous);
    final todo = current?.todo;
    final added = todo != null && todo.timerStartedAt != null && !todo.done
        ? current
        : null;
    if (added == null &&
        !_runningTimers.containsKey(key) &&
        previous.todo?.timerStartedAt == null) {
      return;
    }
    if (_discoveringTimers) {
      final revision = ++_timerRevision;
      _timerChanges[key] = revision;
      if (added != null) _timerChanges[_timerKey(added)] = revision;
    }
    setState(() {
      _runningTimers.remove(key);
      if (added != null) _runningTimers[_timerKey(added)] = added;
    });
  }

  Future<void> _discoverRunningTimers() async {
    final request = ++_timerDiscovery;
    final revision = _timerRevision;
    _discoveringTimers = true;
    try {
      final scan = await KnowledgeStore(widget.repository).scan(
        const KnowledgeView('', openTasks: true),
        includeNote: _sync.includesNote,
        cancelled: () => !mounted || request != _timerDiscovery,
      );
      if (!mounted || request != _timerDiscovery) return;
      final found = {
        for (final task in scan.tasks)
          if (task.todo?.timerStartedAt != null && !task.todo!.done)
            _timerKey(task): task,
      };
      final next = {
        for (final entry in found.entries)
          if ((_timerChanges[entry.key] ?? 0) <= revision)
            entry.key: entry.value,
        for (final entry in _runningTimers.entries)
          if ((_timerChanges[entry.key] ?? 0) > revision)
            entry.key: entry.value,
      };
      if (next.isEmpty && _runningTimers.isEmpty) return;
      setState(() {
        _runningTimers
          ..clear()
          ..addAll(next);
      });
    } on FileSystemException {
      // A failed background scan does not discard the known running timers.
    } finally {
      if (request == _timerDiscovery) {
        _discoveringTimers = false;
        _timerChanges.clear();
      }
    }
  }

  Widget _timerHeader(KnowledgeTask task) {
    var current = task;
    final store = KnowledgeStore(widget.repository);
    return TodoTimer(
      key: ValueKey(_timerKey(task)),
      headerIndicator: true,
      todo: task.todo!,
      onChanged: ({timer, workTime, countdown}) async {
        try {
          final previous = current;
          final updated = switch (current.quickTodo) {
            final quick? => current.afterQuickTodoTimerEdit(
              await store.changeQuickTodoTimer(
                quick.id,
                timer: timer,
                workTime: workTime,
                countdown: countdown,
              ),
            ),
            null => await _changeHeaderDocumentTask(
              current.withTimer(
                timer: timer,
                workTime: workTime,
                countdown: countdown,
              ),
            ),
          };
          if (updated == null) return null;
          current = updated;
          _timerChanged(previous, current);
          if (mounted) setState(() => _homeRevision++);
          _syncHeaderTask(current);
          return current.todo;
        } catch (_) {
          unawaited(_discoverRunningTimers());
          rethrow;
        }
      },
      onComplete: () async {
        if (current.quickTodo case final quick?) {
          await store.changeTaskStatus(quick, true);
        } else {
          await _changeHeaderDocumentTask(current);
        }
        _timerChanged(current, null);
        if (mounted) setState(() => _homeRevision++);
        _syncHeaderTask(current);
        return true;
      },
    );
  }

  Future<KnowledgeTask?> _changeHeaderDocumentTask(KnowledgeTask task) async {
    if (!await FileGateway.prepareClose()) {
      throw const FormatException(
        'Save open files before changing the focus timer.',
      );
    }
    return _changeKnowledgeTask(task);
  }

  void _syncHeaderTask(KnowledgeTask task) {
    final note = task.quickTodo == null ? task.note : null;
    if (note != null && openNotebookIds.contains(note.id)) return;
    unawaited(_library.syncJournal?.call(note));
  }

  KnowledgeTask? get _activeTimer {
    KnowledgeTask? latest;
    for (final task in _runningTimers.values) {
      if (latest == null ||
          task.todo!.timerStartedAt!.isAfter(latest.todo!.timerStartedAt!)) {
        latest = task;
      }
    }
    return latest;
  }

  Future<KnowledgeTask?> _changeKnowledgeTask(KnowledgeTask task) async {
    final tabs = _tabs.where((tab) => tab.note.id == task.note.id);
    final updated = tabs.firstOrNull?.controller.changeTask;
    final result =
        await (updated ?? KnowledgeStore(widget.repository).changeTask)(task);
    if (mounted && task.timerAction == null && task.workTime == null) {
      setState(() => _homeRevision++);
    }
    return result;
  }

  Future<void> _refreshOpenDocuments() async {
    await _shortcuts.reload();
    for (final tab in _tabs.toList()) {
      await tab.controller.refreshMetadata?.call();
    }
    if (mounted) unawaited(_discoverRunningTimers());
  }

  Map<String, String> _openMarkdownSources() => {
    for (final tab in _tabs) tab.note.id: ?tab.controller.currentSource?.call(),
  };

  Future<void> _syncLinkedTask(
    String linkId,
    bool done, {
    String? excludeNoteId,
    TodoStage? stage,
    bool reopenCompleted = true,
  }) async {
    var failures = const <String>[];
    final updated = await syncLinkedTaskStatus(
      widget.repository,
      linkId,
      done: done,
      stage: stage,
      reopenCompleted: reopenCompleted,
      excludeNoteId: excludeNoteId,
      onFailures: (errors) => failures = errors,
      updateOpenNote: (noteId, id, checked) async {
        final tab = _tabs.where((t) => t.note.id == noteId).firstOrNull;
        final handler = tab?.controller.syncLinkedTask;
        if (handler == null) return false;
        return handler(
          id,
          checked,
          stage: stage,
          reopenCompleted: reopenCompleted,
        );
      },
    );
    if (mounted) setState(() => _homeRevision++);
    if (updated.isNotEmpty) {
      unawaited(_library.syncFiles?.call(updated.map((note) => note.id)));
    }
    if (mounted && stage != TodoStage.doing) {
      unawaited(_discoverRunningTimers());
    }
    if (failures.isNotEmpty) {
      final message =
          'Could not update ${failures.length} files with linked tasks. ${failures.first}';
      _message(message);
      throw FormatException(message);
    }
  }

  @override
  void initState() {
    super.initState();
    unawaited(_shortcuts.load());
    unawaited(_readRecent());
    _sync.addListener(_workspaceSyncChanged);
    _library.onLegacyTasksMigrated = () {
      if (mounted) setState(() => _homeRevision++);
    };
    FileGateway.openDocument = openNotebook;
    FileGateway.changeKnowledgeTask = _changeKnowledgeTask;
    FileGateway.taskTimerChanged = _timerListener;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_discoverRunningTimers());
    });
    FileGateway.refreshOpenDocuments = _refreshOpenDocuments;
    FileGateway.openMarkdownSources = _openMarkdownSources;
    FileGateway.syncLinkedTask = _syncLinkedTask;
    WidgetsBinding.instance.addObserver(this);
    _previousClose = FileGateway.beforeClose;
    _previousWorkspaceClose = FileGateway.workspaceBeforeClose;
    _previousResolver = NoterBinding.resolveEraser;
    _previousInterceptor = NoterBinding.interceptEvent;
    FileGateway.beforeClose = _closeHandler;
    FileGateway.workspaceBeforeClose = _closeHandler;
    NoterBinding.resolveEraser = _resolver;
    NoterBinding.interceptEvent = _interceptor;
  }

  Future<void> _readRecent() async {
    try {
      if (!await _recentFile.exists() || await _recentFile.length() > 65536) {
        return;
      }
      final recent = (jsonDecode(await _recentFile.readAsString()) as List)
          .whereType<String>()
          .take(12);
      if (mounted && !_hasOpenedDocument) {
        setState(() => _recent = recent.toList());
      }
    } on IOException {
      // Reading history is independent of the documents.
    } on FormatException {
      // Older or damaged state can be replaced by new activity.
    } on TypeError {
      // Ignore a history file with an unknown format.
    }
  }

  void _remember(Notebook note) {
    if (!note.isPdf && (!note.isMarkdown || note.isTodoList)) return;
    _hasOpenedDocument = true;
    final next = <String>{note.id, ..._recent}.take(12).toList();
    _recent = next;
    final file = _recentFile;
    _recentWrites = _recentWrites.then((_) async {
      try {
        await file.parent.create(recursive: true);
        final temporary = File('${file.path}.tmp');
        await temporary.writeAsString(jsonEncode(next), flush: true);
        await temporary.rename(file.path);
      } on IOException {
        // Document operations remain available when history cannot be saved.
      }
    });
  }

  void _workspaceSyncChanged() {
    if (!mounted ||
        (_lastSyncedAt == _sync.lastSyncedAt &&
            _settingsSync == _sync.settingsSync)) {
      return;
    }
    final settingsApplied =
        _sync.settingsSync && _sync.lastSyncedAt != _lastSyncedAt;
    if (settingsApplied) unawaited(_shortcuts.reload());
    setState(() {
      _lastSyncedAt = _sync.lastSyncedAt;
      _settingsSync = _sync.settingsSync;
      _homeRevision++;
    });
  }

  Future<void> _openArea(
    WorkspaceArea area, {
    String? taskView,
    String settingsQuery = '',
    bool addEntry = false,
    bool showToday = false,
  }) async {
    if (_busy) return;
    if (_selected >= 0) await showLibrary();
    if (!mounted || _selected >= 0) return;
    _workspaceFocus.requestFocus();
    setState(() {
      if (area != _area) {
        if (_destinations.contains(area)) {
          _areaHistory.clear();
        } else if (_areaHistory.lastOrNull == area) {
          _areaHistory.removeLast();
        } else {
          _areaHistory.add(_area);
        }
      }
      _visited.add(area);
      _area = area;
      _requestedTaskView = taskView;
      if (area == WorkspaceArea.settings) _settingsQuery = settingsQuery;
      _addJournalEntry = addEntry;
      _showJournalToday = showToday || addEntry;
      _request++;
    });
  }

  void _openSection(String section) {
    if (section == unsortedTodos) {
      unawaited(_openArea(WorkspaceArea.tasks, taskView: 'unsorted'));
      return;
    }
    unawaited(
      _openArea(
        WorkspaceArea.values.firstWhere((area) => area.label == section),
      ),
    );
  }

  void _backArea() {
    final previous = _areaHistory.isNotEmpty
        ? _areaHistory.removeLast()
        : (_area == _area.group ? WorkspaceArea.today : _area.group);
    setState(() {
      _area = previous;
      _visited.add(previous);

      _request++;
    });
    _workspaceFocus.requestFocus();
  }

  Future<void> _action(ShortcutAction? action) async {
    if (action == null) return;
    try {
      await action();
    } catch (error) {
      _message('Could not complete the action. ${actionErrorMessage(error)}');
    } finally {
      if (mounted) setState(() => _homeRevision++);
    }
  }

  Future<void> _startStudying({bool freeStudy = false}) async {
    if (!await saveAll() || !mounted) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => StudyPage(
          repository: widget.repository,
          shortcuts: _shortcuts,
          startImmediately: !freeStudy,
          startFreeStudy: freeStudy,
          workspaceSessions: _pdfSessions,
        ),
      ),
    );
    if (!mounted) return;
    await _refreshOpenDocuments();
    if (mounted) setState(() => _homeRevision++);
  }

  Future<void> _openSync() async {
    if (_tabs.isEmpty) {
      await _action(_library.commands[AppShortcut.syncSettings]);
      return;
    }
    await _sync.load();
    if (!mounted || !_routeCurrent) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => SyncPage(
          controller: _sync,
          shortcuts: _shortcuts,
          hasOpenDocuments: true,
          onSaveAndCloseDocuments: _saveAndCloseAll,
        ),
      ),
    );
  }

  Future<void> _saveWorkspacePreference(Future<void> Function() save) async {
    await _action(() async {
      await save();
      await _library.refresh?.call();
      unawaited(_library.syncQuickTodos?.call());
    });
  }

  Future<void> _showConflicts() async {
    await _openArea(WorkspaceArea.files);
    if (mounted && _selected < 0 && _area == WorkspaceArea.files) {
      await _action(_library.actions[LibraryWorkspaceAction.conflicts]);
    }
  }

  Widget _workspacePanel(WorkspaceArea area) {
    ListTile entry(String title, IconData icon, VoidCallback action) =>
        ListTile(
          leading: WorkspaceBadge(icon, 0),
          title: Text(title),
          trailing: const Icon(Icons.chevron_right),
          onTap: action,
        );
    final catalog = widget.repository.catalog;
    final display = catalog.displayPreferences;
    final drawing = catalog.drawingPreferences;
    final items = switch (area) {
      WorkspaceArea.more => [
        for (final (index, target) in [
          WorkspaceArea.journal,
          WorkspaceArea.study,
          WorkspaceArea.views,
          WorkspaceArea.settings,
          WorkspaceArea.inbox,
          WorkspaceArea.tags,
        ].indexed)
          ListTile(
            key: ValueKey(
              target == WorkspaceArea.journal || target == WorkspaceArea.study
                  ? 'more-${target.name}'
                  : 'workspace-${target.name}',
            ),
            leading: WorkspaceBadge(target.icon, index + 2),
            title: Text(
              target == WorkspaceArea.views ? 'Saved views' : target.label,
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _openArea(target),
          ),
        entry('Sync', Icons.cloud_sync_outlined, _openSync),
        entry(
          'Live Canvas',
          Icons.cast,
          () => _action(_library.actions[LibraryWorkspaceAction.liveCanvas]),
        ),
        entry(
          'Search PDFs',
          Icons.picture_as_pdf_outlined,
          () => _openSavedView(const KnowledgeView('PDFs', kind: 'pdf')),
        ),
        entry(
          'Graph view',
          Icons.hub_outlined,
          () => _action(_library.commands[AppShortcut.graph]),
        ),
        entry(
          'Templates',
          Icons.dashboard_customize_outlined,
          () => _openArea(WorkspaceArea.templates),
        ),
        entry(
          'Backups and recovery',
          Icons.backup_outlined,
          () => _openArea(WorkspaceArea.backups),
        ),
      ],
      WorkspaceArea.settings => [
        entry(
          'Backups and recovery',
          Icons.backup_outlined,
          () => _openArea(WorkspaceArea.backups),
        ),
        entry('Sync', Icons.cloud_sync_outlined, _openSync),
        entry('Study & Flashcards', Icons.school_outlined, () {
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) =>
                  FlashcardProfilesPage(library: catalog.flashcardProfiles),
            ),
          );
        }),
        entry(
          'Keyboard shortcuts',
          Icons.keyboard_outlined,
          _openKeyboardSettings,
        ),
        entry(
          'Journal settings',
          Icons.calendar_today_outlined,
          _editJournalSettings,
        ),
        entry('Open-source licenses', Icons.info_outline, () {
          showLicensePage(context: context, applicationName: 'Notixer');
        }),
        const Divider(),
        if (widget.onAppearanceChanged != null)
          ListTile(
            leading: const Icon(Icons.brightness_6_outlined),
            title: const Text('Appearance'),
            subtitle: const Text('On this device'),
            trailing: DropdownButton<ThemeMode>(
              value: ThemeMode.values.byName(display.appearance),
              items: const [
                DropdownMenuItem(
                  value: ThemeMode.system,
                  child: Text('System'),
                ),
                DropdownMenuItem(value: ThemeMode.light, child: Text('Light')),
                DropdownMenuItem(value: ThemeMode.dark, child: Text('Dark')),
              ],
              onChanged: (value) {
                if (value == null) return;
                _action(() async {
                  await display.set('appearance', value.name);
                  if (!mounted) return;
                  widget.onAppearanceChanged?.call(value);
                  setState(() {});
                });
              },
            ),
          ),
        ListTile(
          title: const Text('PDF toolbar size'),
          subtitle: DropdownButton<PdfDensity>(
            isExpanded: true,
            value: display.pdfDensity,
            items: [
              for (final d in PdfDensity.values.reversed)
                DropdownMenuItem(value: d, child: Text(d.description)),
            ],
            onChanged: (d) {
              if (d != null) {
                _saveWorkspacePreference(() => display.setPdfDensity(d));
              }
            },
          ),
        ),
        SwitchListTile(
          title: const Text('Show PDF color bar'),
          subtitle: const Text(
            'Show quick colors when using the pen or highlighter',
          ),
          value: display.phoneColors,
          onChanged: (visible) =>
              _saveWorkspacePreference(() => display.setPhoneColors(visible)),
        ),
        SwitchListTile(
          title: const Text('Show folders in Files'),
          subtitle: const Text('On wide screens'),
          value: display.flag('librarySidebar', true),
          onChanged: (value) => _saveWorkspacePreference(
            () => display.set('librarySidebar', value),
          ),
        ),
        SwitchListTile(
          title: const Text('Show the Markdown sidebar'),
          subtitle: const Text('When opening a note on a wide screen'),
          value: display.flag('markdownSidebar', true),
          onChanged: (value) => _saveWorkspacePreference(
            () => display.set('markdownSidebar', value),
          ),
        ),
        SwitchListTile(
          title: const Text('Erase whole strokes'),
          subtitle: const Text(
            'Applies to drawing tools and the stylus side button',
          ),
          value: drawing.wholeStrokeEraser,
          onChanged: (value) => _saveWorkspacePreference(
            () => drawing.setWholeStrokeEraser(value),
          ),
        ),
      ],
      _ => <Widget>[],
    };
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 780),
          child: area == WorkspaceArea.settings
              ? SettingsIndex(
                  key: ValueKey(_settingsQuery),
                  initialQuery: _settingsQuery,
                  display: display,
                  items: items,
                )
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    for (final (name, group) in [
                      ('Personal', items.take(2)),
                      ('Organize', items.skip(2).take(4)),
                      ('Tools & storage', items.skip(6)),
                    ]) ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
                        child: Text(
                          name,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                      Card(
                        clipBehavior: Clip.antiAlias,
                        child: Column(children: group.toList()),
                      ),
                    ],
                  ],
                ),
        ),
      ),
    );
  }

  Future<void> _editJournalSettings() => _action(() async {
    final store = KnowledgeStore(widget.repository);
    await store.load();
    if (!mounted) return;
    final selection = await showJournalTemplateSettings(
      context,
      store,
      DateTime.now(),
    );
    if (selection == null || !mounted) return;
    final (id, source, edited) = selection;
    await store.selectJournalTemplate(id, source, edited: edited);
    await _library.syncJournal?.call(null);
  });

  Widget _knowledgeArea(WorkspaceArea area) => KnowledgePage(
    includeNote: _settingsSync ? null : _sync.includesNote,
    key: area == WorkspaceArea.search ? _search : ValueKey(area),
    repository: widget.repository,
    initialSection: area == WorkspaceArea.board ? 'Tasks' : area.label,
    initialBoard: area == WorkspaceArea.board,
    onBoardSelected: area == WorkspaceArea.board || area == WorkspaceArea.tasks
        ? (selected) => unawaited(
            _openArea(selected ? WorkspaceArea.board : WorkspaceArea.tasks),
          )
        : null,
    embedded: true,
    active: _selected < 0 && _area == area,
    autofocusSearch: area == WorkspaceArea.search,
    request: _request,
    revision: _homeRevision,
    taskView: area == WorkspaceArea.tasks ? _requestedTaskView : null,
    addJournalEntry: area == WorkspaceArea.journal && _addJournalEntry,
    showToday: area == WorkspaceArea.journal && _showJournalToday,
    onOpenDestination: (destination) =>
        openNotebook(destination.note, anchor: destination.anchor),
    onChangeTask: (task) async {
      final updated = await _changeKnowledgeTask(task);
      if (task.deleting || task.quickTodo != null) {
        await _library.syncJournal?.call(
          task.quickTodo == null ? task.note : null,
        );
      }
      if (task.stageChange != null ||
          task.timerAction == TodoTimerAction.start) {
        unawaited(_library.syncFiles?.call([task.note.id]));
      }
      return updated;
    },
    shortcuts: _shortcuts,
    onQuickTodo: () async => await _library.addQuickTodo?.call() ?? false,
    onQuickTodosChanged: () => _action(_library.syncQuickTodos),
    onJournalChanged: (note) =>
        _action(() async => _library.syncJournal?.call(note)),
    onTagsChanged: (ids) async {
      await _library.syncFiles?.call(ids, preferences: true);
    },
    onTaskPlanned: (note) =>
        _action(() async => _library.syncJournal?.call(note)),
    searchSettings: (query) =>
        _openArea(WorkspaceArea.settings, settingsQuery: query),
    onOpenViews: () => _openArea(WorkspaceArea.views),
    onOpenGraph: () => _action(_library.commands[AppShortcut.graph]),
    onManageTemplates: () => _openArea(WorkspaceArea.templates),
    hasRecoverableMedia: _library.hasRecoverableMedia,
    onRecoverMedia: () =>
        _action(_library.actions[LibraryWorkspaceAction.recoverMedia]),
    onUseSavedView: (view) => _openSavedView(view),
    savedView: area == WorkspaceArea.search ? _savedView : null,
    savedViewRequest: _savedViewRequest,
    onOpenTrash: () => _action(_library.actions[LibraryWorkspaceAction.trash]),
    onOpenHistory: () =>
        _action(_library.actions[LibraryWorkspaceAction.history]),
  );

  final _search = GlobalKey<KnowledgePageState>();
  void _submitSearch() => _search.currentState?.submitSearch();

  KnowledgeView? _savedView;
  int _savedViewRequest = 0;

  void _openSavedView(KnowledgeView view) {
    _savedView = view;
    _savedViewRequest++;
    unawaited(_openArea(WorkspaceArea.search));
  }

  Widget _globalSearch([bool expanded = false]) {
    if (expanded) {
      return Tooltip(
        message: _shortcuts.tooltip('Search', AppShortcut.knowledgeSearch),
        child: SizedBox(
          width: 300,
          child: FilledButton.tonal(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(
                context,
              ).colorScheme.surfaceContainerHighest,
              foregroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            onPressed: () => _openArea(WorkspaceArea.search),
            child: const Row(
              children: [
                Icon(Icons.search, size: 18),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Search',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Icon(Icons.arrow_forward, size: 16),
              ],
            ),
          ),
        ),
      );
    }
    return IconButton(
      tooltip: _shortcuts.tooltip('Search', AppShortcut.knowledgeSearch),
      onPressed: () => _openArea(WorkspaceArea.search),
      icon: const Icon(Icons.search),
    );
  }

  Widget _syncStatus([bool expanded = false]) => ListenableBuilder(
    listenable: Listenable.merge([_sync, _library.conflicts]),
    builder: (context, _) {
      if (_sync.canCancel && !_busy) {
        if (expanded) {
          return OutlinedButton.icon(
            onPressed: _sync.cancelSync,
            icon: const Icon(Icons.stop_circle_outlined),
            label: const Text('Cancel sync'),
          );
        }
        return IconButton(
          tooltip: 'Cancel sync',
          onPressed: _sync.cancelSync,
          icon: const Icon(Icons.stop_circle_outlined),
        );
      }
      final conflicts = _library.conflicts.value;
      final (label, icon) = _sync.busy
          ? ('Sync in progress', Icons.sync)
          : _sync.offline
          ? ('Offline', Icons.cloud_off_outlined)
          : _sync.pendingNotes.isNotEmpty && _sync.error == null
          ? ('Changes pending', Icons.cloud_upload_outlined)
          : _sync.error != null
          ? ('Sync failed', Icons.sync_problem)
          : conflicts > 0
          ? ('$conflicts sync conflicts', Icons.warning_amber_outlined)
          : !_sync.enabled
          ? ('Local library', Icons.cloud_off_outlined)
          : _sync.lastSyncedAt == null
          ? ('Sync connected', Icons.cloud_outlined)
          : ('Synchronized', Icons.cloud_done_outlined);
      final symbol = Icon(
        icon,
        color: _sync.error != null
            ? Theme.of(context).colorScheme.error
            : _sync.pendingNotes.isNotEmpty
            ? Colors.orange.shade800
            : _sync.lastSyncedAt != null
            ? Theme.of(context).colorScheme.primary
            : null,
      );
      return PopupMenuButton<ShortcutAction>(
        tooltip: label,
        icon: expanded ? null : symbol,
        onSelected: _action,
        itemBuilder: (_) => [
          PopupMenuItem(value: _openSync, child: const Text('Sync settings')),
          if (_sync.enabled)
            PopupMenuItem(
              enabled: _tabs.isEmpty && !_sync.busy,
              value: _library.commands[AppShortcut.syncNow],
              child: Text(
                _tabs.isEmpty ? 'Sync now' : 'Sync now · Close open tabs first',
              ),
            ),
          if (conflicts > 0)
            PopupMenuItem(
              value: _showConflicts,
              child: const Text('View conflicts'),
            ),
        ],
        child: expanded
            ? Padding(
                padding: const EdgeInsets.symmetric(
                  vertical: 12,
                  horizontal: 10,
                ),
                child: Row(
                  children: [
                    symbol,
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              )
            : null,
      );
    },
  );

  Widget _createMenu() => PopupMenuButton<ShortcutAction>(
    tooltip: 'Create',
    popUpAnimationStyle: MediaQuery.disableAnimationsOf(context)
        ? AnimationStyle.noAnimation
        : const AnimationStyle(
            duration: Duration(milliseconds: 150),
            reverseDuration: Duration(milliseconds: 100),
          ),
    onSelected: _action,
    icon: const Icon(Icons.add_circle_outline),
    itemBuilder: (_) => _createMenuItems(),
  );

  List<PopupMenuEntry<ShortcutAction>> _createMenuItems() => [
    if (_library.commands[AppShortcut.newNote] case final create?)
      PopupMenuItem(value: create, child: const Text('New file')),
    if (_library.commands[AppShortcut.importFile] case final import?)
      PopupMenuItem(value: import, child: const Text('Import file')),
    if (_library.actions[LibraryWorkspaceAction.addMedia] case final add?)
      PopupMenuItem(value: add, child: const Text('Add media')),
    if (_library.commands[AppShortcut.quickTodo] case final todo?)
      PopupMenuItem(value: todo, child: const Text('Quick to-do')),
    if (_library.actions[LibraryWorkspaceAction.capture] case final capture?)
      PopupMenuItem(value: capture, child: const Text('Capture to Inbox')),
  ];

  bool get _pdfActive => _selected >= 0 && _tabs[_selected].note.isPdf;
  bool get _tabRow => _tabs.isNotEmpty && _showTabs && !_pdfActive;

  Future<void> _phoneTabs() async {
    final current = _tabs[_selected];
    final route = DialogRoute<VoidCallback>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: const Text('Open documents'),
        children: [
          for (final tab in _tabs)
            ListenableBuilder(
              listenable: tab.controller,
              builder: (_, _) => ListTile(
                selected: tab == current,
                leading: Icon(
                  tab == current ? Icons.check : Icons.description_outlined,
                ),
                title: Text(tab.controller.title),
                subtitle: Text(
                  tab.controller.saveStatus ??
                      (tab.controller.dirty ? 'Unsaved changes' : 'Saved'),
                ),
                onTap: () => Navigator.pop(dialog, () {
                  final index = _tabs.indexOf(tab);
                  if (index >= 0) _select(index);
                }),
                trailing: IconButton(
                  tooltip: 'Close tab: ${tab.controller.title}',
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.pop(dialog, () {
                    closeNotebook(tab.note.id);
                  }),
                ),
              ),
            ),
          ListTile(
            leading: const Icon(Icons.add),
            title: const Text('Open another document'),
            onTap: () => Navigator.pop(dialog, () {
              _openArea(WorkspaceArea.files);
            }),
          ),
          if (_activeTimer case final timer?) _timerHeader(timer),
          Row(
            children: [
              IconButton(
                tooltip: 'Search',
                icon: const Icon(Icons.search),
                onPressed: () => Navigator.pop(dialog, () {
                  _openArea(WorkspaceArea.search);
                }),
              ),
              PopupMenuButton<ShortcutAction>(
                tooltip: 'Create',
                icon: const Icon(Icons.add_circle_outline),
                itemBuilder: (_) => _createMenuItems(),
                onSelected: (create) => Navigator.pop(dialog, () {
                  _action(create);
                }),
              ),
            ],
          ),
        ],
      ),
    );
    final action = await Navigator.of(context, rootNavigator: true).push(route);
    await route.completed;
    if (mounted) action?.call();
  }

  Widget _compactTabActions() => PopupMenuButton<ShortcutAction>(
    tooltip: 'Document tab actions',
    onSelected: _action,
    itemBuilder: (_) => [
      PopupMenuItem(
        enabled: !_busy,
        value: () => _openArea(WorkspaceArea.files),
        child: const Text('Open library and another note'),
      ),
      PopupMenuItem(
        value: () => setState(() => _showTabs = false),
        child: const Text('Hide document tabs'),
      ),
      if (_selected >= 0) ...[
        PopupMenuItem(
          value: () => _openArea(WorkspaceArea.search),
          child: const Text('Search'),
        ),
        const PopupMenuDivider(),
        ..._createMenuItems(),
      ],
    ],
  );

  Future<void> _showCreate() async {
    final actions = [
      (
        'New file',
        Icons.note_add_outlined,
        'Notebook, to-do list or template',
        _library.commands[AppShortcut.newNote],
      ),
      (
        'Import file',
        Icons.file_open_outlined,
        'PDF, Markdown or archive',
        _library.commands[AppShortcut.importFile],
      ),
      (
        'Quick to-do',
        Icons.check_circle_outline,
        'Plan a task',
        _library.commands[AppShortcut.quickTodo],
      ),
      (
        'Markdown',
        Icons.text_snippet_outlined,
        'Text, checklists and diagrams',
        _library.actions[LibraryWorkspaceAction.markdown],
      ),
      (
        'Flashcard deck',
        Icons.layers_outlined,
        'Study with spaced repetition',
        _library.actions[LibraryWorkspaceAction.deck],
      ),
      (
        'Add media',
        Icons.add_photo_alternate_outlined,
        'Photos, audio and more',
        _library.actions[LibraryWorkspaceAction.addMedia],
      ),
      (
        'Capture to Inbox',
        Icons.inbox_outlined,
        'Save a thought for later',
        _library.actions[LibraryWorkspaceAction.capture],
      ),
    ];
    final action = await showModalBottomSheet<ShortcutAction>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      constraints: BoxConstraints(
        maxWidth: 510,
        maxHeight: MediaQuery.sizeOf(context).height * .9,
      ),
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                title: Text(
                  'Create',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                trailing: const CloseButton(),
              ),
              for (final (index, (name, icon, hint, callback))
                  in actions.indexed)
                ListTile(
                  enabled: callback != null,
                  leading: WorkspaceBadge(icon, index),
                  title: Text(name),
                  subtitle: Text(hint),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: callback == null
                      ? null
                      : () => Navigator.pop(context, callback),
                ),
            ],
          ),
        ),
      ),
    );
    if (mounted && action != null) await _action(action);
  }

  List<Widget> _folderLinks() {
    final catalog = widget.repository.catalog;
    final d = catalog.displayPreferences;
    if (catalog.folders.isEmpty) return const [];
    final ids = d.strings('pinnedFolders');
    return [
      const SizedBox(height: 16),
      ListTile(
        title: Text('Pinned', style: Theme.of(context).textTheme.labelLarge),
        trailing: PopupMenuButton<String>(
          tooltip: 'Pin folders',
          icon: const Icon(Icons.push_pin_outlined),
          itemBuilder: (_) => [
            for (final f in catalog.folders)
              CheckedPopupMenuItem(
                value: f.id,
                checked: ids.contains(f.id),
                child: Text(f.name),
              ),
          ],
          onSelected: (id) => _action(
            () => d.set(
              'pinnedFolders',
              ids.contains(id) ? ([...ids]..remove(id)) : [...ids, id],
            ),
          ),
        ),
      ),
      for (final f in catalog.folders.where((f) => ids.contains(f.id)))
        ListTile(
          leading: folderSymbol(d, f.id),
          title: Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          onTap: () async {
            await _openArea(WorkspaceArea.files);
            if (mounted) _library.openFolder?.call(f.id);
          },
        ),
    ];
  }

  Widget _workspaceHome(Widget files) {
    final areas = WorkspaceArea.values.where(_visited.contains).toList();
    return WorkspaceNavigation(
      onCreate: _showCreate,
      shortcuts: _folderLinks(),
      selected: _area,
      onSelect: _openArea,
      back: _destinations.contains(_area) ? null : _backArea,
      actions: [
        Builder(
          builder: (context) {
            final restore = DocumentTabsChrome.action(context);
            return restore == null
                ? const SizedBox.shrink()
                : IconButton(
                    tooltip: 'Show document tabs',
                    onPressed: restore,
                    icon: const Icon(Icons.tab),
                  );
          },
        ),
      ],
      search: _globalSearch,
      syncStatus: _syncStatus,
      child: IndexedStack(
        index: areas.indexOf(_area),
        children: [
          for (final area in areas)
            ExcludeFocus(
              key: ValueKey(area),
              excluding: _area != area || _selected >= 0,
              child: switch (area) {
                WorkspaceArea.files => files,
                WorkspaceArea.study => StudyPage(
                  repository: widget.repository,
                  shortcuts: _shortcuts,
                  workspaceSessions: _pdfSessions,
                  embedded: true,
                  current: _selected < 0 && area == _area,
                  revision: _homeRevision,
                  onReviewsChanged: () => setState(() => _homeRevision++),
                ),
                WorkspaceArea.today => WorkspaceToday(
                  repository: widget.repository,
                  current: _selected < 0 && area == _area,
                  revision: _homeRevision,
                  recentIds: _recent,
                  onBrowse: () => _openArea(WorkspaceArea.files),
                  onOpen: (note) => openNotebook(
                    note,
                    anchor: note.isMarkdown ? 'resume:reading' : null,
                  ),
                  onCreateFile: () =>
                      _action(_library.commands[AppShortcut.newNote]),
                  onImportFile: () =>
                      _action(_library.commands[AppShortcut.importFile]),
                  onTasks: () =>
                      _openArea(WorkspaceArea.tasks, taskView: 'today'),
                  onStudy: _startStudying,
                  onFreeStudy: () => _startStudying(freeStudy: true),
                  onJournal: ({required addEntry}) => _openArea(
                    WorkspaceArea.journal,
                    showToday: true,
                    addEntry: addEntry,
                  ),
                  onChangeTask: (note) async =>
                      _library.syncJournal?.call(note),
                  changeDocumentTask: _changeKnowledgeTask,
                ),
                WorkspaceArea.more ||
                WorkspaceArea.settings => ListenableBuilder(
                  listenable: widget.repository.catalog.displayPreferences,
                  builder: (_, _) => _workspacePanel(area),
                ),
                _ => _knowledgeArea(area),
              },
            ),
        ],
      ),
    );
  }

  bool get _routeCurrent =>
      mounted && ModalRoute.of(context)?.isCurrent == true;
  StylusEraser? _resolve(PointerEvent event) =>
      _routeCurrent && _selected >= 0 && !_busy
      ? _tabs[_selected].controller.resolveEraser?.call(event)
      : null;
  bool _intercept(PointerEvent event) =>
      _routeCurrent &&
      _selected >= 0 &&
      (_busy ||
          _tabs[_selected].controller.interceptEvent?.call(event) == true);

  void _select(int index) {
    if (_busy || _selected == index) return;
    if (_selected >= 0) _tabs[_selected].controller.deactivate();
    _workspaceFocus.requestFocus();
    setState(() => _selected = index);
    if (index >= 0) {
      unawaited(_tabs[index].controller.refreshLinks?.call());
    }
  }

  Future<void> openNotebook(
    Notebook note, {
    String? anchor,
    bool newlyCreated = false,
  }) async {
    if (!mounted || _busy) return;
    final existing = _tabs.indexWhere((tab) => tab.note.id == note.id);
    if (existing >= 0) {
      _remember(note);
      _select(existing);
      if (anchor != null && (anchor.isNotEmpty || note.isMarkdown)) {
        await _tabs[existing].controller.revealAnchor?.call(anchor);
      }
      return;
    }
    setState(() => _busy = true);
    try {
      _opening = note.id;
      final bytes = await widget.repository.load(note.id);
      if (!mounted) return;
      if (_selected >= 0) _tabs[_selected].controller.deactivate();
      _workspaceFocus.requestFocus();
      setState(() {
        _remember(note);
        _tabs.add(
          _OpenDocument(
            note,
            bytes,
            newlyCreated && note.isMarkdown && !note.isTodoList
                ? 'edit:end'
                : anchor,
            _shortcuts,
            startDrawing: newlyCreated && note.isPdf && note.paper != 'pdf',
          ),
        );
        _selected = _tabs.length - 1;
      });
    } catch (error) {
      _message('Could not open the note: $error');
    } finally {
      _opening = null;
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> saveAll() async {
    try {
      for (final tab in _tabs.toList()) {
        if (!await tab.controller.save()) return false;
      }
      await widget.repository.flush();
      await _recentWrites;
      return true;
    } catch (error) {
      _message('Could not save changes: $error');
      return false;
    }
  }

  Future<bool> _saveAndCloseAll() async {
    if (_busy) return false;
    setState(() => _busy = true);
    try {
      if (!await saveAll() || !mounted) return false;
      final tabs = _tabs.toList();
      if (_selected >= 0) _tabs[_selected].controller.deactivate();
      setState(() {
        _tabs.clear();
        _selected = -1;
        _homeRevision++;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (final tab in tabs) {
          tab.controller.dispose();
        }
        if (mounted) {
          unawaited(_library.syncFiles?.call(tabs.map((tab) => tab.note.id)));
        }
      });
      return true;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> showLibrary() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (!await saveAll() || !mounted) return;
      final returningFromDocument = _selected >= 0;
      if (returningFromDocument) _tabs[_selected].controller.deactivate();
      _workspaceFocus.requestFocus();
      setState(() {
        _selected = -1;
        if (returningFromDocument) _homeRevision++;
      });
      await _library.refresh?.call();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _fileConflictBanner(Notebook note, {BuildContext? dialog}) =>
      MaterialBanner(
        leading: const Icon(Icons.merge_type),
        content: const Text('A different version of this file was synced.'),
        actions: [
          PopupMenuButton<_FileConflictAction>(
            tooltip: 'Resolve file conflict',
            onSelected: (action) {
              if (dialog != null) Navigator.pop(dialog);
              _resolveFileConflict(note, action);
            },
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: _FileConflictAction.replace,
                child: Text('Keep this version'),
              ),
              PopupMenuItem(
                value: _FileConflictAction.keepBoth,
                child: Text('Keep both'),
              ),
              PopupMenuItem(
                value: _FileConflictAction.delete,
                child: Text('Delete conflict copy'),
              ),
            ],
            child: const Padding(
              padding: EdgeInsets.all(12),
              child: Text('Resolve conflict'),
            ),
          ),
        ],
      );

  Future<void> _resolveFileConflict(
    Notebook note,
    _FileConflictAction action,
  ) => _action(() async {
    if (_busy || _sync.busy) {
      _message('Wait for the current operation to finish and try again.');
      return;
    }
    Notebook? original;
    if (action == _FileConflictAction.replace) {
      final candidates = (await widget.repository.list())
          .where(
            (entry) =>
                entry.id != note.id &&
                !entry.isUnresolvedFileConflict &&
                entry.extension == note.extension &&
                entry.isTodoList == note.isTodoList &&
                (note.conflictSourceId == null ||
                    note.conflictSourceId == entry.id),
          )
          .toList();
      if (!mounted) return;
      if (candidates.isEmpty) {
        _message('The original is unavailable. You can still keep this copy.');
        return;
      }
      original = note.conflictSourceId == null
          ? await showNotePicker(
              context,
              title: 'Choose the original note',
              notes: candidates,
            )
          : candidates.single;
      if (!mounted || original == null) return;
    }
    if (action != _FileConflictAction.keepBoth) {
      final title = original == null
          ? 'Delete conflict copy?'
          : 'Replace “${original.title}”?';
      final content = original == null
          ? 'You can recover the copy from Trash.'
          : 'This version will replace the original. The previous version '
                'remains available in Version history.';
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(content),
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
              child: Text(
                original == null ? 'Delete copy' : 'Replace original',
              ),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
    }
    if (original != null) {
      final originalId = original.id;
      if (_tabs.any((tab) => tab.note.id == originalId) &&
          !await closeNotebook(originalId, sync: false)) {
        return;
      }
      if (_pdfSessions.contains(originalId)) {
        _message('Close the original PDF in the split editor and try again.');
        return;
      }
    }
    if (!await closeNotebook(note.id, sync: false) || !mounted) return;
    Notebook? resolved;
    setState(() => _busy = true);
    try {
      if (_sync.busy) {
        _message('Wait for sync to finish and reopen the conflict copy.');
        return;
      }
      if (action == _FileConflictAction.delete) {
        await widget.repository.delete(note.id);
      } else {
        resolved = await widget.repository.resolveFileConflict(
          note.id,
          replaceId: original?.id,
        );
      }
      if (!mounted) return;
      await _library.refresh?.call();
      unawaited(
        _library.syncFiles?.call([
          if (resolved != null && resolved.id != note.id) resolved.id,
          note.id,
        ]),
      );
      _message(switch (action) {
        _FileConflictAction.replace => 'Original updated.',
        _FileConflictAction.keepBoth => 'Both versions kept.',
        _FileConflictAction.delete => 'Conflict copy moved to Trash.',
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (resolved != null && mounted) await openNotebook(resolved);
  });

  Future<bool> closeNotebook(String id, {bool sync = true}) async {
    final index = _tabs.indexWhere((tab) => tab.note.id == id);
    if (_busy || index < 0) return false;
    setState(() => _busy = true);
    final tab = _tabs[index];
    try {
      if (!await tab.controller.save() || !mounted) return false;
      await widget.repository.flush();
      tab.controller.deactivate();
      if (!mounted) return false;
      setState(() {
        _tabs.removeAt(index);
        if (_selected == index) {
          _selected = _tabs.isEmpty ? -1 : index.clamp(0, _tabs.length - 1);
        } else if (_selected > index) {
          _selected--;
        }
        _homeRevision++;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        tab.controller.dispose();
        if (mounted && sync) unawaited(_library.syncJournal?.call(tab.note));
      });
      await _library.refresh?.call();
      return true;
    } catch (error) {
      _message('Could not close the tab: $error');
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _message(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  @override
  Future<AppExitResponse> didRequestAppExit() async =>
      await saveAll() ? AppExitResponse.exit : AppExitResponse.cancel;

  Future<void> _openSettings() => _openArea(WorkspaceArea.settings);

  Future<void> _openKeyboardSettings() async {
    await _shortcuts.load();
    if (!mounted || !_routeCurrent) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => KeyboardSettingsPage(shortcuts: _shortcuts),
      ),
    );
    if (mounted) setState(() {});
    if (mounted) await _action(_library.syncQuickTodos);
  }

  KeyEventResult _handleShortcut(FocusNode node, KeyEvent event) {
    if (!_routeCurrent) return KeyEventResult.ignored;
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape &&
        _selected < 0 &&
        !_destinations.contains(_area)) {
      final focus = FocusManager.instance.primaryFocus;
      if (focus?.context?.findAncestorWidgetOfExactType<EditableText>() !=
          null) {
        _workspaceFocus.requestFocus();
        return KeyEventResult.handled;
      }
      _backArea();
      return KeyEventResult.handled;
    }
    final action = _shortcuts.match(event);
    if (action == null) return KeyEventResult.ignored;
    final command = _commandFor(action);
    if (command == null) return KeyEventResult.ignored;
    unawaited(_runShortcut(action, command));
    return KeyEventResult.handled;
  }

  ShortcutAction? _commandFor(AppShortcut action) {
    final tab = _selected < 0 ? null : _tabs[_selected];
    return switch (action) {
      AppShortcut.settings => _openSettings,
      AppShortcut.syncSettings => _openSync,
      AppShortcut.templates => () => _openArea(WorkspaceArea.templates),
      AppShortcut.study => () => _openArea(WorkspaceArea.study),
      AppShortcut.showLibrary => () => _openArea(WorkspaceArea.files),
      AppShortcut.quickSwitcher => _openQuickSwitcher,
      AppShortcut.knowledgeSearch => () => _openArea(WorkspaceArea.search),
      AppShortcut.knowledgeTasks => () => _openArea(WorkspaceArea.tasks),
      AppShortcut.knowledgeJournal => () => _openArea(WorkspaceArea.journal),
      AppShortcut.knowledgeSubmit
          when _area == WorkspaceArea.search && _selected < 0 =>
        _submitSearch,
      AppShortcut.knowledgeViews => () => _openArea(WorkspaceArea.views),
      AppShortcut.knowledgeBackups => () => _openArea(WorkspaceArea.backups),
      AppShortcut.knowledgeCapture =>
        _library.actions[LibraryWorkspaceAction.capture],
      AppShortcut.nextTab => _tabs.isEmpty ? null : () => _moveTab(1),
      AppShortcut.previousTab => _tabs.isEmpty ? null : () => _moveTab(-1),
      AppShortcut.closeTab =>
        tab == null
            ? null
            : () async {
                await closeNotebook(tab.note.id);
              },
      AppShortcut.toggleTabs =>
        _pdfActive ? _phoneTabs : () => setState(() => _showTabs = !_showTabs),
      AppShortcut.save => () async {
        await saveAll();
      },
      AppShortcut.searchLibrary
          when tab?.note.isMarkdown == true &&
              _shortcuts[AppShortcut.searchLibrary]?.keys ==
                  AppShortcut.searchLibrary.defaultBinding.keys =>
        tab?.controller.commandFor?.call(AppShortcut.searchLibrary),
      AppShortcut.searchLibrary
          when tab?.note.isPdf == true &&
              _shortcuts[AppShortcut.searchLibrary]?.keys ==
                  AppShortcut.searchLibrary.defaultBinding.keys &&
              _shortcuts[AppShortcut.pdfSearch]?.keys ==
                  AppShortcut.pdfSearch.defaultBinding.keys =>
        tab?.controller.commandFor?.call(AppShortcut.pdfSearch),
      AppShortcut.searchLibrary => _focusLibrarySearch,
      _ =>
        _library.commands[action] ?? tab?.controller.commandFor?.call(action),
    };
  }

  Future<void> _openQuickSwitcher() async {
    final create = _library.commands[AppShortcut.newNote];
    final synchronize = _library.commands[AppShortcut.syncNow];
    final selected = await showDialog<QuickSwitchEntry>(
      context: context,
      builder: (context) => QuickSwitcher(
        commands: [
          QuickSwitchEntry(
            'Today’s journal',
            Icons.calendar_today_outlined,
            () => _openArea(WorkspaceArea.journal, showToday: true),
          ),
          if (create != null)
            QuickSwitchEntry('New file', Icons.note_add_outlined, () async {
              if (await saveAll() && _routeCurrent) await create();
            }),
          if (synchronize != null && _sync.enabled)
            QuickSwitchEntry('Sync now', Icons.sync, synchronize),
          QuickSwitchEntry(
            'Global search',
            Icons.search,
            () => _openArea(WorkspaceArea.search),
          ),
          QuickSwitchEntry('Settings', Icons.settings_outlined, _openSettings),
        ],
        loadFiles: () async {
          final notes = await widget.repository.list();
          final entries = {
            for (final note in notes)
              if (_sync.includesNote(note))
                note.id: QuickSwitchEntry(
                  note.title,
                  note.isTodoList
                      ? Icons.checklist
                      : note.isMarkdown
                      ? Icons.description_outlined
                      : note.isPdf
                      ? Icons.picture_as_pdf_outlined
                      : Icons.perm_media_outlined,
                  () => openNotebook(note),
                  detail: note.isTodoList
                      ? 'To-do'
                      : note.isMarkdown
                      ? 'Markdown'
                      : note.isPdf
                      ? 'PDF'
                      : 'Media',
                ),
          };
          return (
            recent: [for (final id in _recent) ?entries[id]],
            files: entries.values.toList(),
          );
        },
      ),
    );
    if (_routeCurrent) await selected?.run();
  }

  void _moveTab(int direction) {
    final index = _selected < 0
        ? (direction > 0 ? 0 : _tabs.length - 1)
        : (_selected + direction) % _tabs.length;
    _select(index);
  }

  Future<void> _focusLibrarySearch() async {
    await _openArea(WorkspaceArea.files);
    if (!_routeCurrent || _selected >= 0) return;
    await WidgetsBinding.instance.endOfFrame;
    if (_routeCurrent) {
      await _library.commands[AppShortcut.searchLibrary]?.call();
    }
  }

  Future<void> _runShortcut(AppShortcut action, ShortcutAction command) async {
    if (_busy || _shortcutRunning) return;
    _shortcutRunning = true;
    try {
      if ((action == AppShortcut.importFile || action == AppShortcut.newNote) &&
          !await saveAll()) {
        return;
      }
      if (_routeCurrent) await command();
    } catch (error) {
      _message('Could not run ${action.label.toLowerCase()}: $error');
    } finally {
      _shortcutRunning = false;
    }
  }

  Widget _documentTab(int index, double viewportWidth) {
    final tab = _tabs[index];
    return ListenableBuilder(
      listenable: tab.controller,
      builder: (context, _) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 2),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: (viewportWidth - 6).clamp(96, 280),
          ),
          child: Material(
            color: index == _selected
                ? Theme.of(context).colorScheme.secondaryContainer
                : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Semantics(
                    selected: index == _selected,
                    child: SizedBox(
                      height: 48,
                      child: TextButton(
                        key: ValueKey('document-tab-${tab.note.id}'),
                        onPressed: _busy ? null : () => _select(index),
                        child: Text(
                          '${tab.controller.dirty ? '• ' : ''}${tab.controller.title}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ),
                ),
                SizedBox.square(
                  dimension: 48,
                  child: IconButton(
                    tooltip: 'Close tab: ${tab.controller.title}',
                    onPressed: _busy ? null : () => closeNotebook(tab.note.id),
                    icon: const Icon(Icons.close, size: 18),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: _workspaceFocus,
    autofocus: true,
    onKeyEvent: _handleShortcut,
    child: PopScope(
      canPop: _selected < 0 && _destinations.contains(_area),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_selected >= 0) {
          showLibrary();
        } else if (!_destinations.contains(_area)) {
          _backArea();
        }
      },
      child: Column(
        children: [
          if (_activeTimer case final timer? when !_pdfActive)
            Material(
              color: Theme.of(context).colorScheme.surfaceContainerLow,
              child: SafeArea(
                bottom: false,
                child: Align(
                  alignment: Alignment.centerRight,
                  child: _timerHeader(timer),
                ),
              ),
            ),
          if (_tabRow)
            Material(
              color: Theme.of(context).colorScheme.surfaceContainerLow,
              child: SafeArea(
                bottom: false,
                top: _activeTimer == null,
                child: SizedBox(
                  key: const ValueKey('document-tabs-bar'),
                  height: 52,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final compact =
                          constraints.maxWidth < 360 ||
                          (constraints.maxWidth < 480 &&
                              MediaQuery.textScalerOf(context).scale(14) >= 24);
                      return Row(
                        children: [
                          if (!compact) ...[
                            IconButton(
                              tooltip: 'Open library and another note',
                              onPressed: _busy
                                  ? null
                                  : () => _openArea(WorkspaceArea.files),
                              icon: const Icon(Icons.library_books_outlined),
                            ),
                            IconButton(
                              tooltip: 'Hide document tabs',
                              onPressed: () =>
                                  setState(() => _showTabs = false),
                              icon: const Icon(Icons.tab_unselected),
                            ),
                          ],
                          if (_selected >= 0) _syncStatus(),
                          Expanded(
                            child: LayoutBuilder(
                              builder: (context, bounds) => ListView.builder(
                                scrollDirection: Axis.horizontal,
                                itemCount: _tabs.length,
                                itemBuilder: (context, index) =>
                                    _documentTab(index, bounds.maxWidth),
                              ),
                            ),
                          ),
                          if (compact)
                            _compactTabActions()
                          else if (_selected >= 0) ...[
                            _globalSearch(),
                            _createMenu(),
                          ],
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          if (Platform.isLinux || Platform.isWindows || Platform.isMacOS)
            DesktopLiveBroadcasts(
              sync: _sync,
              onSaved: (note) {
                if (!mounted) return;
                unawaited(_library.refresh?.call());
                unawaited(_library.syncFiles?.call([note.id]));
              },
            ),
          if (!_pdfActive &&
              _selected >= 0 &&
              _tabs[_selected].note.isUnresolvedFileConflict)
            _fileConflictBanner(_tabs[_selected].note),
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                IgnorePointer(
                  ignoring: _busy,
                  child: MediaQuery.removePadding(
                    context: context,
                    removeTop: (_activeTimer != null && !_pdfActive) || _tabRow,
                    child: DocumentTabsChrome(
                      onSwipe: _tabs.length > 1 ? _moveTab : null,
                      tabsVisible: _tabRow,
                      onShowTabs: _pdfActive
                          ? _phoneTabs
                          : _tabs.isNotEmpty && !_showTabs
                          ? () => setState(() => _showTabs = true)
                          : null,
                      child: IndexedStack(
                        index: _selected + 1,
                        children: [
                          ExcludeFocus(
                            excluding: _selected >= 0,
                            child: _workspaceHome(
                              LibraryPage(
                                recentIds: _recent,
                                key: const ValueKey('workspace-library'),
                                active:
                                    _selected < 0 &&
                                    _area == WorkspaceArea.files,
                                onWorkspaceSection: _openSection,
                                repository: widget.repository,
                                syncController: _sync,
                                workspaceController: _library,
                                onSettings: _openSettings,
                                shortcuts: _shortcuts,
                                hasOpenDocuments: () => _tabs.isNotEmpty,
                                isNotebookOpen: (id) =>
                                    _pdfSessions.contains(id) ||
                                    _tabs.any((tab) => tab.note.id == id),
                                onOpenNotebook: openNotebook,
                                onOpenDestination: openNotebook,
                                onSearch: _openSavedView,
                                onChangeTask: _changeKnowledgeTask,
                                onRefreshDocuments: _refreshOpenDocuments,
                                beforeStudy: saveAll,
                                workspaceSessions: _pdfSessions,
                              ),
                            ),
                          ),
                          for (var i = 0; i < _tabs.length; i++)
                            KeyedSubtree(
                              key: ValueKey(
                                'document-body-${_tabs[i].note.id}',
                              ),
                              child: TickerMode(
                                enabled: _selected == i,
                                child: FocusScope(
                                  canRequestFocus: _selected == i,
                                  child: _tabs[i].note.isMedia
                                      ? MediaPage(
                                          name: _tabs[i].note.title,
                                          bytes: _tabs[i].bytes,
                                          format: _tabs[i].note.mediaFormat!,
                                          note: _tabs[i].note,
                                          repository: widget.repository,
                                          tabController: _tabs[i].controller,
                                          onLibrary: showLibrary,
                                          onDeleted: (note) async {
                                            await closeNotebook(note.id);
                                          },
                                        )
                                      : _tabs[i].note.isFlashcardDeck
                                      ? FlashcardDeckPage(
                                          note: _tabs[i].note,
                                          bytes: _tabs[i].bytes,
                                          repository: widget.repository,
                                          initialAnchor: _tabs[i].anchor ?? '',
                                          tabController: _tabs[i].controller,
                                          onLibrary: showLibrary,
                                        )
                                      : _tabs[i].note.isTodoList
                                      ? TodoListPage(
                                          note: _tabs[i].note,
                                          bytes: _tabs[i].bytes,
                                          repository: widget.repository,
                                          initialAnchor: _tabs[i].anchor ?? '',
                                          tabController: _tabs[i].controller,
                                          onLibrary: showLibrary,
                                        )
                                      : _tabs[i].note.isMarkdown
                                      ? MarkdownEditorPage(
                                          note: _tabs[i].note,
                                          bytes: _tabs[i].bytes,
                                          repository: widget.repository,
                                          initialAnchor: _tabs[i].anchor,
                                          tabController: _tabs[i].controller,
                                          onLibrary: showLibrary,
                                          onOpenNotebook: openNotebook,
                                          onQuickTodosChanged: () async =>
                                              _library.syncQuickTodos?.call(),
                                          onJournalChanged: (note) async =>
                                              _library.syncJournal?.call(note),
                                        )
                                      : EditorPage(
                                          note: _tabs[i].note,
                                          bytes: _tabs[i].bytes,
                                          repository: widget.repository,
                                          startDrawing: _tabs[i].startDrawing,
                                          tabController: _tabs[i].controller,
                                          initialPage: _tabs[i].initialPdfPage,
                                          initialQuery: markdownPdfQuote(
                                            _tabs[i].anchor ?? '',
                                          ),
                                          workspaceSessions: _pdfSessions,
                                          onLibrary: showLibrary,
                                        ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                if (_pdfActive &&
                    _tabs[_selected].note.isUnresolvedFileConflict)
                  Positioned(
                    left: 4,
                    bottom: 8,
                    child: Material(
                      shape: const CircleBorder(),
                      elevation: 2,
                      child: IconButton(
                        tooltip: 'Resolve file conflict',
                        icon: Icon(
                          Icons.merge_type,
                          color: Theme.of(context).colorScheme.error,
                        ),
                        onPressed: () {
                          final note = _tabs[_selected].note;
                          showDialog<void>(
                            context: context,
                            builder: (dialog) => Dialog(
                              child: _fileConflictBanner(note, dialog: dialog),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                if (_busy || (_selected >= 0 && !_tabRow))
                  Positioned(
                    bottom: 8,
                    right: 8,
                    child: ListenableBuilder(
                      listenable: _sync,
                      builder: (context, _) => _sync.canCancel
                          ? SafeArea(
                              child: IconButton.filledTonal(
                                tooltip: 'Cancel sync',
                                onPressed: _sync.cancelSync,
                                icon: const Icon(Icons.stop_circle_outlined),
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ),
                if (_busy)
                  const Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: LinearProgressIndicator(minHeight: 2),
                  ),
              ],
            ),
          ),
        ],
      ),
    ),
  );

  @override
  void dispose() {
    if (identical(FileGateway.taskTimerChanged, _timerListener)) {
      FileGateway.taskTimerChanged = null;
    }
    WidgetsBinding.instance.removeObserver(this);
    FileGateway.openDocument = null;
    FileGateway.changeKnowledgeTask = null;
    FileGateway.refreshOpenDocuments = null;
    FileGateway.openMarkdownSources = null;
    FileGateway.syncLinkedTask = null;
    if (identical(FileGateway.beforeClose, _closeHandler)) {
      FileGateway.beforeClose = _previousClose;
    }
    if (identical(FileGateway.workspaceBeforeClose, _closeHandler)) {
      FileGateway.workspaceBeforeClose = _previousWorkspaceClose;
    }
    if (identical(NoterBinding.resolveEraser, _resolver)) {
      NoterBinding.resolveEraser = _previousResolver;
    }
    if (identical(NoterBinding.interceptEvent, _interceptor)) {
      NoterBinding.interceptEvent = _previousInterceptor;
    }
    for (final tab in _tabs) {
      tab.controller.dispose();
    }
    _pdfSessions.dispose();
    _sync.removeListener(_workspaceSyncChanged);
    _library.onLegacyTasksMigrated = null;
    _library.conflicts.dispose();
    _library.hasRecoverableMedia.dispose();
    _sync.dispose();
    _workspaceFocus.dispose();
    _shortcuts.dispose();
    super.dispose();
  }
}
