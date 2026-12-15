import 'dart:typed_data';
import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../data/document_task.dart';
import '../data/file_gateway.dart';
import '../data/file_date_filter.dart';
import '../data/knowledge.dart';
import '../data/ink.dart';
import '../data/keyboard_shortcuts.dart';
import '../data/library_backup.dart';
import '../data/notebook.dart';
import '../data/quick_todos.dart';
import '../data/markdown_document.dart';
import '../data/markdown_library.dart';
import 'landscape_cover.dart';
import 'journal_calendar.dart';
import 'journal_template_dialog.dart';
import 'template_library.dart';
import 'markdown_editor.dart';
import 'markdown_preview.dart';
import 'noter_theme.dart';
import 'plan_todo_dialog.dart';
import 'quick_todo_dialog.dart';
import 'workspace_chrome.dart';
import 'todo_timer.dart';
import 'task_board.dart';
import 'task_row_actions.dart';
import 'inbox_capture_dialog.dart';
import 'organize_dialog.dart';
import 'busy_progress.dart';
import 'action_error.dart';
import 'file_date_filter_button.dart';

class KnowledgePage extends StatefulWidget {
  const KnowledgePage({
    super.key,
    required this.repository,
    this.initialSection = 'Search',
    this.sharedText,
    this.onChangeTask,
    this.initialBoard = false,
    this.onBoardSelected,
    this.includeNote,
    this.autofocusSearch = false,
    this.shortcuts,
    this.onImportFile,
    this.onQuickTodo,
    this.onTaskPlanned,
    this.onQuickTodosChanged,
    this.onJournalChanged,
    this.onTagsChanged,
    this.embedded = false,
    this.active = true,
    this.onOpenDestination,
    this.taskView,
    this.request = 0,
    this.revision = 0,
    this.savedView,
    this.savedViewRequest = 0,
    this.onOpenTrash,
    this.onOpenHistory,
    this.onUseSavedView,
    this.onRecoverMedia,
    this.hasRecoverableMedia,
    this.onOpenViews,
    this.searchSettings,
    this.onOpenGraph,
    this.addJournalEntry = false,
    this.showToday = false,
    this.onManageTemplates,
  });
  final LocalNotebookRepository repository;
  final String initialSection;
  final String? sharedText;
  final Future<KnowledgeTask?> Function(KnowledgeTask)? onChangeTask;
  final bool initialBoard;
  final ValueChanged<bool>? onBoardSelected;
  final bool Function(Notebook)? includeNote;
  final bool autofocusSearch;
  final KeyboardShortcuts? shortcuts;
  final Future<void> Function(VoidCallback onImported)? onImportFile;
  final Future<bool> Function()? onQuickTodo;
  final Future<void> Function(Notebook)? onTaskPlanned;
  final Future<void> Function()? onQuickTodosChanged;
  final Future<void> Function(Notebook?)? onJournalChanged;
  final Future<void> Function(Iterable<String>)? onTagsChanged;
  final bool embedded, active, addJournalEntry, showToday;
  final Future<void> Function(KnowledgeDestination)? onOpenDestination;
  final String? taskView;
  final int request, revision, savedViewRequest;
  final VoidCallback? onOpenTrash, onOpenHistory;
  final KnowledgeView? savedView;
  final ValueChanged<KnowledgeView>? onUseSavedView;
  final VoidCallback? onRecoverMedia;
  final ValueListenable<bool>? hasRecoverableMedia;
  final ValueChanged<String>? searchSettings;
  final VoidCallback? onOpenViews, onOpenGraph, onManageTemplates;
  @override
  State<KnowledgePage> createState() => KnowledgePageState();
}

enum _TaskView {
  today('Today'),
  unsorted('Unsorted'),
  projects('Projects'),
  all('All tasks'),
  completed('Completed');

  const _TaskView(this.label);
  final String label;
}

