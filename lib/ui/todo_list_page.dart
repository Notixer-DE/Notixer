import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/file_gateway.dart';
import '../data/document_task.dart';
import '../data/keyboard_shortcuts.dart';
import '../data/knowledge.dart';
import '../data/linked_tasks.dart';
import '../data/markdown_document.dart';
import '../data/markdown_session.dart';
import '../data/notebook.dart';
import '../data/quick_todos.dart';
import '../data/todo_list.dart';
import 'document_tab.dart';
import 'noter_theme.dart';
import 'quick_switcher.dart';
import 'organize_dialog.dart';
import 'plan_todo_dialog.dart';
import 'todo_timer.dart';
import 'workspace_chrome.dart';

class TodoListPage extends StatefulWidget {
  const TodoListPage({
    super.key,
    required this.note,
    required this.bytes,
    required this.repository,
    this.initialAnchor = '',
    this.tabController,
    this.onLibrary,
  });

  final Notebook note;
  final Uint8List bytes;
  final LocalNotebookRepository repository;
  final String initialAnchor;
  final DocumentTabController? tabController;
  final Future<void> Function()? onLibrary;

  @override
  State<TodoListPage> createState() => _TodoListPageState();
}

class _TodoListPageState extends State<TodoListPage> {
  late final _document = decodeMarkdownAsync(widget.bytes);

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _document,
    builder: (context, snapshot) {
      final document = snapshot.data;
      if (document == null) {
        return Scaffold(
          appBar: AppBar(title: Text(widget.note.title)),
          body: Center(
            child: snapshot.hasError
                ? Text('Could not open the to-do list: ${snapshot.error}')
                : const CircularProgressIndicator(),
          ),
        );
      }
      return _TodoListEditor(page: widget, document: document);
    },
  );
}

class _TodoListEditor extends StatefulWidget {
  const _TodoListEditor({required this.page, required this.document});

  final TodoListPage page;
  final MarkdownDocument document;

  @override
  State<_TodoListEditor> createState() => _TodoListEditorState();
}

class _TodoListEditorState extends State<_TodoListEditor> {
  final _input = TextEditingController();
  final _inputFocus = FocusNode();
  final _scroll = ScrollController();
  late final MarkdownSession _session;
  List<TodoListItem> _items = const [];
  List<Key> _rowKeys = const [];
  Map<Key, int> _rowIndexes = const {};
  String? _parsedSource;
  String? _revision;

  String get _sourceRevision => _revision ??= markdownRevision(_source);
  int? _selectedLine;
  bool _leaving = false;
  bool _exporting = false;
  Future<bool> Function()? _previousClose;
  late final Future<bool> Function() _closeHandler = _session.save;
  TodoListPage get _page => widget.page;
  String get _source => _session.document.source;
  bool get _stackTaskActions {
    final width = MediaQuery.sizeOf(context).width;
    return width < 360 ||
        (width < 620 && MediaQuery.textScalerOf(context).scale(14) >= 24);
  }

  double get _taskContentHeight {
    final style = Theme.of(context).textTheme.bodyMedium!;
    final fontSize = MediaQuery.textScalerOf(context).scale(style.fontSize!);
    final lines = _stackTaskActions ? 3 : 2;
    return math.max(48.0, fontSize * (style.height ?? 1.4) * lines + 3);
  }

  double get _rowHeight => _taskContentHeight + (_stackTaskActions ? 48 : 0);

