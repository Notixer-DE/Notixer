import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../data/anki_archive.dart';
import '../data/anki_export.dart';
import '../data/anki_import.dart';
import '../data/file_gateway.dart';
import '../data/flashcard_deck.dart';
import '../data/flashcard_profile.dart';
import '../data/flashcard_study.dart';
import '../data/flashcard_table.dart';
import '../data/keyboard_shortcuts.dart';
import '../data/markdown_session.dart';
import '../data/notebook.dart';
import 'document_tab.dart';
import 'flashcard_capture_dialog.dart';
import 'flashcard_profile_dialog.dart';
import 'flashcard_review_dialog.dart';
import 'workspace_chrome.dart';

class FlashcardDeckPage extends StatefulWidget {
  const FlashcardDeckPage({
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
  State<FlashcardDeckPage> createState() => _FlashcardDeckPageState();
}

class _FlashcardDeckPageState extends State<FlashcardDeckPage> {
  MarkdownSession? _session;
  FlashcardDeck? _deck;
  FlashcardDeck? _scheduledDeck;
  FlashcardStudy? _studySchedule;
  Future<bool>? _pendingEdit;
  late Uint8List _storedBytes = widget.bytes;
  FlashcardNote? _selected;
  late String _anchor = widget.initialAnchor;
  String _query = '';
  String? _error;
  bool _busy = false;

  FlashcardStudy _scheduleFor(FlashcardDeck deck) {
    if (!identical(_scheduledDeck, deck)) {
      _scheduledDeck = deck;
      _studySchedule = FlashcardStudy(deck.reviews, profile: deck.profile);
    }
    return _studySchedule!;
  }

  @override
  void initState() {
    super.initState();
    _load();
    final tab = widget.tabController;
    tab?.attach(
      this,
      save: _saveBeforeClose,
      anchor: (anchor) async {
        _anchor = anchor;
        if (_deck case final deck?) {
          if (_noteAtAnchor(deck) case final note?) {
            setState(() => _selected = note);
          }
        }
      },
    );
    tab?.commandFor = (action) => switch (action) {
      AppShortcut.save => () async {
        await _saveBeforeClose();
      },
      _ => null,
    };
    tab?.refreshMetadata = _refreshDeck;
  }

  Future<bool> _saveBeforeClose() async {
    final pending = _pendingEdit;
    if (pending != null) return pending;
    return await _session?.save() ?? true;
  }

  Future<void> _load() async {
    try {
      final (document, deck) = await decodeFlashcardDeck(widget.bytes);
      if (!mounted) return;
      final session = MarkdownSession(
        widget.note,
        document,
        widget.repository,
        persist: (note, bytes) async {
          final saved = await widget.repository.saveFlashcardDeck(
            note,
            bytes,
            previous: _storedBytes,
          );
          _storedBytes = bytes;
          return saved;
        },
      )..addListener(_sessionChanged);
      setState(() {
        _deck = deck;
        _session = session;
        _selected = _noteAtAnchor(deck);
      });
    } catch (error) {
      if (mounted) {
        setState(() => _error = 'Could not open this flashcard deck.');
      }
    }
  }

  Future<void> _refreshDeck() async {
    final session = _session;
    if (session == null || session.dirty || _busy) return;
    try {
      final note = (await widget.repository.list())
          .where((note) => note.id == session.note.id && note.isFlashcardDeck)
          .firstOrNull;
      if (note == null) throw StateError('The deck was removed.');
      final bytes = await widget.repository.load(note.id);
      final (document, deck) = await decodeFlashcardDeck(bytes);
      if (!mounted || session.dirty || _busy) return;
      final selected = _selected?.id;
      setState(() {
        session.note = note;
        session.document = document;
        _storedBytes = bytes;
        _deck = deck;
        _selected = deck.notes.where((item) => item.id == selected).firstOrNull;
        _error = null;
      });
      _sessionChanged();
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Could not reload this flashcard deck.');
      }
    }
  }

  FlashcardNote? _noteAtAnchor(FlashcardDeck deck) =>
      _anchor.startsWith('card=')
      ? deck.notes.where((item) => item.id == _anchor.substring(5)).firstOrNull
      : null;

  void _sessionChanged() {
    final session = _session;
    if (session != null) {
      widget.tabController?.update(session.note.title, session.dirty);
    }
  }

  @override
  void dispose() {
    widget.tabController?.detach(this);
    _session?.dispose();
    super.dispose();
  }

  Future<bool> _save(
    Iterable<FlashcardNote> notes, {
    Iterable<FlashcardReview>? reviews,
    Map<String, Uint8List>? assets,
    FlashcardProfile? profile,
  }) {
    final session = _session;
    if (_busy || session == null) return Future.value(false);
    return _pendingEdit = _persistEdit(
      session,
      notes,
      reviews: reviews,
      assets: assets,
      profile: profile,
    ).whenComplete(() => _pendingEdit = null);
  }

  Future<bool> _persistEdit(
    MarkdownSession session,
    Iterable<FlashcardNote> notes, {
    Iterable<FlashcardReview>? reviews,
    Map<String, Uint8List>? assets,
    FlashcardProfile? profile,
  }) async {
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      final current = _deck!;
      final updated =
          identical(notes, current.notes) &&
              reviews != null &&
              assets == null &&
              profile == null
          ? current.withReviews(reviews)
          : FlashcardDeck(
              notes,
              reviews: reviews ?? current.reviews,
              assets: assets ?? current.assets,
              profile: profile ?? current.profile,
            );
      final document = await buildFlashcardDocument(updated);
      if (!mounted) return false;
      if (!await session.saveDocument(document)) {
        if (mounted) setState(() => _error = session.error);
        return false;
      }
      if (!mounted) return false;
      setState(() {
        _deck = updated;
        if (_selected != null) {
          _selected = updated.notes
              .where((note) => note.id == _selected!.id)
              .firstOrNull;
        }
      });
      return true;
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _edit([FlashcardNote? note]) async {
    if (_busy || _deck == null) return;
    final edited = await showDialog<FlashcardNote>(
      context: context,
      builder: (_) => _CardDialog(note),
    );
    if (!mounted || edited == null) return;
    final contents = _deck!.notes;
    if (await _save([
          for (final item in contents) item.id == edited.id ? edited : item,
          if (note == null) edited,
        ]) &&
        mounted) {
      setState(() => _selected = edited);
    }
  }

  Future<void> _delete(FlashcardNote note) async {
    final sequence = _deck!.notes;
    final previousAssets = _deck!.assets;
    final index = sequence.indexOf(note);
    if (!await _save(sequence.where((entry) => entry.id != note.id)) ||
        !mounted) {
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('Learning item deleted.'),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () async {
            final current = _deck!.notes.toList();
            current.insert(index.clamp(0, current.length), note);
            await _save(current, assets: {..._deck!.assets, ...previousAssets});
          },
        ),
      ),
    );
  }