class KnowledgePageState extends State<KnowledgePage> {
  late final _store = KnowledgeStore(widget.repository);
  late final _backup = LibraryBackup(widget.repository);
  late String _section = widget.initialSection == unsortedTodos
      ? 'Tasks'
      : widget.initialSection;
  late _TaskView _taskView =
      _requestedTaskView ??
      (widget.initialSection == unsortedTodos
          ? _TaskView.unsorted
          : _TaskView.all);
  _TaskView? get _requestedTaskView => _TaskView.values
      .where((view) => view.name == widget.taskView)
      .firstOrNull;
  Future<MarkdownDocument>? _journalPreview;
  (String, DateTime)? _journalPreviewKey;
  final _journalPreviewScroll = ScrollController();
  String _projectFilter = '';
  String _boardProject = '';
  late bool _showBoard = widget.initialBoard;
  TodoStage _boardStage = TodoStage.planned;
  (String, TodoStage)? _boardRetry;
  final _query = TextEditingController();
  final _inlineTask = TextEditingController();
  final _searchFocus = FocusNode();
  final _hubFocus = FocusNode();
  String _tag = '', _folder = '', _kind = 'all';
  FileDateFilter? _dateFilter;
  String? _selectedViewName;
  String _tagSearch = '';
  bool? _filtersExpanded;
  bool _completedOnly = false;
  bool _completedAllTasksOnly = false;
  bool _onlyTasks = false,
      _busy = false,
      _searching = false,
      _cancelRequested = false;
  int _generation = 0, _reloadRequest = 0, _completed = 0, _total = 0;
  Completer<void>? _operation;
  String? _error, _backupStatus;
  KnowledgeScan? _scan;
  List<Notebook> _notes = [];
  List<({File file, FileStat stat})> _backups = [];
  DateTime _today = DateUtils.dateOnly(DateTime.now());
  late DateTime _date = _today;
  Timer? _midnight;
  late DateTime _journalMonth = DateTime(_date.year, _date.month);
  bool get _taskSection => _section == 'Tasks';
  bool get _taskBoard => _taskSection && _showBoard;
  bool get _inViewsArea => widget.embedded && widget.initialSection == 'Views';
  bool get _showCompletedTasks =>
      _taskView == _TaskView.completed ||
      (_taskView == _TaskView.all && _completedAllTasksOnly);
  bool get _fixedTag => _section == 'Inbox';
  bool get _autoSearch => _taskSection || _section == 'Inbox';
  bool get _resultsSection => _section == 'Search' || _autoSearch;
  @override
  void initState() {
    super.initState();
    _watchMidnight();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final savedView = widget.savedView;
      if (savedView != null) _applySavedView(savedView);
      await _load();
      if (!mounted) return;
      if (widget.sharedText != null) {
        await _capture(widget.sharedText!);
      }
      if (!mounted || !widget.active) return;
      if (widget.embedded && widget.autofocusSearch && savedView == null) {
        _searchFocus.requestFocus();
      }
      if (_autoSearch || savedView != null) await _search();
      if (mounted && widget.addJournalEntry) await _appendJournal();
    });
  }

  void _watchMidnight() {
    final now = DateTime.now();
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    _midnight = Timer(tomorrow.difference(now), () {
      if (!mounted) return;
      final day = DateUtils.dateOnly(DateTime.now());
      final showingToday = _date == _today;
      _today = day;
      if (showingToday) {
        setState(() {
          _date = day;
          _journalMonth = DateTime(day.year, day.month);
        });
      }
      _watchMidnight();
    });
  }

  @override
  void didUpdateWidget(KnowledgePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final requested = oldWidget.request != widget.request;
    final revised = oldWidget.revision != widget.revision;
    final savedView = widget.savedView;
    final applyView =
        savedView != null &&
        (savedView != oldWidget.savedView ||
            widget.savedViewRequest != oldWidget.savedViewRequest);
    if (!widget.active ||
        (oldWidget.active && !requested && !revised && !applyView)) {
      return;
    }
    if (requested) {
      final view = _requestedTaskView;
      if (view != null) _taskView = view;
      if (widget.showToday) {
        _date = DateUtils.dateOnly(DateTime.now());
        _journalMonth = DateTime(_date.year, _date.month);
      }
    }
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || !widget.active) return;
      if (applyView) _applySavedView(savedView);
      if (_section == 'Search' &&
          requested &&
          !applyView &&
          widget.autofocusSearch) {
        _searchFocus.requestFocus();
      }
      if (_inViewsArea ||
          _section != 'Search' ||
          _scan == null ||
          revised ||
          applyView) {
        await _reload(runSearch: applyView, clearResults: applyView);
      }
      if (mounted && widget.active && requested && widget.addJournalEntry) {
        await _appendJournal();
      }
    });
  }

  @override
  void dispose() {
    _midnight?.cancel();
    _generation++;
    _query.dispose();
    _inlineTask.dispose();
    _searchFocus.dispose();
    _hubFocus.dispose();
    _journalPreviewScroll.dispose();
    super.dispose();
  }

  void _finishOperation() {
    final operation = _operation;
    _operation = null;
    if (mounted) {
      setState(() {
        _busy = false;
        _searching = false;
      });
    }
    operation?.complete();
  }

  Future<void> _work(Future<void> Function() action) async {
    if (_busy) return;
    _operation = Completer<void>();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) setState(() => _error = actionErrorMessage(error));
    } finally {
      _finishOperation();
    }
  }

  Future<void> _load() => _work(() async {
    await _store.reload();
    await widget.repository.catalog.load();
    final notes = await widget.repository.list();
    final backups = await _backupFiles();
    String? backupStatus;
    final statusFile = File('${_backup.directory.path}/status.json');
    if (await statusFile.exists()) {
      try {
        final status =
            jsonDecode(await statusFile.readAsString()) as Map<String, dynamic>;
        backupStatus = status['error'] == null
            ? 'Last automatic backup: ${status['lastSuccess']}'
            : 'Automatic backup failed: ${status['error']}';
      } catch (_) {
        backupStatus = 'Could not read automatic backup status.';
      }
    }
    if (mounted) {
      setState(() {
        if (_inViewsArea &&
            _selectedViewName != null &&
            !_store.views.any((view) => view.name == _selectedViewName)) {
          _section = 'Views';
          _selectedViewName = null;
          _scan = null;
        }
        _notes = notes;
        _backups = backups;
        _backupStatus = backupStatus;
      });
    }
  });

  Future<void> _reload({
    bool runSearch = false,
    bool clearResults = false,
  }) async {
    final request = ++_reloadRequest;
    final refreshResults =
        runSearch || _searching || _scan != null || _autoSearch;
    if (_searching) _generation++;
    while (mounted && request == _reloadRequest && _operation != null) {
      await _operation!.future;
    }
    if (!mounted || request != _reloadRequest) return;
    await _load();
    if (mounted &&
        request == _reloadRequest &&
        _error == null &&
        refreshResults) {
      await _search(keepResults: !clearResults);
    }
  }

  KnowledgeView get _view => KnowledgeView(
    '',
    query: _query.text.trim(),
    tag: _fixedTag ? _section : _tag,
    folder: _folder,
    kind: _taskSection ? 'all' : _kind,
    dateFilter: _taskSection ? null : _dateFilter,
    openTasks: _taskSection
        ? !_showCompletedTasks
        : _section == 'Search' && _onlyTasks,
    completedTasks: _taskSection
        ? _showCompletedTasks
        : _section == 'Search' && _completedOnly,
  );
  void submitSearch() => unawaited(_search());

  Future<void> _search({bool keepResults = false}) async {
    final generation = ++_generation;
    while (mounted && generation == _generation && _operation != null) {
      await _operation!.future;
    }
    if (!mounted || generation != _generation || !_resultsSection) return;
    final board = _taskBoard;
    final view = board ? const KnowledgeView('Board', openTasks: true) : _view;
    _operation = Completer<void>();
    setState(() {
      _busy = true;
      _error = null;
      if (!keepResults) _scan = null;
      _searching = true;
      _cancelRequested = false;
      _completed = 0;
      _total = 0;
    });
    try {
      final result = await _store.scan(
        view,
        includeNote: widget.includeNote,
        includeCompletedTasks:
            board ||
            (widget.embedded && _section == 'Search' && !view.tasksOnly),
        cancelled: () =>
            !mounted || generation != _generation || _cancelRequested,
        onProgress: (done, total) {
          if (mounted && generation == _generation) {
            setState(() {
              _completed = done;
              _total = total;
            });
          }
        },
        onPartial: (partial) {
          if (mounted && generation == _generation && partial.hits.isNotEmpty) {
            setState(() => _scan = partial);
          }
        },
      );
      if (mounted && generation == _generation) {
        setState(() {
          _scan = result;
          if (_cancelRequested) {
            _error = 'Search cancelled; partial results are shown.';
          }
        });
      }
    } catch (error) {
      if (mounted && generation == _generation) {
        setState(() => _error = actionErrorMessage(error));
      }
    } finally {
      _finishOperation();
    }
  }

  void _open(Notebook note, [String anchor = '']) {
    final destination = (note: note, anchor: anchor);
    if (widget.onOpenDestination case final open?) {
      unawaited(open(destination));
    } else {
      Navigator.pop(context, destination);
    }
  }

  Future<String?> _name(
    String title, {
    String initial = '',
    String? helper,
    bool allowEmpty = false,
  }) async {
    final form = GlobalKey<FormState>();
    var name = initial;
    return showDialog<String>(
      context: context,
      builder: (context) {
        void submit() {
          if (form.currentState!.validate()) {
            Navigator.pop(context, name.trim());
          }
        }

        return AlertDialog(
          scrollable: true,
          title: Text(title),
          content: Form(
            key: form,
            child: TextFormField(
              autofocus: true,
              initialValue: initial,
              onChanged: (value) => name = value,
              onFieldSubmitted: (_) => submit(),
              validator: (value) =>
                  (value?.trim().isEmpty ?? true) ? 'Enter a name.' : null,
              decoration: InputDecoration(
                labelText: 'Name',
                helperText: helper,
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(onPressed: submit, child: const Text('Save')),
          ],
        );
      },
    );
  }

  Future<void> _capture([String initial = '']) async {
    final value = await showInboxCaptureDialog(context, initial: initial);
    if (value != null && mounted) {
      await _work(() async {
        final note = await _store.capture(value.$1, value.$2);
        if (mounted) _open(note, 'edit:end');
      });
    }
  }

  Future<void> _organizeInboxNote(Notebook note) async {
    final repository = widget.repository;
    late Uint8List raw, payload;
    late InkDocument? ink;
    Notebook? draft;
    await _work(() async {
      if (!await FileGateway.prepareClose()) {
        throw const FormatException('Could not save open files.');
      }
      final snapshot = await repository.snapshotForSync(note.id);
      if (snapshot == null) throw StateError('This file was removed.');
      final (current, bytes, drawing) =
          await LocalNotebookRepository.decodeInkValidated(snapshot.archive);
      raw = snapshot.raw;
      payload = bytes;
      ink = drawing;
      draft = current.copy(
        tags: current.tags
            .where((tag) => tag.toLowerCase() != 'inbox')
            .toList(),
      );
    });
    final initial = draft;
    if (!mounted || !_fixedTag || initial == null) return;
    final updated = await showDialog<Notebook>(
      context: context,
      builder: (_) => OrganizeDialog(note: initial, repository: repository),
    );
    if (updated == null || !mounted) return;
    final saved = updated.copy(modified: DateTime.now());
    var organized = false;
    await _work(() async {
      final archive = await LocalNotebookRepository.encodeAsync(
        saved,
        payload,
        ink: ink,
      );
      await repository.applySync(note.id, raw, archive);
      organized = true;
      await FileGateway.refreshOpenDocuments?.call();
    });
    if (!mounted || !organized) return;
    await _reload();
    if (mounted) unawaited(_syncMetadataChanges([saved]));
  }

  Future<void> _template([MarkdownTemplate? template]) async {
    final name = TextEditingController(text: template?.name);
    final source = TextEditingController(text: template?.source);
    final form = GlobalKey<FormState>();
    final value = await showDialog<(String, String)>(
      context: context,
      builder: (context) {
        void submit() {
          if (form.currentState!.validate()) {
            Navigator.pop(context, (name.text.trim(), source.text));
          }
        }

        return AlertDialog(
          scrollable: true,
          title: Text(
            template == null
                ? 'Create Markdown template'
                : 'Edit Markdown template',
          ),
          content: SizedBox(
            width: 560,
            child: Form(
              key: form,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextFormField(
                    controller: name,
                    decoration: const InputDecoration(
                      labelText: 'Template name',
                    ),
                    validator: (value) => (value?.trim().isEmpty ?? true)
                        ? 'Enter a template name.'
                        : null,
                    onFieldSubmitted: (_) => submit(),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: source,
                    minLines: 8,
                    maxLines: 18,
                    decoration: const InputDecoration(
                      labelText: 'Markdown',
                      helperText:
                          '{{date}} · {{weekday}} · {{year}} · {{title}}',
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(onPressed: submit, child: const Text('Save template')),
          ],
        );
      },
    );
    await Future<void>.delayed(const Duration(milliseconds: 250));
    name.dispose();
    source.dispose();
    if (value != null && mounted) {
      await _work(() async {
        final updated = MarkdownTemplate(
          template?.id ?? LocalNotebookRepository.newId(),
          value.$1,
          value.$2,
        );
        await _store.updateSettings((settings) {
          settings.templates = [
            ...settings.templates.where((t) => t.id != updated.id),
            updated,
          ];
        });
      });
    }
  }

  Future<void> _saveView() async {
    final name = await _name('Save search view');
    if (name == null || name.isEmpty || !mounted) return;
    final view = _view;
    await _work(() async {
      await _store.updateSettings((settings) {
        settings.views = [
          ...settings.views.where((v) => v.name != name),
          KnowledgeView(
            name,
            query: view.query,
            tag: view.tag,
            folder: view.folder,
            kind: view.kind,
            openTasks: view.openTasks,
            completedTasks: view.completedTasks,
            dateFilter: view.dateFilter,
          ),
        ];
      });
      _showFeedback('Search view saved.');
    });
  }

  Widget _inlineTaskField() => TextField(
    controller: _inlineTask,
    enabled: !_busy,
    textInputAction: TextInputAction.done,
    onSubmitted: (_) => _addInlineTask(),
    decoration: InputDecoration(
      labelText: 'Quick add task',
      suffixIcon: ValueListenableBuilder(
        valueListenable: _inlineTask,
        builder: (context, value, _) => IconButton(
          tooltip: 'Add task',
          onPressed: _busy || value.text.trim().isEmpty ? null : _addInlineTask,
          icon: const Icon(Icons.add),
        ),
      ),
    ),
  );

  Future<void> _addInlineTask() async {
    final text = _inlineTask.text.trim();
    if (_busy || text.isEmpty) return;
    await _work(() async {
      final project = _taskBoard
          ? widget.repository.catalog.projectFolder(_boardProject, null)?.id
          : _taskView == _TaskView.projects && _projectFilter.isNotEmpty
          ? _projectFilter
          : null;
      await _store.addQuickTodo(
        text,
        projectId: project,
        due: !_taskBoard && _taskView == _TaskView.today
            ? DateTime.now()
            : null,
      );
      if (!mounted) return;
      _inlineTask.clear();
      if (_taskBoard) {
        setState(() => _boardStage = TodoStage.planned);
      } else if (_taskView == _TaskView.completed) {
        setState(() => _taskView = _TaskView.all);
      }
    });
    if (!mounted || _error != null) return;
    unawaited(_syncQuickTaskChanges());
    await _search(keepResults: true);
  }

  Future<void> _removeTask(KnowledgeTask task) async {
    if (_busy) return;
    Future<void> Function()? restore;
    await _work(() async {
      if (task.quickTodo case final todo?) {
        final deletion = await _store.deleteQuickTodo(todo);
        restore = () async {
          final restored = await _store.restoreQuickTodo(todo, deletion);
          FileGateway.taskTimerChanged?.call(
            task,
            task.afterQuickTodoTimerEdit(restored),
          );

          unawaited(_syncQuickTaskChanges());
        };
        unawaited(_syncQuickTaskChanges());
      } else {
        restore = await _removeDocumentTask(task);
      }
    });
    if (!mounted || _error != null) return;
    FileGateway.taskTimerChanged?.call(task, null);
    final undo = restore;
    if (undo != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('To-do deleted.'),
          action: SnackBarAction(
            label: 'Undo',
            onPressed: () => unawaited(_undoTaskDeletion(undo)),
          ),
        ),
      );
    }
    await _search(keepResults: true);
  }

  Future<Future<void> Function()?> _removeDocumentTask(
    KnowledgeTask task,
  ) async {
    if (!await FileGateway.prepareClose()) {
      throw const FormatException('Save open files before deleting a task.');
    }
    final repository = widget.repository;
    final before = await repository.snapshotForSync(task.note.id);
    if (before == null) {
      throw const FormatException('The task no longer exists.');
    }
    final (_, bytes) = await LocalNotebookRepository.decodeValidated(
      before.archive,
    );
    final original = await decodeMarkdownAsync(bytes);
    final deletion = task.forDeletion();
    final expected = deletion.editDocument(original.source);
    await (widget.onChangeTask ?? _store.changeTask)(deletion);
    final after = await repository.snapshotForSync(task.note.id);
    if (after == null) return null;
    final (note, currentBytes, ink) =
        await LocalNotebookRepository.decodeInkValidated(after.archive);
    final document = await decodeMarkdownAsync(currentBytes);
    if (document.source != expected) return null;
    return () async {
      if (!await FileGateway.prepareClose()) {
        throw const FormatException(
          'Save open files before restoring the task.',
        );
      }
      final revived = MarkdownDocument(original.source, {
        ...original.assets,
        ...document.assets,
      });
      final archive = await LocalNotebookRepository.encodeAsync(
        note.copy(modified: DateTime.now()),
        revived.encode(),
        ink: ink,
      );
      await repository.applySync(note.id, after.raw, archive);
      await FileGateway.refreshOpenDocuments?.call();
      await widget.onTaskPlanned?.call(note);
    };
  }

  Future<void> _undoTaskDeletion(Future<void> Function() undo) async {
    if (!mounted) return;
    while (mounted && _operation != null) {
      await _operation!.future;
    }
    if (!mounted) return;
    await _work(undo);
    if (mounted && _error == null) await _search(keepResults: true);
  }

  Future<bool> _changeTask(KnowledgeTask task) async {
    if (_busy) return false;
    await _work(() async {
      if (task.quickTodo != null) {
        await _store.changeTask(task);
        if (mounted) await widget.onQuickTodosChanged?.call();
        return;
      }
      if (!await FileGateway.prepareClose()) {
        throw const FormatException(
          'Save open documents before changing a task.',
        );
      }
      await (widget.onChangeTask ?? _store.changeTask)(task);
    });
    final saved = _error == null;
    if (saved) FileGateway.taskTimerChanged?.call(task, null);
    if (mounted && saved) await _search(keepResults: true);
    return saved;
  }

  Future<void> _syncQuickTaskChanges() async {
    try {
      await widget.onQuickTodosChanged?.call();
    } catch (error) {
      if (mounted) {
        setState(
          () => _error =
              'Could not sync task changes. ${actionErrorMessage(error)}',
        );
      }
    }
  }

  TodoTimer _timerFor(KnowledgeTask task, {bool board = false}) {
    final location = '${task.note.id}:${task.anchor}';
    var current = task;
    Future<QuickTodo?> update({
      TodoTimerAction? timer,
      Duration? workTime,
      Duration? countdown,
    }) async {
      final previous = current;
      QuickTodo? updated;
      if (current.quickTodo case final quickTodo?) {
        updated = await _store.changeQuickTodoTimer(
          quickTodo.id,
          timer: timer,
          workTime: workTime,
          countdown: countdown,
        );
        current = current.afterQuickTodoTimerEdit(updated);
        if (mounted) unawaited(_syncQuickTaskChanges());
      } else {
        if (!await FileGateway.prepareClose()) {
          throw const FormatException(
            'Save open documents before changing a task timer.',
          );
        }
        final documentTask = await (widget.onChangeTask ?? _store.changeTask)(
          current.withTimer(
            timer: timer,
            workTime: workTime,
            countdown: countdown,
          ),
        );
        if (documentTask == null) {
          throw StateError('Could not save the task timer.');
        }
        current = documentTask;
        updated = current.todo;
      }
      FileGateway.taskTimerChanged?.call(previous, current);
      if (mounted) {
        setState(() {
          _scan?.tasksByLocation[location] = current;
          if (board && timer == TodoTimerAction.start) {
            _boardStage = TodoStage.doing;
          }
        });
        if (board &&
            current.linkId != null &&
            previous.todo?.stage != current.todo?.stage) {
          unawaited(_search(keepResults: true));
        }
      }
      return updated;
    }

    return TodoTimer(
      todo: task.todo!,
      directStart: widget.embedded,
      boardControl: board,
      onChanged: _busy ? null : update,
      onComplete: () => _changeTask(current),
      onTimerClosed: task.quickTodo == null
          ? () => _search(keepResults: true)
          : null,
    );
  }

  Future<void> _quickTodo() async {
    final added =
        await (widget.onQuickTodo?.call() ??
            showQuickTodoDialog(context, widget.repository));
    if (!mounted || !added) return;
    if (widget.onQuickTodo == null) await widget.onQuickTodosChanged?.call();
    if (!mounted) return;
    if (widget.embedded) {
      await _reload();
    } else {
      _selectSection(unsortedTodos);
    }
  }

  Future<void> _planTodo(KnowledgeTask task) async {
    final plan = await showDialog<TodoPlan>(
      context: context,
      builder: (_) =>
          PlanTodoDialog(task: task, catalog: widget.repository.catalog),
    );
    if (!mounted || plan == null) return;
    await _work(() async {
      if (task.quickTodo == null && !await FileGateway.prepareClose()) {
        throw const FormatException(
          'Save open documents before changing a task.',
        );
      }
      final note = await _store.planQuickTodo(
        task,
        projectId: plan.projectId,
        newProject: plan.newProject,
        due: plan.due,
        text: plan.text,
      );
      if (!mounted) return;
      if (note == null) {
        await widget.onQuickTodosChanged?.call();
      } else {
        await FileGateway.refreshOpenDocuments?.call();
        if (mounted) await widget.onTaskPlanned?.call(note);
      }
    });
    if (mounted && _error == null) await _search();
  }

  String? _taskProject(KnowledgeTask task) =>
      task.projectFolder(widget.repository.catalog)?.name;

  List<TaskBoardCard> _boardCards() {
    final groups = <String, List<KnowledgeTask>>{};
    for (final task
        in _scan?.tasksByLocation.values ?? const <KnowledgeTask>[]) {
      if (task.todo == null || widget.includeNote?.call(task.note) == false) {
        continue;
      }
      final link = task.linkId;
      final id = link != null
          ? 'linked:$link'
          : '${task.note.id}:${task.anchor}';
      groups.putIfAbsent(id, () => []).add(task);
    }
    final catalog = widget.repository.catalog;
    final selectedProject = catalog.projectFolder(_boardProject, null)?.id;
    final cards = <TaskBoardCard>[];
    for (final entry in groups.entries) {
      final tasks = entry.value;
      bool matches(KnowledgeTask task) {
        final project = task.projectFolder(catalog)?.id;
        return _boardProject == KnowledgeView.unfiled
            ? project == null
            : selectedProject == null || project == selectedProject;
      }

      if (!tasks.any(matches)) continue;
      tasks.sort((a, b) {
        // Prefer a completed occurrence if versions diverged, then the
        // occurrence whose timer is already running.
        final stage = b.todo!.stage.index.compareTo(a.todo!.stage.index);
        if (stage != 0) return stage;
        final active = (b.todo!.timerStartedAt != null ? 1 : 0).compareTo(
          a.todo!.timerStartedAt != null ? 1 : 0,
        );
        if (active != 0) return active;
        final matching = (matches(b) ? 1 : 0).compareTo(matches(a) ? 1 : 0);
        if (matching != 0) return matching;
        final note = a.note.id.compareTo(b.note.id);
        return note == 0 ? a.line.compareTo(b.line) : note;
      });
      cards.add(
        TaskBoardCard(
          entry.key,
          tasks.first,
          tasks.where((task) => task.quickTodo == null).toList(),
        ),
      );
    }
    cards.sort((a, b) {
      final column = a.stage.index.compareTo(b.stage.index);
      if (column != 0) return column;
      final order = a.stage == TodoStage.done
          ? b.task.todo!.completionTime!.compareTo(a.task.todo!.completionTime!)
          : (a.task.due ?? '~').compareTo(b.task.due ?? '~');
      return order == 0 ? a.id.compareTo(b.id) : order;
    });
    return cards;
  }

  Future<void> _moveBoardTask(TaskBoardCard card, TodoStage stage) async {
    if (_busy) return;
    final task = card.task;
    await _work(() async {
      final change = task.withTimer(stage: stage);
      final KnowledgeTask? updated;
      if (task.quickTodo != null) {
        updated = await _store.changeTask(change);
        if (mounted) unawaited(_syncQuickTaskChanges());
      } else {
        if (!await FileGateway.prepareClose()) {
          throw const FormatException(
            'Save open documents before moving a task.',
          );
        }
        updated = await (widget.onChangeTask ?? _store.changeTask)(change);
      }
      FileGateway.taskTimerChanged?.call(task, updated);
    });
    if (!mounted) return;
    final failure = _error;
    setState(() {
      _boardRetry = failure == null ? null : (card.id, stage);
      if (failure == null) _boardStage = stage;
    });
    await _search(keepResults: true);
    if (mounted && failure != null) setState(() => _error = failure);
  }

  Widget _board() {
    final catalog = widget.repository.catalog;
    final project =
        _boardProject == KnowledgeView.unfiled ||
            catalog.folderName(_boardProject) != null
        ? _boardProject
        : '';
    final cards = _boardCards();
    final retry = _boardRetry;
    final retryCard = cards.where((card) => card.id == retry?.$1).firstOrNull;
    final projectPicker = DropdownButtonFormField<String>(
      key: ValueKey(project),
      initialValue: project,
      isExpanded: true,
      decoration: const InputDecoration(labelText: 'Project'),
      items: [
        const DropdownMenuItem(value: '', child: Text('All projects')),
        const DropdownMenuItem(
          value: KnowledgeView.unfiled,
          child: Text('No project'),
        ),
        for (final folder in catalog.folders)
          DropdownMenuItem(
            value: folder.id,
            child: Text(folder.name, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: _busy
          ? null
          : (value) => setState(() => _boardProject = value!),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LayoutBuilder(
                builder: (context, constraints) {
                  final switcher = _taskModeSwitch();
                  final quickAdd = _inlineTaskField();
                  if (constraints.maxWidth >= 770 &&
                      MediaQuery.textScalerOf(context).scale(14) <= 21) {
                    return Row(
                      spacing: 12,
                      children: [
                        switcher,
                        Expanded(child: quickAdd),
                        SizedBox(width: 220, child: projectPicker),
                      ],
                    );
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 8,
                    children: [
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: switcher,
                      ),
                      quickAdd,
                      projectPicker,
                    ],
                  );
                },
              ),
              if (retry != null && retryCard != null && _error != null)
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => _moveBoardTask(retryCard, retry.$2),
                  child: const Text('Retry move'),
                ),
            ],
          ),
        ),
        Expanded(
          child: TaskBoard(
            cards: cards,
            selected: _boardStage,
            onSelect: (stage) => setState(() => _boardStage = stage),
            onMove: _moveBoardTask,
            onOpen: (task) => _open(task.note, task.anchor),
            onPlan: _planTodo,
            timerFor: (task) => _timerFor(task, board: true),
            projectFor: _taskProject,
            enabled: !_busy,
          ),
        ),
      ],
    );
  }

  List<KnowledgeHit> _taskHits(KnowledgeScan scan, String today) {
    final include = widget.includeNote;
    final visible = include == null
        ? scan.hits
        : scan.hits.where((hit) => include(hit.note)).toList();
    if (!_taskSection ||
        _taskView == _TaskView.all ||
        _taskView == _TaskView.completed) {
      return visible;
    }
    final catalog = widget.repository.catalog;
    final selected = catalog.projectFolder(_projectFilter, null);
    final hits = visible.where((hit) {
      final task = scan.tasksByLocation['${hit.note.id}:${hit.anchor}'];
      if (task == null || !task.canPlan) return false;
      final project = task.projectFolder(catalog);
      return switch (_taskView) {
        _TaskView.unsorted => task.isQuickTodo && project == null,
        _TaskView.projects =>
          project != null && (selected == null || project.id == selected.id),
        _TaskView.today => switch (task.due) {
          final String due => due.compareTo(today) <= 0,
          null => false,
        },
        _TaskView.all || _TaskView.completed => true,
      };
    }).toList();
    if (_taskView == _TaskView.today) {
      hits.sort((a, b) {
        final date = scan.tasksByLocation['${a.note.id}:${a.anchor}']!.due!
            .compareTo(scan.tasksByLocation['${b.note.id}:${b.anchor}']!.due!);
        return date == 0 ? b.note.modified.compareTo(a.note.modified) : date;
      });
    }
    return hits;
  }

  Widget _taskViews() => Wrap(
    spacing: 8,
    runSpacing: 4,
    children: [
      for (final view in _TaskView.values)
        ChoiceChip(
          key: ValueKey('task-view-${view.name}'),
          label: Text(view.label),
          selected: view == _taskView,
          onSelected: _busy
              ? null
              : (_) {
                  if (view == _taskView) return;
                  final wasCompleted = _showCompletedTasks;
                  setState(() => _taskView = view);
                  if (wasCompleted != _showCompletedTasks) {
                    unawaited(_search());
                  }
                },
        ),
    ],
  );

  String? _taskDetails(KnowledgeHit hit, KnowledgeTask? task, String today) {
    final source =
        '${hit.note.title}${hit.anchor.startsWith('line=')
            ? ' · Line ${hit.anchor.substring(5)}'
            : hit.anchor.startsWith('page=')
            ? ' · Page ${hit.anchor.substring(5)}'
            : ''}';
    if (task?.canPlan != true) {
      final completed = task?.todo?.completionTime;
      return completed == null
          ? source
          : '$source · ${completedTaskLabel(context, completed)}';
    }
    final project = _taskProject(task!);
    final due = task.due;
    final details = [
      if (hit.note.title != hit.snippet) hit.note.title,
      ?project,
      if (task.todo?.completionTime case final completed?)
        completedTaskLabel(context, completed),
      if (due != null)
        '${due.compareTo(today) < 0 ? 'Overdue' : 'Due'} · '
            '${MaterialLocalizations.of(context).formatMediumDate(DateTime.parse(due))}',
    ];
    return details.isEmpty ? null : details.join(' · ');
  }

  void _changeSearchFilter(VoidCallback apply) {
    setState(apply);
    unawaited(_search());
  }

  Widget _dateFilterControl(bool enabled) => FileDateFilterButton(
    value: _dateFilter,
    onChanged: enabled
        ? (value) => _changeSearchFilter(() => _dateFilter = value)
        : null,
  );

  Widget _results() {
    final scan = _scan;
    final canFilter = !_busy || _searching;
    final today = journalDate(DateTime.now());
    final hits = scan == null ? const <KnowledgeHit>[] : _taskHits(scan, today);
    final taskIndices = <(String, String), int>{
      if (_view.tasksOnly)
        for (var i = 0; i < hits.length; i++)
          (hits[i].note.id, hits[i].anchor): i,
    };
    final filtersVisible =
        _filtersExpanded ?? NoterTheme.desktopControls(context);
    final activeFilters = [
      !_taskSection && _kind != 'all',
      !_fixedTag && _tag.isNotEmpty,
      _folder.isNotEmpty,
      !_taskSection && _dateFilter != null,
      _section == 'Search' && (_onlyTasks || _completedOnly),
      _taskSection && _taskView == _TaskView.all && _completedAllTasksOnly,
    ].where((value) => value).length;
    return CustomScrollView(
      key: PageStorageKey('knowledge-results-$_section'),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        SliverToBoxAdapter(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  children: [
                    if (_taskSection) ...[
                      LayoutBuilder(
                        builder: (context, constraints) {
                          final switcher = _taskModeSwitch();
                          final quickAdd = _inlineTaskField();
                          if (constraints.maxWidth >= 620 &&
                              MediaQuery.textScalerOf(context).scale(14) <=
                                  21) {
                            return Row(
                              spacing: 12,
                              children: [
                                Expanded(child: quickAdd),
                                switcher,
                              ],
                            );
                          }
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: 8,
                            children: [switcher, quickAdd],
                          );
                        },
                      ),
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: _taskViews(),
                      ),
                      const SizedBox(height: 8),
                      if (_taskView == _TaskView.projects)
                        DropdownButton<String>(
                          isExpanded: true,
                          value:
                              widget.repository.catalog.folderName(
                                    _projectFilter,
                                  ) ==
                                  null
                              ? ''
                              : _projectFilter,
                          items: [
                            const DropdownMenuItem(
                              value: '',
                              child: Text('All projects'),
                            ),
                            for (final folder
                                in widget.repository.catalog.folders)
                              DropdownMenuItem(
                                value: folder.id,
                                child: Text(
                                  folder.name,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                          onChanged: _busy
                              ? null
                              : (value) =>
                                    setState(() => _projectFilter = value!),
                        ),
                    ],
                    TextField(
                      controller: _query,
                      focusNode: _searchFocus,
                      autofocus: widget.autofocusSearch && _section == 'Search',
                      onSubmitted: (_) => _search(),
                      decoration: InputDecoration(
                        labelText: switch (_section) {
                          'Tasks' => 'Find an open task or file',
                          'Inbox' => 'Search the inbox',
                          _ =>
                            widget.embedded
                                ? 'Search titles, text and tasks'
                                : 'Search Markdown and PDFs',
                        },
                        suffixIcon: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: filtersVisible
                                  ? 'Hide search filters'
                                  : 'Show search filters',
                              isSelected: filtersVisible,
                              onPressed: _busy
                                  ? null
                                  : () => setState(
                                      () => _filtersExpanded = !filtersVisible,
                                    ),
                              icon: Badge(
                                isLabelVisible: activeFilters > 0,
                                label: Text('$activeFilters'),
                                child: const Icon(Icons.filter_alt_outlined),
                              ),
                            ),
                            IconButton(
                              tooltip: 'Search',
                              onPressed: _busy ? null : _search,
                              icon: const Icon(Icons.search),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (_section == 'Search' && widget.searchSettings != null)
                      ValueListenableBuilder<TextEditingValue>(
                        valueListenable: _query,
                        builder: (context, value, _) {
                          final query = value.text.trim();
                          if (query.isEmpty) return const SizedBox.shrink();
                          return Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: TextButton.icon(
                              onPressed: () => widget.searchSettings!(query),
                              icon: const Icon(Icons.settings_outlined),
                              label: const Text('Search in settings'),
                            ),
                          );
                        },
                      ),
                    if (filtersVisible) const SizedBox(height: 8),
                    if (!filtersVisible && !_taskSection && _dateFilter != null)
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: _dateFilterControl(canFilter),
                      ),
                    if (filtersVisible)
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (!_taskSection)
                            DropdownButton<String>(
                              value: _kind,
                              items: const [
                                DropdownMenuItem(
                                  value: 'all',
                                  child: Text('All files'),
                                ),
                                DropdownMenuItem(
                                  value: 'markdown',
                                  child: Text('Markdown'),
                                ),
                                DropdownMenuItem(
                                  value: 'pdf',
                                  child: Text('PDFs'),
                                ),
                                DropdownMenuItem(
                                  value: 'todo',
                                  child: Text('To-do lists'),
                                ),
                                DropdownMenuItem(
                                  value: 'media',
                                  child: Text('Media'),
                                ),
                              ],
                              onChanged: canFilter
                                  ? (v) => _changeSearchFilter(() => _kind = v!)
                                  : null,
                            ),
                          if (!_fixedTag)
                            DropdownButton<String>(
                              value: _tag,
                              items: [
                                const DropdownMenuItem(
                                  value: '',
                                  child: Text('All tags'),
                                ),
                                for (final tag in {
                                  ..._notes
                                      .expand((n) => n.tags)
                                      .where((tag) => tag.isNotEmpty),
                                  if (_tag.isNotEmpty) _tag,
                                }.toList()..sort())
                                  DropdownMenuItem(
                                    value: tag,
                                    child: SizedBox(
                                      width: 100,
                                      child: Text(
                                        tag,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ),
                              ],
                              onChanged: canFilter
                                  ? (v) => _changeSearchFilter(() => _tag = v!)
                                  : null,
                            ),
                          DropdownButton<String>(
                            value: _folder,
                            items: [
                              const DropdownMenuItem(
                                value: '',
                                child: Text('All folders'),
                              ),
                              const DropdownMenuItem(
                                value: KnowledgeView.unfiled,
                                child: Text('Unfiled'),
                              ),
                              for (final folder
                                  in widget.repository.catalog.folders)
                                DropdownMenuItem(
                                  value: folder.id,
                                  child: SizedBox(
                                    width: 110,
                                    child: Text(
                                      folder.name,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ),
                              if (_folder.isNotEmpty &&
                                  _folder != KnowledgeView.unfiled &&
                                  widget.repository.catalog.folderName(
                                        _folder,
                                      ) ==
                                      null)
                                DropdownMenuItem(
                                  value: _folder,
                                  child: const SizedBox(
                                    width: 110,
                                    child: Text(
                                      'Unavailable folder',
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ),
                            ],
                            onChanged: canFilter
                                ? (v) => _changeSearchFilter(() => _folder = v!)
                                : null,
                          ),
                          if (!_taskSection) _dateFilterControl(canFilter),
                          if (_section == 'Search' ||
                              (_taskSection && _taskView == _TaskView.all))
                            DropdownButton<String>(
                              value: _taskSection
                                  ? (_completedAllTasksOnly
                                        ? 'completed'
                                        : 'open')
                                  : _completedOnly
                                  ? 'completed'
                                  : _onlyTasks
                                  ? 'open'
                                  : '',
                              items: [
                                if (!_taskSection)
                                  const DropdownMenuItem(
                                    value: '',
                                    child: Text('Any result'),
                                  ),
                                const DropdownMenuItem(
                                  value: 'open',
                                  child: Text('Open tasks only'),
                                ),
                                const DropdownMenuItem(
                                  value: 'completed',
                                  child: Text('Completed tasks only'),
                                ),
                              ],
                              onChanged: canFilter
                                  ? (value) => _changeSearchFilter(() {
                                      if (_taskSection) {
                                        _completedAllTasksOnly =
                                            value == 'completed';
                                      } else {
                                        _onlyTasks = value == 'open';
                                        _completedOnly = value == 'completed';
                                      }
                                    })
                                  : null,
                            ),

                          if (!_taskSection || _taskView == _TaskView.all)
                            OutlinedButton(
                              onPressed: _busy ? null : _saveView,
                              child: const Text('Save view'),
                            ),
                        ],
                      ),
                  ],
                ),
              ),
              if (widget.embedded &&
                  _section == 'Search' &&
                  scan == null &&
                  !_searching)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    'PDF content is searchable when the file contains a text layer.',
                  ),
                ),
              if (_searching) Text('Scanning $_completed / $_total files…'),
              if (scan != null && scan.warnings.isNotEmpty)
                TextButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => AlertDialog(
                      title: const Text('Search warnings'),
                      content: SizedBox(
                        width: 400,
                        height: 260,
                        child: ListView(
                          children: [
                            for (final warning in scan.warnings)
                              ListTile(title: Text(warning)),
                          ],
                        ),
                      ),
                    ),
                  ),
                  child: Text('${scan.warnings.length} indexing warnings'),
                ),
            ],
          ),
        ),
        if ((scan == null || hits.isEmpty) && !_searching)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Text(
                scan == null
                    ? (_section == 'Tasks'
                          ? 'Quick to-dos are standalone. Checklist tasks stay in their Markdown or to-do file. Plan either type from the task row.'
                          : 'Enter text, or leave it empty to list all matching files.')
                    : _taskSection && _view.query.isEmpty
                    ? switch (_taskView) {
                        _TaskView.unsorted => 'No open unsorted to-dos.',
                        _TaskView.today =>
                          'No open to-dos due today or overdue.',
                        _TaskView.projects => 'No open project to-dos.',
                        _TaskView.all when _completedAllTasksOnly =>
                          'No completed tasks.',
                        _TaskView.all => 'No matches.',
                        _TaskView.completed => 'No completed tasks.',
                      }
                    : 'No matches.',
              ),
            ),
          )
        else if (scan != null && hits.isNotEmpty)
          SliverList.builder(
            itemCount: hits.length,
            findChildIndexCallback: (key) => key is ValueKey<(String, String)>
                ? taskIndices[key.value]
                : null,
            itemBuilder: (context, index) {
              final hit = hits[index];
              final task = scan.tasksByLocation['${hit.note.id}:${hit.anchor}'];
              final taskResult =
                  task != null && (_view.tasksOnly || widget.embedded);
              final details = _taskDetails(
                hit,
                taskResult ? task : null,
                today,
              );
              final width = MediaQuery.sizeOf(context).width;
              final stackActions =
                  width < 350 ||
                  (width < 620 &&
                      MediaQuery.textScalerOf(context).scale(14) >= 24);
              final actions = _view.tasksOnly && task != null
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (task.todo != null) _timerFor(task),
                        if (widget.embedded)
                          PopupMenuButton<String>(
                            tooltip: 'Task actions',
                            enabled: !_busy,
                            onSelected: (action) => switch (action) {
                              'source' => _open(hit.note, hit.anchor),
                              'plan' => unawaited(_planTodo(task)),
                              _ => unawaited(_removeTask(task)),
                            },
                            itemBuilder: (_) => [
                              if (task.quickTodo == null)
                                const PopupMenuItem(
                                  value: 'source',
                                  child: Text('Open source'),
                                ),
                              if (task.canPlan && !task.done)
                                const PopupMenuItem(
                                  value: 'plan',
                                  child: Text('Plan to-do'),
                                ),
                              const PopupMenuItem(
                                value: 'delete',
                                child: Text('Delete to-do'),
                              ),
                            ],
                          )
                        else if (task.canPlan && !task.done)
                          IconButton(
                            tooltip: 'Plan to-do',
                            onPressed: _busy ? null : () => _planTodo(task),
                            icon: const Icon(Icons.edit_calendar_outlined),
                          ),
                      ],
                    )
                  : null;
              final row = ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 6),
                horizontalTitleGap: 8,
                shape: Border(
                  bottom: BorderSide(
                    color: Theme.of(context).colorScheme.outlineVariant,
                  ),
                ),
                titleTextStyle: Theme.of(context).textTheme.titleMedium,
                leading: _view.tasksOnly && task != null
                    ? Checkbox(
                        value: task.done,
                        onChanged: _busy ? null : (_) => _changeTask(task),
                      )
                    : Icon(
                        taskResult
                            ? Icons.checklist
                            : hit.note.isMedia
                            ? Icons.perm_media_outlined
                            : hit.note.isMarkdown
                            ? Icons.description_outlined
                            : Icons.picture_as_pdf_outlined,
                      ),
                title: Text(
                  hit.snippet.trim().isEmpty ? '(Empty task)' : hit.snippet,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: !widget.embedded || _taskSection
                    ? (details == null
                          ? null
                          : Text(
                              details,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ))
                    : Text(
                        [
                          if (taskResult)
                            'Task'
                          else if (hit.note.isTodoList)
                            'To-do list'
                          else if (hit.note.isMarkdown)
                            'Markdown'
                          else if (hit.note.isPdf)
                            'PDF'
                          else
                            'Media',
                          if (details != null && details.isNotEmpty) details,
                        ].join(' · '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                trailing: _fixedTag
                    ? IconButton(
                        tooltip: 'Organize inbox file',
                        onPressed: _busy
                            ? null
                            : () => _organizeInboxNote(hit.note),
                        icon: const Icon(Icons.drive_file_move_outline),
                      )
                    : (stackActions ? null : actions),
                onTap: _busy && (!_searching || task?.quickTodo != null)
                    ? null
                    : task?.quickTodo != null
                    ? () => _planTodo(task!)
                    : () => _open(hit.note, hit.destinationAnchor),
              );
              return task == null || !_view.tasksOnly
                  ? row
                  : TaskRowActions(
                      key: ValueKey((hit.note.id, hit.anchor)),
                      onDelete: _busy ? null : () => _removeTask(task),
                      child: stackActions && actions != null
                          ? Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                row,
                                Padding(
                                  padding: const EdgeInsetsDirectional.only(
                                    end: 16,
                                    bottom: 4,
                                  ),
                                  child: Align(
                                    alignment: AlignmentDirectional.centerEnd,
                                    child: actions,
                                  ),
                                ),
                              ],
                            )
                          : row,
                    );
            },
          ),
      ],
    );
  }

  Future<void> _showJournalNote(Notebook note, {String anchor = ''}) async {
    if (widget.onOpenDestination case final open?) {
      await open((note: note, anchor: anchor));
      return;
    }
    await _work(() async {
      if (!await FileGateway.prepareClose() || !mounted) return;
      final bytes = await widget.repository.load(note.id);
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      final route = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (context) => MarkdownEditorPage(
            note: note,
            bytes: bytes,
            repository: widget.repository,
            initialAnchor: anchor,
            backLabel: 'Back to journal',
            onQuickTodosChanged: widget.onQuickTodosChanged,
            onJournalChanged: widget.onJournalChanged,
            onLibrary: () async => Navigator.pop(context, true),
          ),
        ),
      );
      if (!mounted) return;
      await FileGateway.refreshOpenDocuments?.call();
      if (route == true && mounted) await widget.onJournalChanged?.call(note);
      final notes = await widget.repository.list();
      if (mounted) setState(() => _notes = notes);
    });
  }

  Future<void> _createJournalPage() async {
    final day = _date;
    Notebook? note;
    await _work(() async {
      if (!await FileGateway.prepareClose() || !mounted || !widget.active) {
        return;
      }
      note = await _store.journal(day);
      final notes = await widget.repository.list();
      if (mounted) setState(() => _notes = notes);
    });
    if (mounted && widget.active && note != null) {
      await _showJournalNote(note!, anchor: 'edit:end');
    }
  }

  Future<void> _appendJournal() async {
    if (!await FileGateway.prepareClose() || !mounted) return;
    final day = _date;
    final note = await showDialog<Notebook>(
      context: context,
      builder: (_) => _JournalEntryDialog(
        date: day,
        onSave: (text, id, at) =>
            _store.appendJournal(day, text, entryId: id, recordedAt: at),
      ),
    );
    if (note == null || !mounted) return;
    await FileGateway.refreshOpenDocuments?.call();
    await _load();
    if (mounted) await widget.onJournalChanged?.call(note);
  }

  Future<void> _journalSettings() async {
    final selection = await showJournalTemplateSettings(context, _store, _date);
    if (selection == null || !mounted) return;
    await _work(() async {
      final (id, source, edited) = selection;
      await _store.selectJournalTemplate(id, source, edited: edited);
      if (mounted) await widget.onJournalChanged?.call(null);
    });
  }

  Widget _journal() {
    final byDay = <String, Notebook>{};
    for (final note in _notes) {
      final day = journalEntryDate(note);
      if (day == null) continue;
      if (note.id == 'journal-$day' || !byDay.containsKey(day)) {
        byDay[day] = note;
      }
    }
    final selectedNote = byDay[journalDate(_date)];
    void selectDay(DateTime day) {
      setState(() {
        _date = day;
        _journalMonth = DateTime(day.year, day.month);
      });
      final note = byDay[journalDate(day)];
      if (note != null && !widget.embedded) unawaited(_showJournalNote(note));
    }

    return ListView(
      padding: EdgeInsets.symmetric(
        vertical: 16,
        horizontal: MediaQuery.sizeOf(context).width < 340 ? 6 : 16,
      ),
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: _busy
                  ? null
                  : () => selectDay(DateUtils.dateOnly(DateTime.now())),
              icon: const Icon(Icons.today_outlined),
              label: const Text('Today'),
            ),
            OutlinedButton.icon(
              onPressed: _busy ? null : _journalSettings,
              icon: const Icon(Icons.tune),
              label: const Text('Journal template'),
            ),
            if (widget.onManageTemplates case final manage?)
              TextButton(
                onPressed: manage,
                child: const Text('Manage templates'),
              ),
          ],
        ),
        const SizedBox(height: 16),
        LayoutBuilder(
          builder: (context, constraints) {
            final calendar = JournalCalendar(
              month: _journalMonth,
              selected: _date,
              entryDays: byDay.keys.toSet(),
              onMonth: _busy
                  ? null
                  : (month) => setState(() => _journalMonth = month),
              onDay: _busy ? null : selectDay,
            );
            final details = Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.repository.catalog.displayPreferences.flag(
                        'landscapes',
                        true,
                      ) &&
                      constraints.maxWidth >= 680) ...[
                    SizedBox(
                      height: 104,
                      width: double.infinity,
                      child: LandscapeCover(journalDate(_date), variant: 3),
                    ),
                    const SizedBox(height: 16),
                  ],

                  Text(
                    MaterialLocalizations.of(context).formatFullDate(_date),
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 8),
                  if (selectedNote == null)
                    const Text('No journal entry for this day.')
                  else
                    TextButton.icon(
                      onPressed: _busy
                          ? null
                          : () => _showJournalNote(selectedNote),
                      icon: const Icon(Icons.description_outlined),
                      label: Text(selectedNote.title),
                    ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (selectedNote == null)
                        FilledButton.icon(
                          onPressed: _busy ? null : _createJournalPage,
                          icon: const Icon(Icons.note_add_outlined),
                          label: const Text('Create journal page'),
                        ),
                      FilledButton.tonalIcon(
                        onPressed: _busy ? null : _appendJournal,
                        icon: const Icon(Icons.add),
                        label: const Text('Add entry'),
                      ),
                    ],
                  ),
                  if (widget.embedded && selectedNote != null)
                    _journalDetail(selectedNote),
                ],
              ),
            );
            if (constraints.maxWidth < 680 ||
                MediaQuery.textScalerOf(context).scale(14) > 21) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [calendar, const Divider(height: 32), details],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: calendar),
                const SizedBox(width: 32),
                Expanded(child: details),
              ],
            );
          },
        ),
      ],
    );
  }

  Future<void> _toggleJournalTask(
    Notebook note,
    String source,
    int offset,
    bool checked,
  ) async {
    if (!widget.active || (source[offset] != ' ') == checked) return;
    await _work(() async {
      try {
        if (!await FileGateway.prepareClose()) {
          throw const FormatException(
            'Save open documents before changing a task.',
          );
        }
        if (!mounted) return;
        final end = source.indexOf('\n', offset);
        final text = visibleTaskText(
          source
              .substring(offset + 2, end < 0 ? source.length : end)
              .trimRight(),
        ).trim();
        final task = KnowledgeTask(
          note,
          offset,
          source.substring(0, offset).split('\n').length,
          text,
          markdownRevision(source),
          documentTodo: documentTask(
            source,
            offset,
            text,
            fallback: note.modified,
          ),
        );
        await (widget.onChangeTask ?? _store.changeTask)(task);
      } finally {
        if (mounted) setState(() => _journalPreviewKey = null);
      }
      if (mounted) await widget.onJournalChanged?.call(note);
    });
  }

  Future<void> _followJournalLink(Notebook journal, String href) async {
    final uri = Uri.tryParse(href);
    if (uri == null) return;
    if (uri.scheme == 'http' || uri.scheme == 'https') {
      await _work(() async {
        if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
          throw const FormatException('Could not open the link.');
        }
      });
      return;
    }
    final note = MarkdownLibrary.target(
      _notes.where(widget.includeNote ?? (_) => true).toList(),
      journal,
      href,
    );
    if (note != null) {
      await _showJournalNote(note, anchor: uri.fragment);
    } else if (mounted) {
      setState(() => _error = 'Could not find the linked file.');
    }
  }

  Widget _journalDetail(Notebook note) {
    final key = (note.id, note.modified);
    if (_journalPreviewKey != key) {
      _journalPreviewKey = key;
      _journalPreview = widget.repository
          .load(note.id)
          .then(decodeMarkdownAsync);
    }
    return FutureBuilder<MarkdownDocument>(
      key: ValueKey(note.id),
      future: _journalPreview,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return ListTile(
            title: const Text('Could not load the entry.'),
            trailing: TextButton(
              onPressed: () => setState(() => _journalPreviewKey = null),
              child: const Text('Retry preview'),
            ),
          );
        }
        final document = snapshot.data;
        if (document == null) return const LinearProgressIndicator();
        final source = document.source;
        const limit = 2400;
        final cutoff = source.length <= limit
            ? -1
            : source.lastIndexOf('\n', limit);
        final excerpt = source.length <= limit
            ? source
            : cutoff > 0
            ? '${source.substring(0, cutoff)}\n\n…'
            : '${visibleTaskText(source.split('\n').first).characters.take(limit)}…';
        // Preserve source offsets for the checklist while suppressing the
        // empty bullet inserted by the default journal template.
        final preview = excerpt.replaceAll('## Notes\n- \n', '## Notes\n  \n');
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: IgnorePointer(
              ignoring:
                  _busy || snapshot.connectionState != ConnectionState.done,
              child: CustomScrollView(
                controller: _journalPreviewScroll,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                slivers: [
                  MarkdownPreview(
                    document: MarkdownDocument(preview),
                    showImages: false,
                    scrollController: _journalPreviewScroll,
                    onToggle: (offset, checked) =>
                        _toggleJournalTask(note, source, offset, checked),
                    onFollow: (href) => _followJournalLink(note, href),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Future<bool> _confirmDelete(String kind, String name) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text('Delete $kind?'),
          content: Text('“$name” will be removed.'),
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

  Widget _templates() => DefaultTabController(
    length: 2,
    child: Column(
      children: [
        const TabBar(
          tabs: [
            Tab(text: 'Markdown'),
            Tab(text: 'PDF & pages'),
          ],
        ),
        Expanded(
          child: TabBarView(
            children: [
              _markdownTemplates(),
              TemplateLibrary(
                repository: widget.repository.templates,
                embedded: true,
                revision: widget.revision,
                onChanged: () async => widget.onJournalChanged?.call(null),
              ),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _markdownTemplates() => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      ListTile(
        title: const Text('Reusable Markdown templates'),

        trailing: IconButton(
          tooltip: 'Create Markdown template',
          onPressed: _busy ? null : () => _template(),
          icon: const Icon(Icons.add),
        ),
      ),
      for (final template in _store.templates)
        ListTile(
          title: Text(template.name),
          subtitle: Text(
            template.source,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          onTap: () => _template(template),
          trailing: IconButton(
            tooltip: 'Delete template',
            icon: const Icon(Icons.delete_outline),
            onPressed: _busy
                ? null
                : () => _work(() async {
                    if (!await _confirmDelete('template', template.name) ||
                        !mounted) {
                      return;
                    }
                    await _store.updateSettings((settings) {
                      settings.templates.removeWhere(
                        (t) => t.id == template.id,
                      );
                      if (settings.journalTemplate == template.id) {
                        settings.journalTemplate = null;
                      }
                    });
                  }),
          ),
        ),
    ],
  );
  void _browseTag(String tag) {
    final view = KnowledgeView('Files tagged $tag', tag: tag);
    if (widget.onUseSavedView case final open?) {
      open(view);
    } else {
      setState(() => _applySavedView(view));
      unawaited(_search());
    }
  }

  Future<void> _renameTag(String tag) async {
    final value = await _name(
      'Rename or merge tag',
      initial: tag,
      helper: 'Empty name removes the tag.',
      allowEmpty: true,
    );
    if (value == null || !mounted) return;
    await _work(() async {
      if (!await FileGateway.prepareClose()) {
        throw const FormatException('Could not save open files.');
      }
      final changed = await _store.renameTag(tag, value);
      await FileGateway.refreshOpenDocuments?.call();
      _notes = await widget.repository.list();
      if (_tag.toLowerCase() == tag.toLowerCase()) _tag = value.trim();
      if (mounted) unawaited(_syncMetadataChanges(changed));
    });
  }

  List<Notebook>? _countedTagNotes;
  List<(String, int)> _tagCounts = const [];
  Widget _tags() {
    if (!identical(_notes, _countedTagNotes)) {
      final counts = <String, (String, int)>{};
      for (final note in _notes) {
        final unique = <String, String>{};
        for (final value in note.tags) {
          final tag = value.trim();
          if (tag.isNotEmpty) unique.putIfAbsent(tag.toLowerCase(), () => tag);
        }
        for (final MapEntry(key: key, value: tag) in unique.entries) {
          counts[key] = (counts[key]?.$1 ?? tag, (counts[key]?.$2 ?? 0) + 1);
        }
      }
      _tagCounts = counts.values.toList()
        ..sort(
          (first, second) =>
              first.$1.toLowerCase().compareTo(second.$1.toLowerCase()),
        );
      _countedTagNotes = _notes;
    }
    final query = _tagSearch.trim().toLowerCase();
    final visible = _tagCounts
        .where((tag) => tag.$1.toLowerCase().contains(query))
        .toList();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: TextFormField(
            initialValue: _tagSearch,
            decoration: const InputDecoration(
              labelText: 'Search tags',
              prefixIcon: Icon(Icons.search),
            ),
            onChanged: (value) => setState(() => _tagSearch = value),
          ),
        ),
        Expanded(
          child: visible.isEmpty
              ? const Center(child: Text('No matching tags.'))
              : ListView.builder(
                  itemCount: visible.length,
                  itemBuilder: (context, index) {
                    final (tag, total) = visible[index];
                    return ListTile(
                      title: Text('#$tag'),
                      subtitle: Text('$total ${total == 1 ? 'file' : 'files'}'),
                      trailing: isSystemTag(tag)
                          ? null
                          : IconButton(
                              tooltip: 'Rename or merge tag: $tag',
                              onPressed: _busy ? null : () => _renameTag(tag),
                              icon: const Icon(Icons.edit_outlined),
                            ),
                      onTap: _busy ? null : () => _browseTag(tag),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Future<void> _syncMetadataChanges(List<Notebook> changed) async {
    try {
      if (widget.onTagsChanged case final sync?) {
        await sync(changed.map((note) => note.id));
      } else {
        await widget.onJournalChanged?.call(null);
        for (final note in changed) {
          if (!mounted) break;
          await widget.onJournalChanged?.call(note);
        }
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _error =
              'Could not sync metadata changes. ${actionErrorMessage(error)}',
        );
      }
    }
  }

  void _applySavedView(KnowledgeView view) {
    _section = 'Search';
    if (_inViewsArea) _selectedViewName = view.name;
    _query.text = view.query;
    _tag = view.tag;
    _kind = view.kind;
    _folder = view.folder;
    _dateFilter = view.dateFilter;
    _onlyTasks = view.openTasks;
    _completedOnly = view.completedTasks;
    _scan = null;
  }

  void _selectSavedView(KnowledgeView view) {
    final use = widget.onUseSavedView;
    if (!_inViewsArea && use != null) {
      use(view);
      return;
    }
    setState(() => _applySavedView(view));
    unawaited(_search());
  }

  Widget _savedViewSwitcher() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
    child: Row(
      children: [
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final view in _store.views)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 8),
                    child: ChoiceChip(
                      label: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 200),
                        child: Text(
                          view.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      selected: view.name == _selectedViewName,
                      onSelected: _busy && !_searching
                          ? null
                          : (_) => _selectSavedView(view),
                    ),
                  ),
              ],
            ),
          ),
        ),
        IconButton(
          tooltip: 'Manage saved views',
          onPressed: _busy && !_searching
              ? null
              : () => _selectSection('Views'),
          icon: const Icon(Icons.bookmarks_outlined),
        ),
      ],
    ),
  );

  Widget _views() => ListView(
    children: [
      if (_store.views.isEmpty)
        const ListTile(
          title: Text('Saved search views'),
          subtitle: Text(
            'Save combinations of text, type, folder, tag, date and task filters from Search.',
          ),
        ),
      for (final view in _store.views)
        ListTile(
          title: Text(view.name),
          subtitle: Text(
            [
              view.query,
              view.tag,
              if (view.kind != 'all')
                switch (view.kind) {
                  'markdown' => 'Markdown',
                  'pdf' => 'PDF',
                  'todo' => 'To-do lists',
                  'media' => 'Media',
                  _ => view.kind,
                },
              if (view.folder.isNotEmpty)
                view.folder == KnowledgeView.unfiled
                    ? 'Unfiled'
                    : widget.repository.catalog.folderName(view.folder) ??
                          'Unavailable folder',
              if (view.dateFilter case final date?)
                describeFileDateFilter(context, date),
              if (view.completedTasks)
                'Completed tasks'
              else if (view.openTasks)
                'Open tasks',
            ].where((v) => v.isNotEmpty).join(' · '),
          ),
          onTap: _busy ? null : () => _selectSavedView(view),
          trailing: IconButton(
            tooltip: 'Delete saved view',
            icon: const Icon(Icons.delete_outline),
            onPressed: _busy
                ? null
                : () => _work(() async {
                    if (!await _confirmDelete('saved view', view.name) ||
                        !mounted) {
                      return;
                    }
                    await _store.updateSettings((settings) {
                      settings.views.removeWhere(
                        (entry) => entry.name == view.name,
                      );
                    });
                  }),
          ),
        ),
    ],
  );
  Future<List<({File file, FileStat stat})>> _backupFiles() async => [
    for (final file in await _backup.list())
      (file: file, stat: await file.stat()),
  ];

  void _showFeedback(String message) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  String _backupDate(FileStat stat) {
    final local = stat.modified.toLocal();
    final localization = MaterialLocalizations.of(context);
    final time = localization.formatTimeOfDay(
      TimeOfDay.fromDateTime(local),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    return '${localization.formatMediumDate(local)} · $time';
  }

  Future<void> _restoreBackup({
    required Future<int> Function() length,
    required Future<Uint8List> Function() read,
  }) async {
    if (await length() > LibraryBackup.maxBytes) {
      throw const FormatException('Backup exceeds 512 MB.');
    }
    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Restore backup as copies?'),
        content: const Text(
          'This adds copies of the backed-up files and restores library settings. Existing files are kept.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Restore copies'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    if (!await FileGateway.prepareClose()) {
      throw const FormatException('Could not save open files.');
    }
    final notes = await _backup.restore(await read());
    await widget.shortcuts?.reload();
    await FileGateway.refreshOpenDocuments?.call();
    await widget.onQuickTodosChanged?.call();
    await _store.reload();
    _notes = await widget.repository.list();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            notes.isEmpty
                ? 'Restored library data.'
                : 'Restored library data and ${notes.length} file copies.',
          ),
        ),
      );
    }
  }

  Widget _backupPage() => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      if (widget.onOpenTrash case final open?)
        ListTile(
          leading: const Icon(Icons.delete_outline),
          title: const Text('Trash'),
          onTap: open,
        ),
      if (widget.onOpenHistory case final open?)
        ListTile(
          leading: const Icon(Icons.history),
          title: const Text('Version history'),
          onTap: open,
        ),
      if (widget.hasRecoverableMedia case final available?)
        ValueListenableBuilder<bool>(
          valueListenable: available,
          child: ListTile(
            leading: const Icon(Icons.perm_media_outlined),
            title: const Text('Recover media capture'),
            onTap: widget.onRecoverMedia,
          ),
          builder: (_, hasCaptures, child) =>
              hasCaptures ? child! : const SizedBox.shrink(),
        ),
      if (_backupStatus != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text(_backupStatus!),
        ),
      Align(
        alignment: Alignment.centerRight,
        child: IconButton(
          tooltip: 'About backups',
          icon: const Icon(Icons.info_outline),
          onPressed: () => showDialog<void>(
            context: context,
            builder: (context) => AlertDialog(
              title: const Text('Library backups'),
              content: const SingleChildScrollView(
                child: Text(
                  'Keep the latest seven local snapshots. Export copies to separate storage to protect against device loss. Restore adds copies and preserves existing notes. Library snapshots support up to 512 MB.',
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Close'),
                ),
              ],
            ),
          ),
        ),
      ),
      SwitchListTile(
        title: const Text('Automatic backups'),
        subtitle: const Text(
          'While the app is running, every 15 minutes when the library changes.',
        ),
        value: _store.automaticBackups,
        onChanged: _busy
            ? null
            : (v) => _work(() async {
                await _store.updateSettings((settings) {
                  settings.automaticBackups = v;
                });
              }),
      ),
      Wrap(
        spacing: 8,
        children: [
          FilledButton(
            onPressed: _busy
                ? null
                : () => _work(() async {
                    if (!await FileGateway.prepareClose()) {
                      throw const FormatException('Could not save open files.');
                    }
                    await _backup.create();
                    _backups = await _backupFiles();
                    _showFeedback('Backup created.');
                  }),
            child: const Text('Create backup'),
          ),
          OutlinedButton(
            onPressed: _busy
                ? null
                : () => _work(() async {
                    final file = await FileGateway().pick();
                    if (file == null) return;
                    await _restoreBackup(
                      length: file.length,
                      read: file.readAsBytes,
                    );
                  }),
            child: const Text('Restore backup as copies'),
          ),
        ],
      ),
      for (final (:file, :stat) in _backups)
        ListTile(
          title: Text(_backupDate(stat)),
          subtitle: Text(
            stat.size >= 1024 * 1024
                ? '${(stat.size / (1024 * 1024)).toStringAsFixed(1)} MiB'
                : '${(stat.size / 1024).toStringAsFixed(1)} KiB',
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: 'Restore backup as copies',
                icon: const Icon(Icons.restore),
                onPressed: _busy
                    ? null
                    : () => _work(() async {
                        await _restoreBackup(
                          length: file.length,
                          read: file.readAsBytes,
                        );
                      }),
              ),
              IconButton(
                tooltip: 'Export backup',
                icon: const Icon(Icons.save_alt),
                onPressed: _busy
                    ? null
                    : () => _work(() async {
                        if (await FileGateway().save(
                          file.uri.pathSegments.last,
                          await file.readAsBytes(),
                          'application/zip',
                        )) {
                          _showFeedback('Backup exported.');
                        }
                      }),
              ),
            ],
          ),
        ),
    ],
  );
  void _selectSection(String section) {
    _generation++;
    _reloadRequest++;
    if (widget.shortcuts != null) _hubFocus.requestFocus();
    setState(() {
      _section = section == unsortedTodos ? 'Tasks' : section;
      _taskView = section == unsortedTodos ? _TaskView.unsorted : _TaskView.all;
      _showBoard = false;
      _projectFilter = '';
      _selectedViewName = null;
      _scan = null;
      if (_autoSearch) {
        _kind = 'all';
        _query.clear();
        _folder = '';
        _tag = '';
        _dateFilter = null;
      }
    });
    if (_autoSearch) unawaited(_search());
  }

  KeyEventResult _handleShortcut(FocusNode node, KeyEvent event) {
    if (_busy || ModalRoute.of(context)?.isCurrent != true) {
      return KeyEventResult.ignored;
    }
    switch (widget.shortcuts?.match(event)) {
      case AppShortcut.knowledgeSearch:
        if (_section != 'Search') _selectSection('Search');
        _searchFocus.requestFocus();
      case AppShortcut.knowledgeTasks:
        _selectSection('Tasks');
      case AppShortcut.knowledgeJournal:
        _selectSection('Journal');
      case AppShortcut.knowledgeViews:
        _selectSection('Views');
      case AppShortcut.knowledgeBackups:
        _selectSection('Backups');
      case AppShortcut.knowledgeCapture:
        unawaited(_capture());
      case AppShortcut.quickTodo:
        unawaited(_quickTodo());
      case AppShortcut.knowledgeSubmit:
        if (_section != 'Search' && !_autoSearch) {
          return KeyEventResult.ignored;
        }
        unawaited(_search());
      case AppShortcut.importFile when widget.onImportFile != null:
        unawaited(
          widget.onImportFile!(() {
            if (mounted && ModalRoute.of(context)?.isCurrent == true) {
              Navigator.of(context).pop();
            }
          }),
        );
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: _hubFocus,
    autofocus:
        !widget.embedded && widget.shortcuts != null && !widget.autofocusSearch,
    onKeyEvent: widget.embedded ? null : _handleShortcut,
    child: _buildPage(),
  );

  static const _primarySections = [
    ('Search', Icons.search),
    ('Tasks', Icons.checklist),
    ('Journal', Icons.calendar_today_outlined),
    ('Inbox', Icons.inbox_outlined),
  ];
  static const _otherSections = [
    ('Tags', Icons.sell_outlined),
    ('Views', Icons.bookmark_border),
    ('Templates', Icons.dashboard_customize_outlined),
    ('Backups', Icons.backup_outlined),
  ];

  Widget _sectionTile(String title, IconData icon, VoidCallback? onTap) =>
      ListTile(
        key: ValueKey('knowledge-section-$title'),
        title: Text(title),
        leading: Icon(icon, size: 20),
        selected: _section == title,
        selectedTileColor: Theme.of(context).colorScheme.primaryContainer,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
        onTap: onTap,
      );

  Widget _sectionList(List<Widget> children, {bool shrinkWrap = false}) =>
      ListTileTheme(
        data: ListTileThemeData(
          minLeadingWidth: 18,
          horizontalTitleGap: 10,
          dense: NoterTheme.desktopControls(context),
          contentPadding: const EdgeInsets.symmetric(horizontal: 12),
          titleTextStyle: Theme.of(context).textTheme.bodyMedium,
        ),
        child: ListView(
          padding: const EdgeInsets.all(12),
          shrinkWrap: shrinkWrap,
          children: children,
        ),
      );

  Widget _sidebar() => SizedBox(
    width: 220,
    child: WorkspaceSidebar(
      key: const ValueKey('knowledge-sidebar'),
      child: Material(
        color: Theme.of(context).colorScheme.surface,
        child: _sectionList([
          for (final (title, icon) in _primarySections)
            _sectionTile(
              title,
              icon,
              _busy ? null : () => _selectSection(title),
            ),
          const Divider(),
          for (final (title, icon) in _otherSections)
            _sectionTile(
              title,
              icon,
              _busy ? null : () => _selectSection(title),
            ),
        ]),
      ),
    ),
  );

  Future<void> _openSections() async {
    final section = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) => SafeArea(
        top: false,
        child: _sectionList([
          for (final (title, icon) in _otherSections)
            _sectionTile(title, icon, () => Navigator.pop(context, title)),
        ], shrinkWrap: true),
      ),
    );
    if (mounted && !_busy && section != null) _selectSection(section);
  }

  Widget _bottomNavigation() {
    final index = _primarySections.indexWhere((entry) => entry.$1 == _section);
    return NavigationBar(
      selectedIndex: index == -1 ? _primarySections.length : index,
      onDestinationSelected: (index) {
        if (_busy) return;
        if (index == _primarySections.length) {
          unawaited(_openSections());
        } else {
          _selectSection(_primarySections[index].$1);
        }
      },
      destinations: [
        for (final (title, icon) in _primarySections)
          NavigationDestination(
            key: ValueKey('knowledge-section-$title'),
            enabled: !_busy,
            icon: Icon(icon),
            label: title,
          ),
        NavigationDestination(
          key: const ValueKey('knowledge-more-sections'),
          enabled: !_busy,
          icon: const Icon(Icons.more_horiz),
          label: index == -1 ? _section : 'More',
          tooltip: 'More sections',
        ),
      ],
    );
  }

  Widget _buildPage() {
    final desktop = NoterTheme.desktopControls(context);
    return Scaffold(
      appBar: widget.embedded
          ? null
          : AppBar(
              automaticallyImplyLeading: !widget.embedded,
              title: widget.embedded
                  ? null
                  : Text(
                      _taskSection && _taskView == _TaskView.unsorted
                          ? unsortedTodos
                          : 'Knowledge hub',
                    ),
              toolbarHeight: widget.embedded
                  ? 42
                  : NoterTheme.headerHeight(context),
              actions: [
                if (!widget.embedded)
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
                if (_section == 'Search') ...[
                  if (widget.onOpenViews case final views?)
                    IconButton(
                      tooltip: 'Saved views',
                      onPressed: views,
                      icon: const Icon(Icons.bookmarks_outlined),
                    ),
                  if (widget.onOpenGraph case final graph?)
                    IconButton(
                      tooltip: 'Graph view',
                      onPressed: graph,
                      icon: const Icon(Icons.hub_outlined),
                    ),
                ],
                if (_section == 'Inbox' && !widget.embedded)
                  IconButton(
                    tooltip: 'Quick capture',
                    onPressed: _busy ? null : _capture,
                    icon: const Icon(Icons.note_add_outlined),
                  ),
                IconButton(
                  tooltip: 'Reload',
                  onPressed: _busy ? null : _reload,
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
      bottomNavigationBar: widget.embedded || desktop
          ? null
          : _bottomNavigation(),
      body: SafeArea(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!widget.embedded && desktop) _sidebar(),
            Expanded(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1000),
                  child: _sectionBody(),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _taskModeSwitch() => SegmentedButton<bool>(
    segments: const [
      ButtonSegment(
        value: false,
        label: Text('List'),
        icon: Icon(Icons.view_list_outlined),
      ),
      ButtonSegment(
        value: true,
        label: Text('Board'),
        icon: Icon(Icons.view_kanban_outlined),
      ),
    ],
    selected: {_taskBoard},
    showSelectedIcon: false,
    onSelectionChanged: _busy && !_searching
        ? null
        : (values) {
            final board = values.single;
            if (board == _taskBoard) return;
            if (widget.onBoardSelected case final select?) {
              select(board);
            } else {
              setState(() => _showBoard = board);
              unawaited(_search());
            }
          },
  );

  Widget _sectionBody() => Column(
    children: [
      BusyProgress(busy: _busy),
      if (_inViewsArea && _section == 'Search') _savedViewSwitcher(),
      if (_searching)
        TextButton(
          onPressed: _cancelRequested
              ? null
              : () => setState(() => _cancelRequested = true),
          child: Text(
            _cancelRequested ? 'Cancelling search…' : 'Cancel search',
          ),
        ),
      if (_error != null)
        Padding(
          padding: const EdgeInsets.all(8),
          child: Text(
            _error!,
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ),
      Expanded(
        child: KeyedSubtree(
          key: ValueKey(_section),
          child: switch (_section) {
            'Journal' => _journal(),
            'Tags' => _tags(),
            'Templates' => _templates(),
            'Views' => _views(),
            'Backups' => _backupPage(),
            'Tasks' when _taskBoard => _board(),
            _ => _results(),
          },
        ),
      ),
    ],
  );
}

class _JournalEntryDialog extends StatefulWidget {
  const _JournalEntryDialog({required this.date, required this.onSave});

  final DateTime date;
  final Future<Notebook> Function(String text, String id, DateTime at) onSave;

  @override
  State<_JournalEntryDialog> createState() => _JournalEntryDialogState();
}

class _JournalEntryDialogState extends State<_JournalEntryDialog> {
  final _id = LocalNotebookRepository.newId();
  final _recordedAt = DateTime.now();
  String _text = '';
  String? _error;
  bool _saving = false;

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final note = await widget.onSave(_text, _id, _recordedAt);
      if (mounted) Navigator.pop(context, note);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = actionErrorMessage(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: AlertDialog(
      scrollable: true,
      title: const Text('Add journal entry'),
      content: SizedBox(
        width: 420,
        child: TextField(
          autofocus: true,
          readOnly: _saving,
          minLines: 3,
          maxLines: 10,
          onChanged: (value) => setState(() => _text = value),
          decoration: InputDecoration(
            labelText: 'Journal entry',
            helperText: MaterialLocalizations.of(
              context,
            ).formatFullDate(widget.date),
            errorText: _error,
            errorMaxLines: 3,
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _saving || _text.trim().isEmpty ? null : _save,
          child: Text(_saving ? 'Saving…' : 'Save entry'),
        ),
      ],
    ),
  );
}
