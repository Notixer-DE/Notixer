import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../data/flashcard_deck.dart';
import '../data/flashcard_study.dart';
import '../data/learning.dart';
import '../data/keyboard_shortcuts.dart';
import '../data/markdown_document.dart';
import '../data/notebook.dart';
import '../data/tapes.dart';
import 'editor.dart';
import 'document_tab.dart';
import 'busy_progress.dart';
import 'workspace_chrome.dart';
import 'flashcard_review_dialog.dart';

sealed class StudyItem {
  const StudyItem(this.note);
  final Notebook note;
  String get itemId;
  DateTime? get dueAt;
  bool get isRetry;
}

class StudyTask extends StudyItem {
  const StudyTask(super.note, this.target, this.schedule);
  final TapeTarget target;
  final ReviewSchedule? schedule;
  @override
  String get itemId => target.id;
  @override
  DateTime? get dueAt => schedule?.due;
  @override
  bool get isRetry => schedule?.isRetry ?? false;
}

class _CardStudyItem extends StudyItem {
  const _CardStudyItem(super.note, this.card, this.schedule);
  final Flashcard card;
  final FlashcardStudy schedule;
  @override
  String get itemId => card.id;
  @override
  DateTime? get dueAt => schedule.due(itemId);
  @override
  bool get isRetry => schedule.isRetry(itemId);
}

class _IndexedDeck {
  _IndexedDeck(this.note, this.deck)
    : schedule = FlashcardStudy(deck.reviews, profile: deck.profile),
      cards = [for (final item in deck.notes) ...item.cards];

  final Notebook note;
  final FlashcardDeck deck;
  final FlashcardStudy schedule;
  final List<Flashcard> cards;
  ({
    DateTime checkedAt,
    (DateTime, DateTime) studyDay,
    DateTime? nextReview,
    List<Flashcard> due,
  })?
  _ready;

  Iterable<Flashcard> due(DateTime now) {
    final day = schedule.studyDay(now);
    final cached = _ready;
    if (cached != null &&
        !now.isBefore(cached.checkedAt) &&
        cached.studyDay == day &&
        (cached.nextReview?.isAfter(now) ?? true)) {
      return cached.due;
    }
    final queued = schedule.dueCards(cards.map((card) => card.id), now).toSet();
    final due = <Flashcard>[];
    DateTime? next;
    for (final card in cards) {
      if (queued.contains(card.id)) due.add(card);
      final time = schedule.due(card.id);
      if (time != null &&
          time.isAfter(now) &&
          (next == null || time.isBefore(next))) {
        next = time;
      }
    }
    _ready = (checkedAt: now, studyDay: day, nextReview: next, due: due);
    return due;
  }
}

Future<_IndexedDeck> _loadStudyDeck(Notebook note, Uint8List bytes) =>
    Isolate.run(
      () => _IndexedDeck(
        note,
        FlashcardDeck.fromDocument(MarkdownDocument.decode(bytes)),
      ),
      debugName: 'noter:load-study-deck',
    );

Future<_IndexedDeck> _indexStudyDeck(Notebook note, FlashcardDeck deck) =>
    Isolate.run(
      () => _IndexedDeck(note, deck),
      debugName: 'noter:index-study-deck',
    );

Future<StudyQueueIndex> indexStudyQueue(
  NotebookRepository repository, {
  Future<List<Notebook>>? listing,
  bool Function()? cancelled,
}) async {
  final index = StudyQueueIndex();
  await index._refresh(repository, listing: listing, cancelled: cancelled);
  return index;
}

class StudyQueueIndex {
  final _documents = <String, (Notebook, List<TapeTarget>)>{};
  final _decks = <String, _IndexedDeck>{};
  final _errors = <String>[];
  int get _total =>
      _documents.values.fold(0, (sum, entry) => sum + entry.$2.length) +
      _decks.values.fold(0, (sum, entry) => sum + entry.cards.length);

  Iterable<FlashcardPracticeItem> get _practiceCards sync* {
    for (final deck in _decks.values) {
      for (final card in deck.cards) {
        if (!deck.schedule.isPaused(card.id)) {
          yield (card: card, assets: deck.deck.assets);
        }
      }
    }
  }

  ({int due, bool incomplete, bool canPractice}) summary(DateTime now) => (
    due: _pending(now).length,
    incomplete: _errors.isNotEmpty,
    canPractice: _practiceCards.isNotEmpty,
  );