  Future<void> _study() async {
    final deck = _deck;
    if (_busy || deck == null) return;
    final schedule = _scheduleFor(deck);
    final started = DateTime.now().toUtc();
    final cards = {
      for (final item in deck.notes)
        for (final card in item.cards) card.id: card,
    };
    final ready = [
      for (final id in schedule.dueCards(cards.keys, started)) cards[id]!,
    ];
    if (ready.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('No cards are due.')));
      return;
    }
    FlashcardReview? lastRating;
    final repeats = <Flashcard, FlashcardReview>{};
    var index = 0;
    while (index < ready.length || repeats.isNotEmpty) {
      if (!mounted) return;
      final deck = _deck!;
      final schedule = _scheduleFor(deck);
      final repeating = index == ready.length;
      final card = repeating ? repeats.keys.first : ready[index++];
      final earlierRating = repeats.remove(card);
      if (repeating && !schedule.canRepeatInSession(earlierRating!)) {
        continue;
      }
      final rating = await showFlashcardReview(
        context,
        card: card,
        schedule: schedule,
        at: DateTime.now().toUtc(),
        progress: repeating ? 'Repeat card' : 'Card $index of ${ready.length}',
        assets: deck.assets,
      );
      if (!mounted) return;
      if (rating == null) break;
      final current = _deck!;
      final review = FlashcardReview(
        LocalNotebookRepository.newId(),
        card.id,
        DateTime.now().toUtc(),
        rating,
        profile: current.profile,
      );
      if (!await _save(current.notes, reviews: [...current.reviews, review])) {
        return;
      }
      lastRating = review;
      if (_scheduleFor(_deck!).canRepeatInSession(review)) {
        repeats[card] = review;
      }
    }
    if (!mounted) return;
    if (lastRating case final review?) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Study progress saved.'),
          action: SnackBarAction(
            label: 'Undo last rating',
            onPressed: () async {
              final current = _deck!;
              final undo = FlashcardReview.undo(
                LocalNotebookRepository.newId(),
                DateTime.now().toUtc(),
                review,
              );
              await _save(current.notes, reviews: [...current.reviews, undo]);
            },
          ),
        ),
      );
    }
  }

  Future<void> _freeStudy() async {
    final deck = _deck;
    if (_busy || deck == null) return;
    final schedule = _scheduleFor(deck);
    await practiceFlashcards(context, [
      for (final note in deck.notes)
        for (final card in note.cards)
          if (!schedule.isPaused(card.id)) (card: card, assets: deck.assets),
    ]);
  }

  Future<void> _learningProfile() async {
    final deck = _deck;
    if (deck == null || _busy) return;
    final chosen = await showFlashcardProfile(context, deck.profile);
    if (chosen != null && mounted) await _save(_deck!.notes, profile: chosen);
  }

  Future<void> _applySavedProfile() async {
    final library = widget.repository.catalog.flashcardProfiles;
    await library.load();
    if (!mounted || _busy) return;
    final chosen = await showDialog<FlashcardProfile>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Choose a learning profile'),
        children: [
          for (final profile in library.profiles)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, profile),
              child: Text(profile.name),
            ),
        ],
      ),
    );
    if (chosen != null && mounted) await _save(_deck!.notes, profile: chosen);
  }

  Future<void> _importTable() async {
    try {
      final file = await FileGateway().pickFlashcardTable();
      if (file == null || !mounted) return;
      if (await file.length() > FlashcardTable.maxBytes) {
        throw const FormatException('Choose a UTF-8 table of at most 8 MB.');
      }
      if (!mounted) return;
      setState(() => _busy = true);
      final bytes = await file.readAsBytes();
      final table = await FlashcardTable.read(bytes);
      if (!mounted) return;
      final mapping = await showDialog<_TableMapping>(
        context: context,
        builder: (_) => _TableImportDialog(table: table),
      );
      if (mapping == null || !mounted) return;
      final result = await previewFlashcardTableImport(
        table,
        _deck!.notes,
        mapping.columns,
        header: mapping.header,
        duplicates: mapping.duplicates,
      );
      if (!mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Import learning items?'),
          content: Text(
            '${result.added} new · ${result.updated} updated · ${result.skipped} skipped\n\n'
            'Existing ratings stay in this deck. The table contains learning content and tags.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Import'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      setState(() => _busy = false);
      if (result.added + result.updated > 0) await _save(result.notes);
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not open the table.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exportTable({required bool tabs}) async {
    final notes = _deck?.notes;
    if (_busy || notes == null || notes.isEmpty) return;
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Export ${tabs ? 'TSV' : 'CSV'}?'),
        content: const Text(
          'The table includes questions, answers, hints, card types, tags and IDs. Media, source links and review history are kept in the Notixer archive.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Export'),
          ),
        ],
      ),
    );
    if (approved != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final bytes = await FlashcardTable.write(notes, tabs: tabs);
      if (!mounted) return;
      await FileGateway().save(
        FileGateway.exportName(widget.note.title, tabs ? 'tsv' : 'csv'),
        bytes,
        tabs ? 'text/tab-separated-values' : 'text/csv',
      );
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not export the table.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importAnki() async {
    try {
      final file = await FileGateway().pickAnkiPackage();
      if (file == null || !mounted) return;
      if (await file.length() > AnkiArchive.maxBytes) {
        throw const FormatException(
          'Choose an Anki package of at most 128 MB.',
        );
      }
      if (!mounted) return;
      setState(() {
        _error = null;
        _busy = true;
      });
      final preview = await readAnkiPackage(await file.readAsBytes());
      if (!mounted) return;
      final choice = await showDialog<_AnkiImportChoice>(
        context: context,
        builder: (_) =>
            _AnkiImportDialog(preview: preview, destination: widget.note.title),
      );
      if (choice == null || !mounted) return;
      final deck = _deck!;
      final merged = mergeFlashcardTable(
        deck.notes,
        [for (final name in choice.decks) ...preview.decks[name]!],
        choice.duplicates,
        preserveExistingMedia: false,
      );
      setState(() => _busy = false);
      if (merged.added + merged.updated > 0 &&
          !await _save(
            merged.notes,
            assets: {...deck.assets, ...preview.assets},
          )) {
        return;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '${merged.added} added · ${merged.updated} updated · ${merged.skipped} skipped',
            ),
          ),
        );
      }
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not open this Anki package.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exportAnki() async {
    final deck = _deck;
    if (_busy || deck == null || deck.notes.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Export Anki package?'),
        content: const Text(
          'The package contains Basic, Reverse and Cloze content, tags and attached media. Review history, links to Notixer files and standalone hints stay in your Notixer deck.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Export'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final bytes = await writeAnkiPackage(widget.note.title, deck);
      if (!mounted) return;
      await FileGateway().save(
        FileGateway.exportName(widget.note.title, 'apkg'),
        bytes,
        'application/octet-stream',
      );
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Could not export the Anki package.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _list(List<FlashcardNote> visible) => ListView.builder(
    padding: const EdgeInsets.all(8),
    itemCount: visible.length,
    itemBuilder: (context, index) {
      final item = visible[index];
      return ListTile(
        key: ValueKey(item.id),
        selected: _selected?.id == item.id,
        title: Text(
          item.prompt.isEmpty ? 'Media card' : item.prompt,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Text(item.kind.name),
        onTap: _busy ? null : () => setState(() => _selected = item),
        trailing: IconButton(
          tooltip: 'Edit learning item',
          onPressed: _busy ? null : () => _edit(item),
          icon: const Icon(Icons.edit_outlined),
        ),
      );
    },
  );

  Widget _preview(FlashcardNote note) => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      for (final card in note.cards)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (_scheduleFor(_deck!).isPaused(card.id))
                      Expanded(
                        child: Text(
                          'Paused',
                          style: Theme.of(context).textTheme.labelMedium,
                        ),
                      )
                    else
                      const Spacer(),
                    PopupMenuButton<FlashcardCardAction>(
                      tooltip: 'Card learning actions',
                      enabled: !_busy,
                      onSelected: (action) =>
                          _changeStudyState(card.id, action),
                      itemBuilder: (_) => [
                        if (_scheduleFor(_deck!).isPaused(card.id))
                          const PopupMenuItem(
                            value: FlashcardCardAction.resume,
                            child: Text('Resume this card'),
                          )
                        else
                          const PopupMenuItem(
                            value: FlashcardCardAction.pause,
                            child: Text('Pause this card'),
                          ),
                        if (_scheduleFor(_deck!).due(card.id) != null)
                          const PopupMenuItem(
                            value: FlashcardCardAction.reset,
                            child: Text('Reset schedule'),
                          ),
                      ],
                    ),
                  ],
                ),
                if (card.prompt.isNotEmpty) Text(card.prompt),
                FlashcardAttachments(
                  names: card.promptAssets,
                  assets: _deck!.assets,
                ),
                if (card.answer.isNotEmpty) SelectableText(card.answer),
                FlashcardAttachments(
                  names: card.answerAssets,
                  assets: _deck!.assets,
                ),
              ],
            ),
          ),
        ),
      if (note.source case final source?)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () =>
                openFlashcardSource(context, widget.repository, source),
            icon: const Icon(Icons.link),
            label: const Text('Open original source'),
          ),
        ),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: _busy ? null : () => _delete(note),
          icon: const Icon(Icons.delete_outline),
          label: const Text('Delete learning item'),
        ),
      ),
    ],
  );

  Future<void> _changeStudyState(
    String cardId,
    FlashcardCardAction action,
  ) async {
    if (action == FlashcardCardAction.reset) {
      final approved = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Reset this card’s schedule?'),
          content: const Text(
            'The next review starts a new schedule. Earlier ratings stay in the deck history.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Reset schedule'),
            ),
          ],
        ),
      );
      if (approved != true || !mounted) return;
    }
    final deck = _deck!;
    final event = FlashcardReview.control(
      LocalNotebookRepository.newId(),
      cardId,
      DateTime.now().toUtc(),
      action,
    );
    await _save(deck.notes, reviews: [...deck.reviews, event]);
  }

  @override
  Widget build(BuildContext context) {
    final deck = _deck;
    final notes = deck?.notes;
    final canPractice =
        deck != null &&
        deck.notes.any(
          (note) =>
              note.cards.any((card) => !_scheduleFor(deck).isPaused(card.id)),
        );
    final query = _query.toLowerCase();
    final visible =
        notes
            ?.where(
              (note) =>
                  note.prompt.toLowerCase().contains(query) ||
                  note.answer.toLowerCase().contains(query),
            )
            .toList() ??
        [];
    return Scaffold(
      appBar: AppBar(
        leadingWidth: DocumentTabsChrome.leadingWidth(context),
        leading: DocumentNavigation(
          child: BackButton(onPressed: widget.onLibrary),
        ),
        title: Text(
          DocumentTabsChrome.visible(context)
              ? 'Flashcard deck'
              : widget.note.title,
        ),
        actions: [
          PopupMenuButton<String>(
            tooltip: 'Flashcard file actions',
            enabled: !_busy && notes != null,
            onSelected: (action) async {
              if (action == 'import') {
                await _importTable();
              } else if (action == 'reload') {
                await _refreshDeck();
              } else if (action == 'profile') {
                await _learningProfile();
              } else if (action == 'savedProfile') {
                await _applySavedProfile();
              } else if (action == 'importAnki') {
                await _importAnki();
              } else if (action == 'exportAnki') {
                await _exportAnki();
              } else {
                await _exportTable(tabs: action == 'tsv');
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'reload', child: Text('Reload deck')),
              const PopupMenuItem(
                value: 'profile',
                child: Text('Learning profile'),
              ),
              const PopupMenuItem(
                value: 'savedProfile',
                child: Text('Choose saved profile'),
              ),
              const PopupMenuItem(
                value: 'importAnki',
                child: Text('Import Anki package'),
              ),
              PopupMenuItem(
                value: 'exportAnki',
                enabled: notes?.isNotEmpty ?? false,
                child: const Text('Export Anki package'),
              ),
              const PopupMenuItem(
                value: 'import',
                child: Text('Import CSV or TSV'),
              ),
              PopupMenuItem(
                value: 'csv',
                enabled: notes?.isNotEmpty ?? false,
                child: const Text('Export CSV'),
              ),
              PopupMenuItem(
                value: 'tsv',
                enabled: notes?.isNotEmpty ?? false,
                child: const Text('Export TSV'),
              ),
            ],
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_busy || (notes == null && _error == null))
            const LinearProgressIndicator(),
          if (_error != null)
            Padding(padding: const EdgeInsets.all(12), child: Text(_error!)),
          if (notes != null) ...[
            Padding(
              padding: const EdgeInsets.all(12),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: _busy ? null : _edit,
                    icon: const Icon(Icons.add),
                    label: const Text('Add learning item'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy || notes.isEmpty ? null : _study,
                    icon: const Icon(Icons.school_outlined),
                    label: const Text('Study due cards'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy || !canPractice ? null : _freeStudy,
                    icon: const Icon(Icons.shuffle),
                    label: const Text('Free study'),
                  ),
                  if (_selected != null)
                    TextButton(
                      onPressed: () => setState(() => _selected = null),
                      child: const Text('Show list'),
                    ),
                  SizedBox(
                    width: 240,
                    child: TextField(
                      decoration: const InputDecoration(
                        labelText: 'Find learning items',
                      ),
                      onChanged: (value) =>
                          setState(() => _query = value.trim()),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, limits) {
                  final selected = _selected;
                  if (visible.isEmpty && selected == null) {
                    return Center(
                      child: Text(
                        notes.isEmpty
                            ? 'This deck is empty.'
                            : 'No matching items.',
                      ),
                    );
                  }
                  if (selected == null) return _list(visible);
                  if (limits.maxWidth < 760) return _preview(selected);
                  return Row(
                    children: [
                      Expanded(child: _list(visible)),
                      const VerticalDivider(width: 1),
                      Expanded(child: _preview(selected)),
                    ],
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }
}

typedef _AnkiImportChoice = ({
  Set<String> decks,
  FlashcardDuplicates duplicates,
});

class _AnkiImportDialog extends StatefulWidget {
  const _AnkiImportDialog({required this.preview, required this.destination});

  final AnkiImportPreview preview;
  final String destination;

  @override
  State<_AnkiImportDialog> createState() => _AnkiImportDialogState();
}

class _AnkiImportDialogState extends State<_AnkiImportDialog> {
  late final _selected = widget.preview.decks.keys.toSet();
  var _duplicates = FlashcardDuplicates.skip;

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('Review Anki import'),
    content: SizedBox(
      width: 460,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Destination: ${widget.destination}'),
          Text(
            '${widget.preview.total} learning items · ${widget.preview.assets.length} media files',
          ),
          for (final (name, cards) in widget.preview.decks.entries.map(
            (entry) => (entry.key, entry.value),
          ))
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(name),
              subtitle: Text('${cards.length} learning items'),
              value: _selected.contains(name),
              onChanged: (include) => setState(() {
                if (include == true) {
                  _selected.add(name);
                } else {
                  _selected.remove(name);
                }
              }),
            ),
          DropdownButtonFormField<FlashcardDuplicates>(
            initialValue: _duplicates,
            decoration: const InputDecoration(labelText: 'Matching items'),
            items: const [
              DropdownMenuItem(
                value: FlashcardDuplicates.skip,
                child: Text('Skip duplicates'),
              ),
              DropdownMenuItem(
                value: FlashcardDuplicates.update,
                child: Text('Update contents'),
              ),
              DropdownMenuItem(
                value: FlashcardDuplicates.copy,
                child: Text('Import as copies'),
              ),
            ],
            onChanged: (value) => setState(() => _duplicates = value!),
          ),
          for (final warning in widget.preview.warnings)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(warning),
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
        onPressed: _selected.isEmpty
            ? null
            : () => Navigator.pop(context, (
                decks: _selected,
                duplicates: _duplicates,
              )),
        child: const Text('Import'),
      ),
    ],
  );
}

typedef _TableMapping = ({
  bool header,
  Map<FlashcardColumn, int> columns,
  FlashcardDuplicates duplicates,
});

class _TableImportDialog extends StatefulWidget {
  const _TableImportDialog({required this.table});

  final FlashcardTable table;

  @override
  State<_TableImportDialog> createState() => _TableImportDialogState();
}

class _TableImportDialogState extends State<_TableImportDialog> {
  late final _detected = widget.table.detectedColumns();
  late var _header = _detected.containsKey(FlashcardColumn.prompt);
  late final _columns = _header
      ? Map.of(_detected)
      : {FlashcardColumn.prompt: 0, FlashcardColumn.answer: 1};
  var _duplicates = FlashcardDuplicates.skip;

  static const _labels = {
    FlashcardColumn.prompt: 'Question or cloze text',
    FlashcardColumn.answer: 'Answer',
    FlashcardColumn.hint: 'Hint',
    FlashcardColumn.kind: 'Card type',
    FlashcardColumn.tags: 'Tags',
    FlashcardColumn.guid: 'GUID',
  };

  @override
  Widget build(BuildContext context) {
    final rows = widget.table.rows;
    final header = rows.first;
    final mappingValid =
        _columns[FlashcardColumn.prompt] != null &&
        _columns.values.toSet().length == _columns.length;
    return AlertDialog(
      scrollable: true,
      title: const Text('Match table columns'),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('First row contains column names'),
              value: _header,
              onChanged: (value) => setState(() => _header = value!),
            ),
            for (final (label, column) in _labels.entries.map(
              (entry) => (entry.value, entry.key),
            ))
              InputDecorator(
                decoration: InputDecoration(labelText: label),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<int>(
                    isExpanded: true,
                    value: _columns[column] ?? -1,
                    onChanged: (value) => setState(() {
                      if (value == -1) {
                        _columns.remove(column);
                      } else if (value != null) {
                        _columns[column] = value;
                      }
                    }),
                    items: [
                      const DropdownMenuItem(
                        value: -1,
                        child: Text('Skip field'),
                      ),
                      for (var index = 0; index < widget.table.width; index++)
                        DropdownMenuItem(
                          value: index,
                          child: Text(
                            _header &&
                                    index < header.length &&
                                    header[index].isNotEmpty
                                ? '${index + 1}. ${header[index]}'
                                : 'Column ${index + 1}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            DropdownButtonFormField<FlashcardDuplicates>(
              initialValue: _duplicates,
              decoration: const InputDecoration(labelText: 'Matching items'),
              items: const [
                DropdownMenuItem(
                  value: FlashcardDuplicates.skip,
                  child: Text('Skip duplicates'),
                ),
                DropdownMenuItem(
                  value: FlashcardDuplicates.update,
                  child: Text('Update contents'),
                ),
                DropdownMenuItem(
                  value: FlashcardDuplicates.copy,
                  child: Text('Import as copies'),
                ),
              ],
              onChanged: (value) => setState(() => _duplicates = value!),
            ),
            if (!mappingValid)
              const Text('Choose a question column and use each column once.'),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: mappingValid
              ? () => Navigator.pop(context, (
                  header: _header,
                  columns: _columns,
                  duplicates: _duplicates,
                ))
              : null,
          child: const Text('Preview import'),
        ),
      ],
    );
  }
}

class _CardDialog extends StatefulWidget {
  const _CardDialog(this.initial);
  final FlashcardNote? initial;

  @override
  State<_CardDialog> createState() => _CardDialogState();
}

class _CardDialogState extends State<_CardDialog> {
  late final _prompt = TextEditingController(text: widget.initial?.prompt);
  late final _answer = TextEditingController(text: widget.initial?.answer);
  late final _hint = TextEditingController(text: widget.initial?.hint);
  late var _kind = widget.initial?.kind ?? FlashcardKind.basic;
  String? _error;

  void _submit() {
    try {
      Navigator.pop(
        context,
        FlashcardNote(
          id: widget.initial?.id ?? LocalNotebookRepository.newId(),
          kind: _kind,
          prompt: _prompt.text.trim(),
          answer: _answer.text.trim(),
          hint: _hint.text.trim(),
          source: widget.initial?.source,
          externalId: widget.initial?.externalId,
          tags: widget.initial?.tags ?? const [],
          promptAssets: widget.initial?.promptAssets ?? const [],
          answerAssets: widget.initial?.answerAssets ?? const [],
        ),
      );
    } on FormatException catch (error) {
      setState(() => _error = error.message);
    }
  }

  @override
  void dispose() {
    _prompt.dispose();
    _answer.dispose();
    _hint.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(
      widget.initial == null ? 'Add learning item' : 'Edit learning item',
    ),
    content: SizedBox(
      width: 500,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          DropdownButtonFormField<FlashcardKind>(
            initialValue: _kind,
            decoration: const InputDecoration(labelText: 'Card type'),
            items: const [
              DropdownMenuItem(
                value: FlashcardKind.basic,
                child: Text('Basic'),
              ),
              DropdownMenuItem(
                value: FlashcardKind.reverse,
                child: Text('Reverse'),
              ),
              DropdownMenuItem(
                value: FlashcardKind.cloze,
                child: Text('Cloze'),
              ),
            ],
            onChanged: (kind) => setState(() {
              _kind = kind!;
              _error = null;
            }),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _prompt,
            minLines: 2,
            maxLines: 6,
            decoration: InputDecoration(
              labelText: _kind == FlashcardKind.cloze
                  ? 'Text with clozes'
                  : 'Question',
              helperText: _kind == FlashcardKind.cloze
                  ? '{{c1::answer::hint}}'
                  : null,
              errorText: _error,
              errorMaxLines: 3,
            ),
          ),
          if (_kind != FlashcardKind.cloze)
            TextField(
              controller: _answer,
              minLines: 2,
              maxLines: 6,
              decoration: const InputDecoration(labelText: 'Answer'),
            ),
          TextField(
            controller: _hint,
            decoration: const InputDecoration(labelText: 'Hint (optional)'),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _submit, child: const Text('Save')),
    ],
  );
}
