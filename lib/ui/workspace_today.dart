import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import '../data/file_gateway.dart';
import '../data/knowledge.dart';
import '../data/notebook.dart';
import 'study_page.dart';
import '../data/display_preferences.dart';
import 'landscape_cover.dart';
import 'plan_todo_dialog.dart';
import 'todo_timer.dart';
import 'busy_progress.dart';

class WorkspaceToday extends StatefulWidget {
  const WorkspaceToday({
    super.key,
    required this.repository,
    required this.current,
    required this.revision,
    required this.recentIds,
    required this.onOpen,
    this.onBrowse,
    required this.onCreateFile,
    required this.onImportFile,
    required this.onTasks,
    required this.onStudy,
    this.onFreeStudy,
    required this.onJournal,
    required this.onChangeTask,
    required this.changeDocumentTask,
    this.reviewClock,
  });

  final LocalNotebookRepository repository;
  final bool current;
  final int revision;
  final List<String> recentIds;
  final ValueChanged<Notebook> onOpen;
  final VoidCallback? onBrowse;
  final VoidCallback onTasks, onCreateFile, onImportFile;
  final void Function({required bool addEntry}) onJournal;
  final Future<void> Function() onStudy;
  final Future<void> Function()? onFreeStudy;
  final Future<void> Function(Notebook? note) onChangeTask;
  final Future<KnowledgeTask?> Function(KnowledgeTask) changeDocumentTask;
  final DateTime Function()? reviewClock;

  @override
  State<WorkspaceToday> createState() => _WorkspaceTodayState();
}

class _WorkspaceTodayState extends State<WorkspaceToday> {
  late final _store = KnowledgeStore(widget.repository);
  late Future<(List<KnowledgeTask>, List<Notebook>)> _data;
  late Future<StudyQueueIndex> _studyIndex;
  late Future<({int due, bool incomplete, bool canPractice})> _study;
  Future<StudyQueueIndex>? _cachedReviewIndex;
  List<(String, DateTime)>? _reviewVersions;
  Timer? _reviewTimer;
  final _pending = <String>{};

