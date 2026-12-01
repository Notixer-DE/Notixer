import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:fsrs/fsrs.dart' as fsrs;

import '../data/file_gateway.dart';
import '../data/flashcard_deck.dart';
import '../data/flashcard_study.dart';
import '../data/flashcard_table.dart';
import '../data/keyboard_shortcuts.dart';
import '../data/markdown_document.dart';
import '../data/markdown_session.dart';
import '../data/notebook.dart';
import 'document_tab.dart';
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
  FlashcardNote? _selected;
  late String _anchor = widget.initialAnchor;
  String _query = '';
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
    final tab = widget.tabController;
    tab?.attach(
      this,
      save: () async => await _session?.save() ?? true,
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
        await _session?.save();
      },
      _ => null,
    };
  }

  Future<void> _load() async {
    try {
      final document = await decodeMarkdownAsync(widget.bytes);
      if (!mounted) return;
      final deck = FlashcardDeck.fromDocument(document);
      final session = MarkdownSession(widget.note, document, widget.repository)
        ..addListener(_sessionChanged);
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
  }) async {
    final session = _session;
    if (_busy || session == null) return false;
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      final updated = FlashcardDeck(notes, reviews: reviews ?? _deck!.reviews);
      if (!await session.saveDocument(updated.toDocument())) {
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
            await _save(current);
          },
        ),
      ),
    );
  }

  Future<void> _study() async {
    final deck = _deck;
    if (_busy || deck == null) return;
    final schedule = FlashcardStudy(deck.reviews);
    final started = DateTime.now().toUtc();
    final ready =
        [
          for (final note in deck.notes)
            for (final card in note.cards)
              if (schedule.due(card.id)?.isAfter(started) != true) card,
        ]..sort((a, b) {
          final first = schedule.due(a.id);
          final second = schedule.due(b.id);
          if (first == null) return second == null ? a.id.compareTo(b.id) : 1;
          if (second == null) return -1;
          return first.compareTo(second);
        });
    if (ready.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('No cards are due.')));
      return;
    }
    FlashcardReview? lastRating;
    for (final (index, card) in ready.indexed) {
      if (!mounted) return;
      final previewAt = DateTime.now().toUtc();
      var revealed = false;
      final rating = await showDialog<fsrs.Rating>(
        context: context,
        builder: (_) => StatefulBuilder(
          builder: (context, update) => AlertDialog(
            scrollable: true,
            title: Text('Card ${index + 1} of ${ready.length}'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(card.prompt),
                if (card.hint.isNotEmpty && !revealed) Text(card.hint),
                if (revealed) ...[const Divider(), SelectableText(card.answer)],
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Finish'),
              ),
              if (!revealed)
                FilledButton(
                  onPressed: () => update(() => revealed = true),
                  child: const Text('Reveal answer'),
                )
              else
                for (final (score, label) in const [
                  (fsrs.Rating.again, 'Again'),
                  (fsrs.Rating.hard, 'Hard'),
                  (fsrs.Rating.good, 'Good'),
                  (fsrs.Rating.easy, 'Easy'),
                ])
                  OutlinedButton(
                    onPressed: () => Navigator.pop(context, score),
                    child: Text(
                      '$label · ${_interval(schedule.preview(card.id, score, previewAt).difference(previewAt))}',
                    ),
                  ),
            ],
          ),
        ),
      );
      if (!mounted) return;
      if (rating == null) break;
      final current = _deck!;
      final review = FlashcardReview(
        LocalNotebookRepository.newId(),
        card.id,
        DateTime.now().toUtc(),
        rating,
      );
      if (!await _save(current.notes, reviews: [...current.reviews, review])) {
        return;
      }
      lastRating = review;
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
          'The table includes questions, answers, hints, card types, tags and IDs. Source links and review history are kept in the Notixer archive.',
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
        FileGateway.exportName(widget.note.title, tabs ? '.tsv' : '.csv'),
        bytes,
        tabs ? 'text/tab-separated-values' : 'text/csv',
      );
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not export the table.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _interval(Duration duration) {
    if (duration.inDays >= 1) return '${duration.inDays} d';
    if (duration.inHours >= 1) return '${duration.inHours} h';
    return '${duration.inMinutes.clamp(1, 60)} min';
  }

  Widget _list(List<FlashcardNote> visible) => ListView.builder(
    padding: const EdgeInsets.all(8),
    itemCount: visible.length,
    itemBuilder: (context, index) {
      final item = visible[index];
      return ListTile(
        key: ValueKey(item.id),
        selected: _selected?.id == item.id,
        title: Text(item.prompt, maxLines: 2, overflow: TextOverflow.ellipsis),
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
          child: ListTile(
            title: Text(card.prompt),
            subtitle: SelectableText(card.answer),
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

  @override
  Widget build(BuildContext context) {
    final notes = _deck?.notes;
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
              } else {
                await _exportTable(tabs: action == 'tsv');
              }
            },
            itemBuilder: (_) => [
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