  Future<void> _refresh(
    NotebookRepository repository, {
    Future<List<Notebook>>? listing,
    bool Function()? cancelled,
  }) async {
    final previous = Map.of(_documents);
    final previousDecks = Map.of(_decks);
    _documents.clear();
    _decks.clear();
    _errors.clear();
    try {
      final notes = await (listing ?? repository.list());
      for (final note in notes) {
        if (!note.isPdf && !note.isFlashcardDeck) continue;
        if (cancelled?.call() == true) return;
        try {
          if (note.isFlashcardDeck) {
            final cached = previousDecks[note.id];
            if (cached != null && cached.note.modified == note.modified) {
              _decks[note.id] = cached;
            } else {
              final bytes = await repository.load(note.id);
              final deck = await _loadStudyDeck(note, bytes);
              if (cancelled?.call() == true) return;
              _decks[note.id] = deck;
            }
            continue;
          }
          final cached = previous[note.id];
          if (cached != null && cached.$1.modified == note.modified) {
            _documents[note.id] = (note, cached.$2);
            continue;
          }
          // Keep only targets after scanning each PDF off the UI thread.
          final bytes = await repository.load(note.id);
          if (cancelled?.call() == true) return;
          final targets = await scanTapes(bytes);
          if (cancelled?.call() == true) return;
          _documents[note.id] = (note, targets);
        } catch (e) {
          _errors.add('“${note.title}” could not be checked: $e');
        }
      }
    } catch (e) {
      _errors.add('Could not load tasks: $e');
    }
  }

  Iterable<StudyItem> _pending(DateTime now) sync* {
    for (final (note, targets) in _documents.values) {
      for (final target in targets) {
        final schedule = note.learning.schedule(target.id);
        if (schedule == null || schedule.isDue(now)) {
          yield StudyTask(note, target, schedule);
        }
      }
    }
    for (final entry in _decks.values) {
      for (final card in entry.due(now)) {
        yield _CardStudyItem(entry.note, card, entry.schedule);
      }
    }
  }

  List<StudyItem> _due(DateTime now) => _pending(now).toList()
    ..sort((a, b) {
      if (a.isRetry != b.isRetry) return a.isRetry ? -1 : 1;
      final first = a.dueAt, second = b.dueAt;
      if (first == null && second != null) return 1;
      if (first != null && second == null) return -1;
      if (first != null && second != null) {
        final order = first.compareTo(second);
        if (order != 0) return order;
      }
      final note = a.note.id.compareTo(b.note.id);
      if (note != 0) return note;
      if (a is StudyTask && b is StudyTask) {
        final page = a.target.page.compareTo(b.target.page);
        return page != 0 ? page : a.target.index.compareTo(b.target.index);
      }
      return a.itemId.compareTo(b.itemId);
    });
}

class StudyPage extends StatefulWidget {
  const StudyPage({
    super.key,
    required this.repository,
    this.clock,
    this.shortcuts,
    this.startImmediately = false,
    this.startFreeStudy = false,
    this.workspaceSessions,
    this.embedded = false,
    this.current = true,
    this.revision = 0,
    this.onReviewsChanged,
  });
  final NotebookRepository repository;
  final DateTime Function()? clock;
  final KeyboardShortcuts? shortcuts;
  final bool startImmediately;
  final bool startFreeStudy;
  final WorkspacePdfSessions? workspaceSessions;
  final bool embedded, current;
  final int revision;
  final VoidCallback? onReviewsChanged;
  @override
  State<StudyPage> createState() => _StudyPageState();
}

