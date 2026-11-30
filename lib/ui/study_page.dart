import 'dart:async';
import 'package:flutter/material.dart';
import '../data/learning.dart';
import '../data/keyboard_shortcuts.dart';
import '../data/notebook.dart';
import '../data/tapes.dart';
import 'editor.dart';
import 'document_tab.dart';
import 'busy_progress.dart';

class StudyTask {
  const StudyTask(this.note, this.target, this.schedule);
  final Notebook note;
  final TapeTarget target;
  final ReviewSchedule? schedule;
}

Future<(List<StudyTask>, List<String>, int)> loadStudyQueue(
  NotebookRepository repository,
  DateTime clock, {
  Future<List<Notebook>>? listing,
  bool Function()? cancelled,
}) async {
  final index = _StudyIndex();
  await index.refresh(repository, listing: listing, cancelled: cancelled);
  return (index.due(clock), index.errors, index.total);
}

class _StudyIndex {
  final documents = <String, (Notebook, List<TapeTarget>)>{};
  final errors = <String>[];
  int get total =>
      documents.values.fold(0, (sum, entry) => sum + entry.$2.length);

  Future<void> refresh(
    NotebookRepository repository, {
    Future<List<Notebook>>? listing,
    bool Function()? cancelled,
  }) async {
    final previous = Map.of(documents);
    documents.clear();
    errors.clear();
    try {
      final notes = await (listing ?? repository.list());
      for (final note in notes) {
        if (!note.isPdf) continue;
        if (cancelled?.call() == true) return;
        try {
          final cached = previous[note.id];
          if (cached != null && cached.$1.modified == note.modified) {
            documents[note.id] = (note, cached.$2);
            continue;
          }
          // Keep only targets after scanning each PDF off the UI thread.
          final bytes = await repository.load(note.id);
          if (cancelled?.call() == true) return;
          final targets = await scanTapes(bytes);
          if (cancelled?.call() == true) return;
          documents[note.id] = (note, targets);
        } catch (e) {
          errors.add('“${note.title}” could not be checked: $e');
        }
      }
    } catch (e) {
      errors.add('Could not load tasks: $e');
    }
  }

  List<StudyTask> due(DateTime now) {
    final tasks = <StudyTask>[];
    for (final (note, targets) in documents.values) {
      for (final target in targets) {
        final schedule = note.learning.schedule(target.id);
        if (schedule == null || schedule.isDue(now)) {
          tasks.add(StudyTask(note, target, schedule));
        }
      }
    }
    return tasks..sort((a, b) {
      final order = ReviewSchedule.compareDue(a.schedule, b.schedule);
      if (order != 0) return order;
      final note = a.note.id.compareTo(b.note.id);
      if (note != 0) return note;
      final page = a.target.page.compareTo(b.target.page);
      return page != 0 ? page : a.target.index.compareTo(b.target.index);
    });
  }
}

class StudyPage extends StatefulWidget {
  const StudyPage({
    super.key,
    required this.repository,
    this.clock,
    this.shortcuts,
    this.startImmediately = false,
    this.workspaceSessions,
  });
  final NotebookRepository repository;
  final DateTime Function()? clock;
  final KeyboardShortcuts? shortcuts;
  final bool startImmediately;
  final WorkspacePdfSessions? workspaceSessions;
  @override
  State<StudyPage> createState() => _StudyPageState();
}