  DateTime get _reviewNow => (widget.reviewClock ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    _reload();
    _reviewTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (widget.current) {
        setState(() {
          _study = _studyIndex.then((queue) => queue.summary(_reviewNow));
        });
      }
    });
  }

  @override
  void dispose() {
    _reviewTimer?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(WorkspaceToday oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.current &&
        (!oldWidget.current || widget.revision != oldWidget.revision)) {
      _reload();
    }
  }

  Future<(List<KnowledgeTask>, List<Notebook>)> _load() async {
    await widget.repository.catalog.load();
    await widget.repository.catalog.readingPositions.load();
    final listing = await widget.repository.listForSearch();
    final notes = [for (final entry in listing.entries) entry.note];
    final today = journalDate(DateTime.now());
    final found = await _store.scan(
      const KnowledgeView('Due to-dos', openTasks: true),
      listing: listing,
      cancelled: () => !mounted,
    );
    final tasks =
        found.tasks
            .where(
              (task) => task.due != null && task.due!.compareTo(today) <= 0,
            )
            .toList()
          ..sort((a, b) => a.due!.compareTo(b.due!));
    return (tasks, notes);
  }

  void _reload() {
    _data = _load();
    _studyIndex = _reviewIndexFor(_data.then((data) => data.$2));
    _study = _studyIndex.then((queue) => queue.summary(_reviewNow));
  }

  Future<StudyQueueIndex> _reviewIndexFor(
    Future<List<Notebook>> listing,
  ) async {
    final notes =
        (await listing)
            .where((note) => note.isPdf || note.isFlashcardDeck)
            .toList()
          ..sort((a, b) => a.id.compareTo(b.id));
    final versions = [for (final note in notes) (note.id, note.modified)];
    if (listEquals(_reviewVersions, versions)) {
      return _cachedReviewIndex!;
    }
    _reviewVersions = versions;
    return _cachedReviewIndex = indexStudyQueue(
      widget.repository,
      listing: Future.value(notes),
      cancelled: () => !mounted || !identical(_reviewVersions, versions),
    );
  }

  void _taskChanged(KnowledgeTask task, {bool refresh = true}) {
    if (!mounted) return;
    if (refresh) {
      setState(() {
        _data = _load();
      });
    }
    unawaited(widget.onChangeTask(task.quickTodo == null ? task.note : null));
  }

  String _key(KnowledgeTask task) => '${task.note.id}:${task.anchor}';

  Future<bool> _change(KnowledgeTask task, bool? done) async {
    final key = _key(task);
    if (done == null || done == task.done || !_pending.add(key)) return false;
    try {
      if (task.quickTodo case final quick?) {
        await _store.changeTaskStatus(quick, done);
      } else {
        await widget.changeDocumentTask(task);
      }
      FileGateway.taskTimerChanged?.call(task, null);
      _taskChanged(task, refresh: task.quickTodo != null);
      return true;
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not update the task: $error')),
        );
        setState(() {
          _data = _load();
        });
      }
      return false;
    } finally {
      _pending.remove(key);
    }
  }

  Future<void> _plan(KnowledgeTask task) async {
    final key = _key(task);
    if (!_pending.add(key)) return;
    try {
      final plan = await showDialog<TodoPlan>(
        context: context,
        builder: (_) =>
            PlanTodoDialog(task: task, catalog: widget.repository.catalog),
      );
      if (!mounted || plan == null) return;
      if (task.quickTodo == null && !await FileGateway.prepareClose()) return;
      await _store.planQuickTodo(
        task,
        projectId: plan.projectId,
        newProject: plan.newProject,
        due: plan.due,
        text: plan.text,
      );
      if (task.quickTodo == null) {
        await FileGateway.refreshOpenDocuments?.call();
      }
      _taskChanged(task);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not update the task: $error')),
        );
      }
    } finally {
      _pending.remove(key);
    }
  }

  Widget? _timer(KnowledgeTask task, {bool focus = false}) {
    final todo = task.todo;
    if (todo == null) return null;
    var current = task;
    return TodoTimer(
      todo: todo,
      directStart: true,
      focusControl: focus,
      onComplete: () => _change(current, true),
      onChanged: ({timer, workTime, countdown}) async {
        final previous = current;
        final updated = switch (current.quickTodo) {
          final quick? => current.afterQuickTodoTimerEdit(
            await _store.changeQuickTodoTimer(
              quick.id,
              timer: timer,
              workTime: workTime,
              countdown: countdown,
            ),
          ),
          null => await widget.changeDocumentTask(
            current.withTimer(
              timer: timer,
              workTime: workTime,
              countdown: countdown,
            ),
          ),
        };
        if (updated != null) {
          current = updated;
          FileGateway.taskTimerChanged?.call(previous, updated);
        }
        _taskChanged(task);
        return updated?.todo;
      },
    );
  }

  Widget _section(
    String title,
    IconData icon,
    List<Widget> children, {
    int? count,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      color: title == 'Study'
          ? Color.alphaBlend(const Color(0x1819b290), colors.surface)
          : colors.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: colors.outlineVariant),
      ),
      child: ListTileTheme(
        data: ListTileTheme.of(
          context,
        ).copyWith(contentPadding: const EdgeInsets.symmetric(horizontal: 16)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: colors.primaryContainer,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      icon,
                      size: 20,
                      color: colors.onPrimaryContainer,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(title, style: theme.textTheme.titleLarge),
                    ),
                  ),
                  if (count != null)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(start: 8),
                      child: Text(
                        '$count',
                        semanticsLabel: '$count due',
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            ...children,
          ],
        ),
      ),
    );
  }

  Widget _dueTask(KnowledgeTask task, String today) => LayoutBuilder(
    builder: (context, constraints) {
      final scaledText = MediaQuery.textScalerOf(context).scale(14);
      final todo = task.todo;
      final showsElapsed =
          todo != null &&
          (todo.timerStartedAt != null ||
              todo.timerPaused ||
              todo.workMilliseconds > 0);
      final stacked =
          constraints.maxWidth < 336 ||
          (constraints.maxWidth < 440 && showsElapsed) ||
          (constraints.maxWidth < 580 && scaledText >= 21);
      final timer = _timer(task);
      final overdue = task.due!.compareTo(today) < 0;
      final row = ListTile(
        leading: Checkbox(
          value: task.done,
          semanticLabel: task.text,
          onChanged: (done) => _change(task, done),
        ),
        title: Text(task.text),
        onTap: () => _plan(task),
        subtitle: Text(
          [
            overdue ? 'Overdue' : 'Today',
            ?task.projectFolder(widget.repository.catalog)?.name,
            if (task.quickTodo == null) task.note.title,
          ].join(' · '),
          style: overdue
              ? TextStyle(color: Theme.of(context).colorScheme.error)
              : null,
        ),
        trailing: stacked ? null : timer,
      );
      if (!stacked || timer == null) return row;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          row,
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 8),
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: timer,
            ),
          ),
        ],
      );
    },
  );

  Widget _studySection() => _section('Study', Icons.school_outlined, [
    FutureBuilder(
      future: _study,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return ListTile(
            title: const Text('Could not check reviews'),
            trailing: TextButton(
              onPressed: () => setState(() {
                _reviewVersions = null;
                _reload();
              }),
              child: const Text('Retry'),
            ),
          );
        }
        final queue = snapshot.data;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ListTile(
              title: Text(
                queue == null
                    ? 'Checking reviews…'
                    : '${queue.due} ${queue.due == 1 ? 'review' : 'reviews'} due',
              ),
              subtitle: queue?.incomplete == true
                  ? const Text('Some notes could not be checked.')
                  : null,
            ),
            if ((queue?.due ?? 0) > 0 ||
                (queue?.canPractice == true && widget.onFreeStudy != null))
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: Wrap(
                  spacing: 8,
                  children: [
                    if ((queue?.due ?? 0) > 0)
                      TextButton.icon(
                        onPressed: widget.onStudy,
                        icon: const Icon(Icons.play_arrow),
                        label: const Text('Start studying'),
                      ),
                    if (queue?.canPractice == true &&
                        widget.onFreeStudy != null)
                      TextButton.icon(
                        onPressed: widget.onFreeStudy,
                        icon: const Icon(Icons.shuffle),
                        label: const Text('Free study'),
                      ),
                  ],
                ),
              ),
          ],
        );
      },
    ),
  ]);

  static const _sections = ['Reading', 'Tasks', 'Focus', 'Study', 'Journal'];
  List<String> get _order => <String>{
    ..._display.strings('todayOrder').where(_sections.contains),
    ..._sections,
  }.toList();
  DisplayPreferences get _display =>
      widget.repository.catalog.displayPreferences;

  Future<void> _customize() async {
    final order = _order;
    final hidden = _display
        .strings('todayHidden')
        .where(_sections.contains)
        .toSet();
    final save = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          scrollable: true,
          title: const Text('Customize Today'),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (i, name) in order.indexed)
                  Row(
                    children: [
                      Checkbox(
                        value: !hidden.contains(name),
                        semanticLabel: 'Show $name',
                        onChanged: (show) => update(() {
                          if (show == true) {
                            hidden.remove(name);
                          } else {
                            hidden.add(name);
                          }
                        }),
                      ),
                      Expanded(child: Text(name)),
                      IconButton(
                        tooltip: 'Move $name up',
                        icon: const Icon(Icons.arrow_upward),
                        onPressed: i == 0
                            ? null
                            : () => update(
                                () => order.insert(i - 1, order.removeAt(i)),
                              ),
                      ),
                      IconButton(
                        tooltip: 'Move $name down',
                        icon: const Icon(Icons.arrow_downward),
                        onPressed: i == order.length - 1
                            ? null
                            : () => update(
                                () => order.insert(i + 1, order.removeAt(i)),
                              ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => update(() {
                order
                  ..clear()
                  ..addAll(_sections);
                hidden.clear();
              }),
              child: const Text('Reset'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: hidden.length == order.length
                  ? null
                  : () => Navigator.pop(context, true),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (save != true || !mounted) return;
    try {
      await _display.update({
        'todayOrder': order,
        'todayHidden': hidden.toList(),
      });
      if (mounted) setState(() {});
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save Today layout.')),
        );
      }
    }
  }

  Widget _reading(List<Notebook> notes, List<Notebook> recent) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final note = recent.firstOrNull;
    final count = note == null ? 0 : _display.number('pages.${note.id}');
    final page = note == null
        ? 1
        : widget.repository.catalog.readingPositions.pageFor(
                note.id,
                count > 0 ? count : 100000,
              ) +
              1;
    final banner = Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: note != null
            ? () => widget.onOpen(note)
            : notes.isEmpty
            ? null
            : widget.onBrowse,
        child: Padding(
          padding: const EdgeInsets.all(21),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.menu_book_outlined,
                    size: 17,
                    color: colors.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Continue reading',
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: colors.primary,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              if (note != null) ...[
                FractionallySizedBox(
                  widthFactor: .74,
                  child: Text(
                    note.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.headlineSmall,
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        note.isPdf
                            ? 'Page $page${count > 0 ? " of $count" : ""}'
                            : 'Markdown',
                        style: theme.textTheme.titleSmall,
                      ),
                    ),
                    const CircleAvatar(
                      radius: 16,
                      backgroundColor: Color(0x9e201c42),
                      child: Icon(
                        Icons.north_east,
                        size: 17,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
                if (note.isPdf && count > 0)
                  FractionallySizedBox(
                    widthFactor: .52,
                    child: LinearProgressIndicator(
                      value: page / count,
                      minHeight: 5,
                    ),
                  ),
              ] else if (notes.isEmpty)
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: widget.onCreateFile,
                      icon: const Icon(Icons.add),
                      label: const Text('Create a file'),
                    ),
                    OutlinedButton.icon(
                      onPressed: widget.onImportFile,
                      icon: const Icon(Icons.file_open),
                      label: const Text('Import a file'),
                    ),
                  ],
                )
              else
                FractionallySizedBox(
                  widthFactor: .64,
                  child: Text(
                    'Open a PDF or Markdown note to start.',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    final illustrated = _display.flag('landscapes', true);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (illustrated)
          LandscapeCover(note?.id ?? '', variant: 0, child: banner)
        else
          Card(child: banner),
        for (final n in recent.skip(1).take(2))
          ListTile(
            leading: illustrated
                ? SizedBox(width: 39, height: 44, child: LandscapeCover(n.id))
                : Icon(
                    n.isPdf
                        ? Icons.picture_as_pdf_outlined
                        : Icons.article_outlined,
                  ),
            title: Text(n.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              n.isPdf
                  ? 'Page ${widget.repository.catalog.readingPositions.pageFor(n.id, 100000) + 1}'
                  : 'Markdown',
            ),
            trailing: const Icon(Icons.arrow_outward, size: 17),
            onTap: () => widget.onOpen(n),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Scaffold(
      backgroundColor: colors.surface,
      body: FutureBuilder(
        future: _data,
        builder: (context, snapshot) {
          final (tasks, notes) =
              snapshot.data ?? (<KnowledgeTask>[], <Notebook>[]);
          final now = DateTime.now();
          final today = journalDate(now);
          final byId = {for (final note in notes) note.id: note};
          final recent = [
            for (final id in widget.recentIds)
              if (byId[id] case final note?
                  when note.isPdf || (note.isMarkdown && !note.isTodoList))
                note,
          ];
          final journal = notes
              .where((note) => journalEntryDate(note) == today)
              .firstOrNull;
          final dueSection = _section('Due to-dos', Icons.checklist, [
            if (tasks.isEmpty && snapshot.hasData)
              const ListTile(title: Text('Nothing due today.')),
            for (final task in tasks.take(4)) _dueTask(task, today),
            if (tasks.isNotEmpty)
              const Divider(height: 1, indent: 16, endIndent: 16),
            ListTile(
              title: const Text('All to-dos due today'),
              trailing: const Icon(Icons.chevron_right),
              onTap: widget.onTasks,
            ),
          ], count: tasks.isEmpty ? null : tasks.length);
          final readingSection = snapshot.hasData
              ? _reading(notes, recent)
              : _section('Continue reading', Icons.bookmark_outline, const []);
          final studySection = _studySection();
          final journalSection =
              _section('Journal', Icons.calendar_today_outlined, [
                if (journal != null)
                  ListTile(
                    title: const Text('Open today’s journal'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => widget.onOpen(journal),
                  ),
                ListTile(
                  title: Text(
                    journal != null
                        ? 'Add another entry'
                        : 'Add an entry for today',
                  ),
                  trailing: const Icon(Icons.add),
                  onTap: () => widget.onJournal(addEntry: true),
                ),
              ]);
          return Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1120),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final inset = constraints.maxWidth >= 820 ? 32.0 : 16.0;
                  final wide =
                      constraints.maxWidth >= 900 &&
                      MediaQuery.textScalerOf(context).scale(16) <= 24;
                  const gap = SizedBox(height: 18, width: 24);
                  final focus = tasks
                      .where((task) => task.todo != null)
                      .firstOrNull;
                  final sections = <String, Widget>{
                    'Reading': readingSection,
                    'Tasks': dueSection,
                    'Focus': _section('Focus time', Icons.timer_outlined, [
                      if (focus != null)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Next · ${focus.text}',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 10),
                              ?_timer(focus, focus: true),
                            ],
                          ),
                        )
                      else
                        ListTile(
                          title: const Text('Choose a task to focus on'),
                          trailing: const Icon(Icons.arrow_forward),
                          onTap: widget.onTasks,
                        ),
                    ]),
                    'Study': studySection,
                    'Journal': journalSection,
                  };
                  final shown = _order
                      .where(
                        (n) => !_display.strings('todayHidden').contains(n),
                      )
                      .toList();
                  List<Widget> cards(Iterable<String> names) => [
                    for (final n in names) ...[
                      KeyedSubtree(
                        key: ValueKey('today-$n'),
                        child: sections[n]!,
                      ),
                      gap,
                    ],
                  ];
                  final custom = !listEquals(_order, _sections);
                  final left = custom
                      ? shown.indexed.where((e) => e.$1.isEven).map((e) => e.$2)
                      : shown.where((n) => n == 'Reading' || n == 'Tasks');
                  final right = shown.where((n) => !left.contains(n));
                  return SingleChildScrollView(
                    key: const PageStorageKey('workspace-today'),
                    padding: EdgeInsets.fromLTRB(inset, 24, inset, 24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Semantics(
                                header: true,
                                child: Text(
                                  'Today',
                                  style: theme.textTheme.headlineMedium,
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: 'Customize Today',
                              onPressed: _customize,
                              icon: const Icon(Icons.tune),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          MaterialLocalizations.of(context).formatFullDate(now),
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 20),
                        BusyProgress(
                          busy:
                              snapshot.connectionState != ConnectionState.done,
                        ),
                        if (snapshot.hasError)
                          ListTile(
                            title: const Text('Could not load Today'),
                            trailing: TextButton(
                              onPressed: () => setState(_reload),
                              child: const Text('Retry'),
                            ),
                          ),
                        if (wide && left.isNotEmpty && right.isNotEmpty)
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                flex: 6,
                                child: Column(children: cards(left)),
                              ),
                              gap,
                              Expanded(
                                flex: 5,
                                child: Column(children: cards(right)),
                              ),
                            ],
                          )
                        else
                          ...cards(shown),
                      ],
                    ),
                  );
                },
              ),
            ),
          );
        },
      ),
    );
  }
}