class _StudyPageState extends State<StudyPage> {
  final _index = StudyQueueIndex();
  List<StudyItem> _tasks = [];
  List<String> _errors = [];
  bool _loading = false, _opening = false;
  bool _ratingCard = false;
  (String, FlashcardReview)? _lastCardRating;
  int _total = 0;
  Timer? _timer;
  DateTime get _now => (widget.clock ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    unawaited(
      _load().then((_) async {
        if (!mounted) return;
        if (widget.startFreeStudy && _index._practiceCards.isNotEmpty) {
          await _freeStudy();
        } else if (widget.startImmediately && _tasks.isNotEmpty) {
          await _open(_tasks.first);
        }
      }),
    );
    _timer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted &&
          widget.current &&
          !_opening &&
          !_loading &&
          ModalRoute.of(context)?.isCurrent == true) {
        unawaited(_load(quiet: true));
      }
    });
  }

  @override
  void didUpdateWidget(StudyPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.current &&
        !_opening &&
        (!oldWidget.current || widget.revision != oldWidget.revision)) {
      unawaited(_load(quiet: true));
    }
  }

  Future<void> _load({bool quiet = false}) async {
    if (_loading) return;
    if (quiet) {
      _loading = true;
    } else {
      setState(() => _loading = true);
    }
    await _index._refresh(widget.repository, cancelled: () => !mounted);
    if (!mounted) return;
    setState(() {
      _tasks = _index._due(_now);
      _errors = List.of(_index._errors);
      _total = _index._total;
      _loading = false;
    });
  }

  Future<void> _open(StudyItem task) async {
    if (_opening || _loading) return;
    setState(() => _opening = true);
    var reviewed = 0;
    try {
      final repeats = <(String, String), (_CardStudyItem, FlashcardReview)>{};
      StudyItem? nextItem() =>
          _tasks.firstOrNull ?? repeats.values.firstOrNull?.$1;
      StudyItem? next = task;
      while (mounted) {
        final current = next;
        if (current == null) break;
        next = null;
        if (current is _CardStudyItem) {
          final key = (current.note.id, current.itemId);
          final repeat = repeats.remove(key)?.$2;
          final result = await _openCard(current, reviewed, repeat: repeat);
          if (!mounted || result == null) break;
          if (result.event case final event?) {
            reviewed++;
            if (_index._decks[current.note.id]!.schedule.canRepeatInSession(
              event,
            )) {
              repeats[key] = (current, event);
            }
          }
          setState(() => _tasks = _index._due(_now));
          next = nextItem();
          continue;
        }
        final cover = current as StudyTask;
        final note = (await widget.repository.list())
            .where((n) => n.id == current.note.id)
            .firstOrNull;
        if (note == null) {
          throw StateError('The note was removed.');
        }
        final bytes = await widget.repository.load(note.id);
        if (!mounted) return;
        final cached = _index._documents[note.id];
        final targets = cached != null && cached.$1.modified == note.modified
            ? cached.$2
            : await scanTapes(bytes);
        _index._documents[note.id] = (note, targets);
        final target = targets
            .where((t) => t.id == cover.target.id)
            .firstOrNull;
        if (target == null) {
          throw StateError('The study cover was removed.');
        }
        final schedule = note.learning.schedule(target.id);
        if (schedule != null && !schedule.isDue(_now)) {
          if (!mounted) return;
          setState(() => _tasks = _index._due(_now));
          next = nextItem();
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
                _index._documents[saved.id] = (saved, session.tapes);
                setState(() {
                  _tasks = _index._due(_now);
                  _total = _index._total;
                });
                final upcoming = nextItem();
                if (upcoming is StudyTask && upcoming.note.id == saved.id) {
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
        if (mounted && reviewed > 0) widget.onReviewsChanged?.call();
      }
    }
  }

  // A null result ends the session. A result without an event skips a stale card.
  Future<({FlashcardReview? event})?> _openCard(
    _CardStudyItem entry,
    int reviewed, {
    FlashcardReview? repeat,
  }) async {
    final repository = widget.repository;
    if (repository is! LocalNotebookRepository) {
      throw StateError('Flashcard review needs a local library.');
    }
    final note = (await repository.list())
        .where((note) => note.id == entry.note.id && note.isFlashcardDeck)
        .firstOrNull;
    if (note == null) {
      _index._decks.remove(entry.note.id);
      return (event: null);
    }
    final bytes = await repository.load(note.id);
    final current = await _loadStudyDeck(note, bytes);
    final deck = current.deck;
    _index._decks[note.id] = current;
    final due = current
        .due(_now)
        .where((card) => card.id == entry.itemId)
        .firstOrNull;
    final card =
        due ??
        (repeat != null && current.schedule.canRepeatInSession(repeat)
            ? current.cards.where((card) => card.id == entry.itemId).firstOrNull
            : null);
    if (card == null) return (event: null);
    if (!mounted) return null;
    setState(() => _ratingCard = true);
    final rating =
        await showFlashcardReview(
          context,
          card: card,
          schedule: current.schedule,
          at: _now.toUtc(),
          progress: due == null
              ? 'Repeat card'
              : 'Review ${reviewed + 1} of ${reviewed + _tasks.length}',
          assets: deck.assets,
        ).whenComplete(() {
          if (mounted) setState(() => _ratingCard = false);
        });
    if (rating == null || !mounted) return null;
    final review = FlashcardReview(
      LocalNotebookRepository.newId(),
      card.id,
      _now.toUtc(),
      rating,
      profile: deck.profile,
    );
    await _saveCardEvent(repository, note, bytes, deck, review);
    _lastCardRating = (note.id, review);
    return (event: review);
  }

  Future<void> _freeStudy() async {
    if (_opening || _loading) return;
    setState(() {
      _opening = true;
      _ratingCard = true;
    });
    try {
      await practiceFlashcards(context, _index._practiceCards);
    } finally {
      if (mounted) {
        setState(() {
          _opening = false;
          _ratingCard = false;
        });
      }
    }
  }

  Future<void> _saveCardEvent(
    LocalNotebookRepository repository,
    Notebook note,
    Uint8List bytes,
    FlashcardDeck deck,
    FlashcardReview review,
  ) async {
    final updated = deck.withReviews([...deck.reviews, review]);
    final saved = await repository.saveFlashcardDeck(
      note,
      await encodeMarkdownAsync(await buildFlashcardDocument(updated)),
      previous: bytes,
    );
    _index._decks[note.id] = await _indexStudyDeck(saved, updated);
  }

  Future<void> _undoCardRating() async {
    final last = _lastCardRating;
    final repository = widget.repository;
    if (_opening ||
        _loading ||
        last == null ||
        repository is! LocalNotebookRepository) {
      return;
    }
    final (noteId, review) = last;
    setState(() => _opening = true);
    try {
      final note = (await repository.list())
          .where((note) => note.id == noteId && note.isFlashcardDeck)
          .firstOrNull;
      if (note == null) {
        _lastCardRating = null;
        throw StateError('The deck was removed.');
      }
      final bytes = await repository.load(noteId);
      final (_, deck) = await decodeFlashcardDeck(bytes);
      if (deck.reviews.any((event) => event.id == review.id) &&
          !deck.reviews.any((event) => event.undoes == review.id)) {
        await _saveCardEvent(
          repository,
          note,
          bytes,
          deck,
          FlashcardReview.undo(
            LocalNotebookRepository.newId(),
            _now.toUtc(),
            review,
          ),
        );
        if (mounted) widget.onReviewsChanged?.call();
      }
      _lastCardRating = null;
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not undo the card rating: $error')),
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

  List<Widget> get _reviewActions => [
    if (_lastCardRating != null)
      IconButton(
        tooltip: 'Undo last card rating',
        onPressed: _loading || _opening ? null : _undoCardRating,
        icon: const Icon(Icons.undo),
      ),
    IconButton(
      tooltip: 'Reload reviews',
      onPressed: _loading || _opening ? null : _load,
      icon: const Icon(Icons.refresh),
    ),
  ];

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: widget.embedded
        ? null
        : AppBar(title: const Text('Study today'), actions: _reviewActions),
    body: SafeArea(
      child: Column(
        children: [
          BusyProgress(busy: _loading || (_opening && !_ratingCard)),
          Card(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            margin: const EdgeInsets.all(12),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  const WorkspaceBadge(Icons.school_outlined, 1),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      '${_tasks.length} ${_tasks.length == 1 ? 'review' : 'reviews'} due · $_total ${_total == 1 ? 'item' : 'items'}\n'
                      'Reveal and rate answers from cards and PDF study covers.',
                    ),
                  ),
                ],
              ),
            ),
          ),
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              if (widget.embedded && _tasks.isNotEmpty)
                FilledButton.icon(
                  onPressed: _loading || _opening
                      ? null
                      : () => _open(_tasks.first),
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('Start studying'),
                ),
              if (_index._practiceCards.isNotEmpty)
                OutlinedButton.icon(
                  onPressed: _loading || _opening ? null : _freeStudy,
                  icon: const Icon(Icons.shuffle),
                  label: const Text('Free study'),
                ),
              if (widget.embedded) ..._reviewActions,
            ],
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
                      'Add flashcards or draw study covers to start reviewing.',
                    ),
                  );
                }
                final task = _tasks[taskIndex];
                if (task is _CardStudyItem) {
                  return ListTile(
                    key: ValueKey('${task.note.id}:${task.itemId}'),
                    leading: const WorkspaceBadge(Icons.style_outlined, 0),
                    title: Text(
                      task.card.prompt.isEmpty
                          ? 'Media card'
                          : task.card.prompt,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      '${task.note.title} · ${task.dueAt == null ? 'New' : 'Due'}',
                    ),
                    onTap: _loading || _opening ? null : () => _open(task),
                  );
                }
                final cover = task as StudyTask;
                return ListTile(
                  key: ValueKey('${cover.note.id}:${cover.target.id}'),
                  leading: const Icon(Icons.school_outlined),
                  title: Text(
                    '${cover.note.title} · Page ${cover.target.page + 1}',
                  ),
                  subtitle: Text(
                    'Cover ${cover.target.index + 1} · '
                    '${cover.schedule == null
                        ? "New"
                        : cover.schedule!.concurrent
                        ? "Concurrent ratings · due"
                        : "${cover.schedule!.count} ${cover.schedule!.count == 1 ? 'rating' : 'ratings'} · due"}',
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