class _StudyPageState extends State<StudyPage> {
  final _index = _StudyIndex();
  List<StudyTask> _tasks = [];
  List<String> _errors = [];
  bool _loading = false, _opening = false;
  int _total = 0;
  Timer? _timer;
  DateTime get _now => (widget.clock ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    unawaited(
      _load().then((_) async {
        if (mounted && widget.startImmediately && _tasks.isNotEmpty) {
          await _open(_tasks.first);
        }
      }),
    );
    _timer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted &&
          !_opening &&
          !_loading &&
          ModalRoute.of(context)?.isCurrent == true) {
        unawaited(_load(quiet: true));
      }
    });
  }

  Future<void> _load({bool quiet = false}) async {
    if (_loading) return;
    if (quiet) {
      _loading = true;
    } else {
      setState(() => _loading = true);
    }
    await _index.refresh(widget.repository, cancelled: () => !mounted);
    if (!mounted) return;
    setState(() {
      _tasks = _index.due(_now);
      _errors = List.of(_index.errors);
      _total = _index.total;
      _loading = false;
    });
  }

  Future<void> _open(StudyTask task) async {
    if (_opening || _loading) return;
    setState(() => _opening = true);
    try {
      StudyTask? next = task;
      var reviewed = 0;
      while (mounted) {
        final current = next;
        if (current == null) break;
        next = null;
        final note = (await widget.repository.list())
            .where((n) => n.id == current.note.id)
            .firstOrNull;
        if (note == null) {
          throw StateError('The note was removed.');
        }
        final bytes = await widget.repository.load(note.id);
        if (!mounted) return;
        final cached = _index.documents[note.id];
        final targets = cached != null && cached.$1.modified == note.modified
            ? cached.$2
            : await scanTapes(bytes);
        _index.documents[note.id] = (note, targets);
        final target = targets
            .where((t) => t.id == current.target.id)
            .firstOrNull;
        if (target == null) {
          throw StateError('The study cover was removed.');
        }
        final schedule = note.learning.schedule(target.id);
        if (schedule != null && !schedule.isDue(_now)) {
          if (!mounted) return;
          setState(() => _tasks = _index.due(_now));
          next = _tasks.firstOrNull;
          continue;
        }
        if (!mounted) return;
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => EditorPage(
              note: note,
              bytes: bytes,
              repository: widget.repository,
              shortcuts: widget.shortcuts,
              workspaceSessions: widget.workspaceSessions,
              initialPage: target.page,
              initialTapeId: target.id,
              reviewClock: widget.clock,
              reviewProgress:
                  'Review ${reviewed + 1} of ${reviewed + _tasks.length}',
              onReviewRated: (session) {
                if (!mounted) return null;
                reviewed++;
                final saved = session.note;
                _index.documents[saved.id] = (saved, session.tapes);
                setState(() {
                  _tasks = _index.due(_now);
                  _total = _index.total;
                });
                final upcoming = _tasks.firstOrNull;
                if (upcoming != null && upcoming.note.id == saved.id) {
                  return (
                    tapeId: upcoming.target.id,
                    progress:
                        'Review ${reviewed + 1} of ${reviewed + _tasks.length}',
                  );
                }
                next = upcoming;
                return null;
              },
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not open the review: $e')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _opening = false);
        await _load();
      }
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Study today'),
      actions: [
        IconButton(
          tooltip: 'Reload reviews',
          onPressed: _loading || _opening ? null : _load,
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: SafeArea(
      child: Column(
        children: [
          BusyProgress(busy: _loading || _opening),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              '${_tasks.length} ${_tasks.length == 1 ? 'review' : 'reviews'} due · $_total ${_total == 1 ? 'cover' : 'covers'}\n'
              'New covers are due immediately. Reveal and rate the answer in the original document.',
            ),
          ),
          Expanded(
            child: ListView.builder(
              itemCount:
                  _errors.length +
                  _tasks.length +
                  (!_loading && _tasks.isEmpty ? 1 : 0),
              itemBuilder: (context, index) {
                if (index < _errors.length) {
                  return ListTile(
                    leading: const Icon(Icons.error_outline),
                    title: Text(_errors[index]),
                  );
                }
                final taskIndex = index - _errors.length;
                if (taskIndex >= _tasks.length) {
                  return ListTile(
                    title: Text(
                      _errors.isEmpty
                          ? 'All done for now.'
                          : 'No reviews due in readable notes.',
                    ),
                    subtitle: const Text(
                      'Draw study covers in the editor to add reviews.',
                    ),
                  );
                }
                final task = _tasks[taskIndex];
                return ListTile(
                  key: ValueKey('${task.note.id}:${task.target.id}'),
                  leading: const Icon(Icons.school_outlined),
                  title: Text(
                    '${task.note.title} · Page ${task.target.page + 1}',
                  ),
                  subtitle: Text(
                    'Cover ${task.target.index + 1} · '
                    '${task.schedule == null
                        ? "New"
                        : task.schedule!.concurrent
                        ? "Concurrent ratings · due"
                        : "${task.schedule!.count} ${task.schedule!.count == 1 ? 'rating' : 'ratings'} · due"}',
                  ),
                  onTap: _loading || _opening ? null : () => _open(task),
                );
              },
            ),
          ),
        ],
      ),
    ),
  );
}
