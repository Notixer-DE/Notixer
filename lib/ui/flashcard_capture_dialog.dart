import 'package:flutter/material.dart';

import '../data/file_gateway.dart';
import '../data/flashcard_deck.dart';
import '../data/markdown_document.dart';
import '../data/notebook.dart';
import 'note_picker.dart';

Future<Notebook?> captureFlashcard(
  BuildContext context, {
  required LocalNotebookRepository repository,
  required Notebook source,
  required String selectedText,
  required String anchor,
}) async {
  final selection = selectedText.trim();
  if (selection.isEmpty) return null;
  final decks = (await repository.list())
      .where((note) => note.isFlashcardDeck)
      .toList();
  if (!context.mounted) return null;
  return showDialog<Notebook>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _FlashcardCaptureDialog(
      repository: repository,
      source: source,
      selection: selection,
      anchor: anchor,
      decks: decks,
    ),
  );
}

Future<void> openFlashcardSource(
  BuildContext context,
  LocalNotebookRepository repository,
  FlashcardSource reference,
) async {
  try {
    final note = (await repository.list())
        .where((item) => item.id == reference.noteId)
        .firstOrNull;
    if (!context.mounted) return;
    final open = FileGateway.openDocument;
    if (note == null || open == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('The original source is unavailable.')),
      );
      return;
    }
    await open(note, anchor: reference.anchor);
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open the original source.')),
      );
    }
  }
}

Future<void> showCapturedFlashcard(BuildContext context, Notebook deck) async {
  await FileGateway.refreshOpenDocuments?.call();
  if (!context.mounted) return;
  final open = FileGateway.openDocument;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text('Card added to ${deck.title}.'),
      action: open == null
          ? null
          : SnackBarAction(label: 'Open deck', onPressed: () => open(deck)),
    ),
  );
}

enum _SelectionField { answer, question, cloze }

class _FlashcardCaptureDialog extends StatefulWidget {
  const _FlashcardCaptureDialog({
    required this.repository,
    required this.source,
    required this.selection,
    required this.anchor,
    required this.decks,
  });

  final LocalNotebookRepository repository;
  final Notebook source;
  final String selection, anchor;
  final List<Notebook> decks;

  @override
  State<_FlashcardCaptureDialog> createState() =>
      _FlashcardCaptureDialogState();
}

class _FlashcardCaptureDialogState extends State<_FlashcardCaptureDialog> {
  final _question = TextEditingController();
  late final _answer = TextEditingController(text: widget.selection);
  final _title = TextEditingController(text: 'From notes');
  _SelectionField _field = _SelectionField.answer;
  Notebook? _deck;
  bool _includeSource = true, _saving = false;
  String? _error;

  @override
  void dispose() {
    _question.dispose();
    _answer.dispose();
    _title.dispose();
    super.dispose();
  }

  void _moveSelection(_SelectionField field) {
    setState(() {
      final selection = widget.selection;
      if (_question.text == selection ||
          _question.text == '{{c1::$selection}}') {
        _question.clear();
      }
      if (_answer.text == selection) _answer.clear();
      switch (field) {
        case _SelectionField.question:
          if (_question.text.isEmpty) _question.text = selection;
        case _SelectionField.answer:
          if (_answer.text.isEmpty) _answer.text = selection;
        case _SelectionField.cloze:
          if (_question.text.isEmpty) _question.text = '{{c1::$selection}}';
      }
      _field = field;
    });
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final item = FlashcardNote(
        id: LocalNotebookRepository.newId(),
        kind: _field == _SelectionField.cloze
            ? FlashcardKind.cloze
            : FlashcardKind.basic,
        prompt: _question.text.trim(),
        answer: _answer.text.trim(),
        source: _includeSource
            ? FlashcardSource(widget.source.id, widget.anchor)
            : null,
      );
      final existing = _deck;
      final repo = widget.repository;
      final Notebook saved;
      if (existing == null) {
        saved = await createFlashcardDeck(repo, _title.text, notes: [item]);
      } else {
        final latest = (await repo.list())
            .where((note) => note.id == existing.id && note.isFlashcardDeck)
            .firstOrNull;
        if (latest == null) {
          throw const FormatException('Choose an available deck.');
        }
        final raw = await repo.load(latest.id);
        final (_, old) = await decodeFlashcardDeck(raw);
        final changed = FlashcardDeck(
          [...old.notes, item],
          reviews: old.reviews,
          assets: old.assets,
          profile: old.profile,
        );
        saved = await repo.saveFlashcardDeck(
          latest,
          await encodeMarkdownAsync(changed.toDocument()),
          previous: raw,
        );
      }
      if (mounted) Navigator.pop(context, saved);
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not save this flashcard.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: AlertDialog(
      scrollable: true,
      title: const Text('Create flashcard'),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DropdownButtonFormField<_SelectionField>(
              initialValue: _field,
              decoration: const InputDecoration(
                labelText: 'Use selected text as',
              ),
              onChanged: _saving ? null : (field) => _moveSelection(field!),
              items: const [
                DropdownMenuItem(
                  value: _SelectionField.answer,
                  child: Text('Answer'),
                ),
                DropdownMenuItem(
                  value: _SelectionField.question,
                  child: Text('Question'),
                ),
                DropdownMenuItem(
                  value: _SelectionField.cloze,
                  child: Text('Cloze gap'),
                ),
              ],
            ),
            TextField(
              controller: _question,
              enabled: !_saving,
              decoration: InputDecoration(
                labelText: _field == _SelectionField.cloze
                    ? 'Cloze text'
                    : 'Question',
              ),
              minLines: 1,
              maxLines: 6,
            ),
            TextField(
              controller: _answer,
              enabled: !_saving,
              decoration: InputDecoration(
                labelText: _field == _SelectionField.cloze
                    ? 'Extra answer (optional)'
                    : 'Answer',
              ),
              minLines: 1,
              maxLines: 6,
            ),
            if (widget.decks.isNotEmpty)
              OutlinedButton.icon(
                icon: const Icon(Icons.style_outlined),
                label: Text(_deck?.title ?? 'Choose an existing deck'),
                onPressed: _saving
                    ? null
                    : () async {
                        final picked = await showNotePicker(
                          context,
                          title: 'Choose a destination deck',
                          notes: widget.decks,
                        );
                        if (mounted && picked != null) {
                          setState(() => _deck = picked);
                        }
                      },
              ),
            if (_deck == null)
              TextField(
                controller: _title,
                enabled: !_saving,
                maxLength: 120,
                decoration: const InputDecoration(labelText: 'New deck name'),
              )
            else
              TextButton(
                onPressed: _saving ? null : () => setState(() => _deck = null),
                child: const Text('Create a new deck'),
              ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Link to source'),
              value: _includeSource,
              onChanged: _saving
                  ? null
                  : (value) => setState(() => _includeSource = value!),
            ),
            if (_error != null)
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            if (_saving) const LinearProgressIndicator(),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: const Text('Add card'),
        ),
      ],
    ),
  );
}