  @override
  void initState() {
    super.initState();
    _session = MarkdownSession(_page.note, widget.document, _page.repository)
      ..addListener(_changed);
    _readItems();
    if (_page.tabController case final tab?) {
      tab.attach(this, save: _session.save, anchor: _reveal);
      tab.changeTask = _changeTask;
      tab.currentSource = () => _source;
      tab.syncLinkedTask = _syncLinkedTaskFromPeer;
      tab.commandFor = (action) => switch (action) {
        AppShortcut.export => _export,
        AppShortcut.searchLibrary => _findTask,
        _ => null,
      };
      tab.refreshMetadata = () async {
        final notes = await _page.repository.list();
        if (!mounted) return;
        final current = notes
            .where((note) => note.id == _session.note.id)
            .firstOrNull;
        if (current == null) return;
        final previous = _session.note.modified;
        if (current.modified != previous &&
            !_session.dirty &&
            !_session.saving) {
          final document = await decodeMarkdownAsync(
            await _page.repository.load(current.id),
          );
          if (!mounted ||
              _session.dirty ||
              _session.saving ||
              _session.note.modified != previous) {
            return;
          }
          _session.document = document;
        }
        _session.note = current;
        _changed();
      };
    } else {
      _previousClose = FileGateway.beforeClose;
      FileGateway.beforeClose = _closeHandler;
    }
    if (_page.initialAnchor.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _reveal(_page.initialAnchor),
      );
    }
  }

  void _changed() {
    if (!mounted) return;
    _readItems();
    _page.tabController?.update(_session.note.title, _session.dirty);
    setState(() {});
  }

  void _readItems() {
    final source = _source;
    if (_parsedSource == source) return;
    _parsedSource = source;
    _revision = null;
    _selectedLine = null;
    _items = todoListItems(source);
    final occurrences = <({String? linkId, String text}), int>{};
    _rowKeys = [for (final item in _items) _rowKey(item, occurrences)];
    _rowIndexes = {
      for (var index = 0; index < _rowKeys.length; index++)
        _rowKeys[index]: index,
    };
  }

  Key _rowKey(
    TodoListItem item,
    Map<({String? linkId, String text}), int> occurrences,
  ) {
    final linkId = documentTaskLinkId(_source, item.offset);
    final identity = (linkId: linkId, text: linkId == null ? item.text : '');
    final index = occurrences.update(
      identity,
      (count) => count + 1,
      ifAbsent: () => 0,
    );
    return ValueKey((identity, index));
  }

  void _replace(String source) {
    if (source != _source) {
      _session.update(_session.document.copy(source: source));
    }
  }

  Future<bool> _saveSource(String source) => source == _source
      ? _session.save()
      : _session.saveDocument(_session.document.copy(source: source));

  void _add() {
    if (_leaving || _input.text.trim().isEmpty) return;
    _replace(appendTodoItem(_source, _input.text));
    _input.clear();
    _inputFocus.requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  Future<void> _edit(TodoListItem item) async {
    final source = _source;
    var text = item.text;
    final value = await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Edit task'),
          scrollable: true,
          content: TextFormField(
            initialValue: text,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'Task'),
            onChanged: (value) => setDialogState(() => text = value),
            onFieldSubmitted: (_) {
              if (text.trim().isNotEmpty) Navigator.pop(context, text);
            },
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: text.trim().isEmpty
                  ? null
                  : () => Navigator.pop(context, text),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || value == null || value.trim() == item.text) return;
    if (source != _source) {
      _message('The list changed. Open the task again to edit it.');
      return;
    }
    _replace(item.rename(source, value));
  }

  Future<void> _plan(TodoListItem item) async {
    final source = _source;
    final repository = _page.repository;
    final task = KnowledgeTask(
      _session.note,
      item.offset,
      item.line,
      item.text,
      _sourceRevision,
      canPlan: true,
      documentTodo: documentTask(
        source,
        item.offset,
        item.text,
        fallback: _session.note.modified,
      ),
    );
    await repository.catalog.load();
    if (!mounted || source != _source) return;
    final plan = await showDialog<TodoPlan>(
      context: context,
      builder: (_) => PlanTodoDialog(task: task, catalog: repository.catalog),
    );
    if (!mounted || plan == null || source != _source) return;
    try {
      final project = plan.newProject == null
          ? repository.catalog.projectFolder(plan.projectId, null)
          : await repository.catalog.ensureFolder(plan.newProject!);
      if (!mounted || source != _source) return;
      if (plan.projectId != null && project == null) {
        throw const FormatException('The project was removed.');
      }
      final saved = await _saveSource(
        planDocumentTask(
          source,
          item.offset,
          project: project?.name,
          projectId: project?.id,
          due: plan.due == null ? null : journalDate(plan.due!),
        ),
      );
      if (!saved && mounted) {
        _message(_session.error ?? 'Could not save the task.');
      }
    } catch (error) {
      if (mounted) _message('Could not plan the task: $error');
    }
  }

  Future<void> _delete(TodoListItem item) async {
    final source = _source;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Delete task?'),
        content: Text(item.text),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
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
    );
    if (!mounted || confirmed != true || source != _source) return;
    _removeActiveTimer(item);
    _replace(deleteDocumentTaskLine(source, item.offset));
  }

  Future<void> _findTask() async {
    final result = await showDialog<QuickSwitchEntry>(
      context: context,
      builder: (_) => QuickSwitcher(
        label: 'Find in to-do list',
        hint: 'Search task text',
        emptyMessage: 'No matching tasks',
        commands: const [],
        loadFiles: () async {
          final entries = [
            for (final item in _items)
              QuickSwitchEntry(
                item.text,
                item.done ? Icons.check_box : Icons.check_box_outline_blank,
                () => _reveal('line=${item.line}'),
              ),
          ];
          return (recent: entries.take(12).toList(), files: entries);
        },
      ),
    );
    if (mounted) await result?.run();
  }

  Future<void> _reveal(String anchor) async {
    if (!mounted || !anchor.startsWith('line=')) return;
    final line = int.tryParse(anchor.substring(5));
    final index = _items.indexWhere((item) => item.line == line);
    if (index < 0) return;
    setState(() => _selectedLine = line);
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || !_scroll.hasClients) return;
    _scroll.jumpTo(
      (_rowHeight * index).clamp(0, _scroll.position.maxScrollExtent),
    );
  }

  Future<bool> _syncLinkedTaskFromPeer(
    String linkId,
    bool done, {
    TodoStage? stage,
    bool reopenCompleted = true,
  }) async {
    if (!mounted) return false;
    final updated = syncDocumentTasksByLinkId(
      _source,
      linkId,
      done: done,
      stage: stage,
      reopenCompleted: reopenCompleted,
      previousModified: _session.note.modified,
    );
    if (updated == _source) return true;
    if (!await _saveSource(updated)) {
      throw FormatException(
        _session.error ?? 'Could not save the linked task.',
      );
    }
    return true;
  }

  Future<void> _propagateLinkedTask(String linkId, bool done) async {
    if (!await _session.save() || !mounted) return;
    final stage = done ? TodoStage.done : TodoStage.planned;
    if (FileGateway.syncLinkedTask case final sync?) {
      await sync(linkId, done, stage: stage, excludeNoteId: _session.note.id);
    } else {
      await syncLinkedTaskStatus(
        _page.repository,
        linkId,
        done: done,
        stage: stage,
        excludeNoteId: _session.note.id,
      );
    }
  }

  void _copyItem(TodoListItem item) {
    if (_leaving) return;
    final result = copyLinkedDocumentTask(
      _source,
      item.offset,
      generateId: LocalNotebookRepository.newId,
    );
    unawaited(Clipboard.setData(ClipboardData(text: result.clipboard)));
    if (result.source != _source) {
      _replace(result.source);
      unawaited(_session.save());
    }
    _message('Copied linked to-do.');
  }

  void _removeActiveTimer(TodoListItem item) {
    final notify = FileGateway.taskTimerChanged;
    if (notify == null) return;
    final todo = documentTask(
      _source,
      item.offset,
      item.text,
      fallback: _session.note.modified,
    );
    if (todo.timerStartedAt != null) {
      notify(
        KnowledgeTask(
          _session.note,
          item.offset,
          item.line,
          item.text,
          _sourceRevision,
          documentTodo: todo,
        ),
        null,
      );
    }
  }

  void _toggleItem(TodoListItem item, bool done) {
    if (done) _removeActiveTimer(item);
    final linkId = documentTaskLinkId(_source, item.offset);
    var updated = item.check(_source, done);
    if (linkId != null) {
      updated = syncDocumentTasksByLinkId(
        updated,
        linkId,
        done: done,
        stage: done ? TodoStage.done : TodoStage.planned,
      );
    }
    _replace(updated);
    if (linkId != null) {
      unawaited(
        _propagateLinkedTask(linkId, done).catchError(
          (Object error) => _message('Could not update linked to-dos: $error'),
        ),
      );
    }
  }

  Future<KnowledgeTask?> _changeTask(KnowledgeTask task) async {
    if (task.note.id != _session.note.id) {
      throw const FormatException('The task changed. Reload the task list.');
    }
    final edit = task.documentEdit(_source);
    if (!await _saveSource(edit.source)) throw StateError(_session.error!);
    if (edit.linkId case final link?) {
      await task.syncDocumentPeers(_page.repository, link);
    }
    final current = task.returnsUpdatedTask
        ? task.afterDocumentTimerEdit(
            edit.source,
            _session.note.modified,
            updatedOffset: edit.offset,
          )
        : null;
    FileGateway.taskTimerChanged?.call(task, current);
    return current;
  }

  TodoTimer _timerFor(TodoListItem item, QuickTodo todo) {
    var task = KnowledgeTask(
      _session.note,
      item.offset,
      item.line,
      item.text,
      _sourceRevision,
      documentTodo: todo,
    );
    return TodoTimer(
      todo: todo,
      onComplete: () async {
        if (!mounted || _leaving) return false;
        await _changeTask(task);
        return true;
      },
      onChanged: _leaving
          ? null
          : ({timer, workTime, countdown}) async {
              if (!mounted || _leaving) return null;
              final changed = await _changeTask(
                task.withTimer(
                  timer: timer,
                  workTime: workTime,
                  countdown: countdown,
                ),
              );
              if (changed != null) task = changed;
              return changed?.todo;
            },
    );
  }

  void _message(String message) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _export() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      if (!await _session.save() || !mounted) return;
      final bytes = await _page.repository.exportArchive(_session.note);
      if (!mounted) return;
      if (await FileGateway().save(
        FileGateway.exportName(_session.note.title, 'noter'),
        bytes,
        'application/zip',
      )) {
        _message('File saved.');
      }
    } catch (error) {
      _message('Could not save the file: $error');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _organize() async {
    final note = await showDialog<Notebook>(
      context: context,
      builder: (_) =>
          OrganizeDialog(note: _session.note, repository: _page.repository),
    );
    if (note != null && mounted) {
      _session.organize(note);
      await _session.save();
    }
  }

  Future<void> _leave() async {
    if (_leaving) return;
    if (_page.onLibrary case final showLibrary?) {
      await showLibrary();
      return;
    }
    setState(() => _leaving = true);
    final saved = await _session.save();
    if (!mounted) return;
    if (saved) {
      Navigator.pop(context);
    } else {
      setState(() => _leaving = false);
    }
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      if (_page.tabController == null)
        AppShortcut.save.defaultBinding: _session.save,
      if (_page.tabController == null)
        AppShortcut.searchLibrary.defaultBinding: _findTask,
    },
    child: PopScope(
      canPop: _page.tabController != null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _page.tabController == null) _leave();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            _session.note.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          toolbarHeight: NoterTheme.headerHeight(context),
          leadingWidth: DocumentTabsChrome.leadingWidth(context),
          leading: DocumentNavigation(child: BackButton(onPressed: _leave)),
          actions: [
            IconButton(
              tooltip:
                  _page.tabController?.shortcuts?.tooltip(
                    'Find in to-do list',
                    AppShortcut.searchLibrary,
                  ) ??
                  'Find in to-do list',
              onPressed: _findTask,
              icon: const Icon(Icons.search),
            ),
            PopupMenuButton<String>(
              tooltip: 'File menu',
              enabled: !_exporting,
              onSelected: (action) =>
                  action == 'organize' ? _organize() : _export(),
              itemBuilder: (_) => const [
                PopupMenuItem(
                  value: 'organize',
                  child: Text('Folder and tags'),
                ),
                PopupMenuItem(
                  value: 'export',
                  child: Text('Export Notixer archive'),
                ),
              ],
            ),
          ],
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                child: Column(
                  children: [
                    TextField(
                      controller: _input,
                      focusNode: _inputFocus,
                      textInputAction: TextInputAction.done,
                      onEditingComplete: _add,
                      decoration: InputDecoration(
                        labelText: 'New to-do',
                        suffixIcon: ValueListenableBuilder(
                          valueListenable: _input,
                          builder: (context, value, _) => IconButton(
                            tooltip: 'Add task',
                            onPressed: _leaving || value.text.trim().isEmpty
                                ? null
                                : _add,
                            icon: const Icon(Icons.add),
                          ),
                        ),
                      ),
                    ),
                    if (_session.error case final error?)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton(
                          onPressed: _session.save,
                          child: Text('$error · Retry'),
                        ),
                      ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: _items.isEmpty
                          ? const Center(child: Text('No tasks yet.'))
                          : ListView.builder(
                              controller: _scroll,
                              itemExtent: _rowHeight,
                              itemCount: _items.length,
                              findChildIndexCallback: (key) => _rowIndexes[key],
                              itemBuilder: (context, index) {
                                final item = _items[index];
                                final todo = documentTask(
                                  _source,
                                  item.offset,
                                  item.text,
                                  fallback: _session.note.modified,
                                );
                                final due = DateTime.tryParse(todo.due ?? '');
                                final details = [
                                  ?todo.project,
                                  if (due != null)
                                    MaterialLocalizations.of(
                                      context,
                                    ).formatMediumDate(due),
                                ];
                                final stacked = _stackTaskActions;
                                final actions = Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    _timerFor(item, todo),
                                    PopupMenuButton<String>(
                                      tooltip: 'Task actions',
                                      enabled: !_leaving,
                                      onSelected: (action) {
                                        switch (action) {
                                          case 'copy':
                                            _copyItem(item);
                                          case 'plan':
                                            _plan(item);
                                          case 'delete':
                                            _delete(item);
                                        }
                                      },
                                      itemBuilder: (_) => const [
                                        PopupMenuItem(
                                          value: 'plan',
                                          child: Text('Plan to-do'),
                                        ),
                                        PopupMenuItem(
                                          value: 'copy',
                                          child: Text('Copy linked to-do'),
                                        ),
                                        PopupMenuItem(
                                          value: 'delete',
                                          child: Text('Delete task'),
                                        ),
                                      ],
                                    ),
                                    IconButton(
                                      tooltip: 'Edit task',
                                      onPressed: _leaving
                                          ? null
                                          : () => _edit(item),
                                      icon: const Icon(Icons.edit_outlined),
                                    ),
                                  ],
                                );
                                final tile = ListTile(
                                  selected: _selectedLine == item.line,
                                  selectedTileColor: Theme.of(
                                    context,
                                  ).colorScheme.primaryContainer,
                                  contentPadding: EdgeInsets.zero,
                                  dense: true,
                                  minVerticalPadding: 0,
                                  horizontalTitleGap: 6,
                                  leading: Checkbox(
                                    value: item.done,
                                    visualDensity: VisualDensity.standard,
                                    materialTapTargetSize:
                                        MaterialTapTargetSize.padded,
                                    semanticLabel: item.text,
                                    onChanged: _leaving
                                        ? null
                                        : (value) => _toggleItem(item, value!),
                                  ),
                                  title: Text(
                                    item.text.isEmpty
                                        ? '(Empty task)'
                                        : item.text,
                                    maxLines: stacked || details.isEmpty
                                        ? 2
                                        : 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodyMedium!
                                        .copyWith(
                                          decoration: item.done
                                              ? TextDecoration.lineThrough
                                              : null,
                                        ),
                                  ),
                                  subtitle: details.isEmpty
                                      ? null
                                      : Text(
                                          details.join(' · '),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                  trailing: stacked ? null : actions,
                                );
                                return KeyedSubtree(
                                  key: _rowKeys[index],
                                  child: stacked
                                      ? Column(
                                          children: [
                                            Expanded(child: tile),
                                            SizedBox(
                                              height: 48,
                                              child: Align(
                                                alignment: AlignmentDirectional
                                                    .centerEnd,
                                                child: actions,
                                              ),
                                            ),
                                          ],
                                        )
                                      : tile,
                                );
                              },
                            ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  @override
  void dispose() {
    _page.tabController?.detach(this);
    if (identical(FileGateway.beforeClose, _closeHandler)) {
      FileGateway.beforeClose = _previousClose;
    }
    _session.removeListener(_changed);
    _session.dispose();
    _input.dispose();
    _inputFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }
}
