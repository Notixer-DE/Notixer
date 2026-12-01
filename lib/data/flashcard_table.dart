import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:csv/csv.dart';

import 'flashcard_deck.dart';
import 'notebook.dart';

enum FlashcardColumn { prompt, answer, hint, kind, tags, guid }

enum FlashcardDuplicates { skip, update, copy }

class FlashcardTable {
  FlashcardTable._(this.rows, this.width);

  static const maxBytes = 8 * 1024 * 1024;
  static const _maxRows = 10000;
  static const _maxColumns = 32;
  final List<List<String>> rows;
  final int width;

  static Future<FlashcardTable> read(Uint8List bytes) =>
      Isolate.run(() => _read(bytes), debugName: 'noter:read-flashcard-table');

  static Future<FlashcardTable> _read(Uint8List bytes) async {
    if (bytes.length > maxBytes || bytes.contains(0)) {
      throw const FormatException('Choose a UTF-8 table of at most 8 MB.');
    }
    Iterable<Uint8List> chunks() sync* {
      const size = 64 * 1024;
      for (var start = 0; start < bytes.length; start += size) {
        yield Uint8List.sublistView(
          bytes,
          start,
          (start + size).clamp(0, bytes.length),
        );
      }
    }

    final rows = <List<String>>[];
    var width = 0;
    await for (final fields in Stream<List<int>>.fromIterable(
      chunks(),
    ).transform(utf8.decoder).transform(csv.decoder)) {
      final row = List<String>.from(fields);
      if (row.every((value) => value.trim().isEmpty)) continue;
      if (row.length > _maxColumns || rows.length > _maxRows) {
        throw const FormatException(
          'A table supports at most 10,000 rows and 32 columns.',
        );
      }
      if (row.length > width) width = row.length;
      rows.add(List.unmodifiable(row));
    }
    if (width < 2 || rows.isEmpty) {
      throw const FormatException(
        'The table must contain at least two columns.',
      );
    }
    return FlashcardTable._(List.unmodifiable(rows), width);
  }

  Map<FlashcardColumn, int> detectedColumns() {
    const aliases = {
      FlashcardColumn.prompt: {'prompt', 'front', 'question', 'text'},
      FlashcardColumn.answer: {'answer', 'back', 'extra'},
      FlashcardColumn.hint: {'hint'},
      FlashcardColumn.kind: {'kind', 'type', 'card type'},
      FlashcardColumn.tags: {'tags'},
      FlashcardColumn.guid: {'guid', 'external id'},
    };
    final header = rows.first
        .map((value) => value.toLowerCase().trim())
        .toList();
    return {
      for (final entry in aliases.entries)
        if (header.indexWhere(entry.value.contains) case final index
            when index >= 0)
          entry.key: index,
    };
  }

  List<FlashcardNote> items({
    required bool hasHeader,
    required Map<FlashcardColumn, int> columns,
  }) {
    if (columns[FlashcardColumn.prompt] == null ||
        columns.values.any((index) => index < 0 || index >= width) ||
        columns.values.toSet().length != columns.length) {
      throw const FormatException(
        'Assign each field to a different column and select a question column.',
      );
    }
    final content = hasHeader ? rows.skip(1) : rows;
    if (content.isEmpty || content.length > _maxRows) {
      throw const FormatException(
        'A table must contain between 1 and 10,000 learning items.',
      );
    }
    return [
      for (final (index, row) in content.indexed)
        _item(row, columns, index + (hasHeader ? 2 : 1)),
    ];
  }

  FlashcardNote _item(
    List<String> row,
    Map<FlashcardColumn, int> columns,
    int line,
  ) {
    String field(FlashcardColumn column) {
      final index = columns[column];
      return index == null || index >= row.length ? '' : row[index];
    }

    final name = field(FlashcardColumn.kind).trim().toLowerCase();
    final kind = name.isEmpty
        ? FlashcardKind.basic
        : FlashcardKind.values.where((kind) => kind.name == name).firstOrNull;
    if (kind == null) {
      throw FormatException('Row $line has an unsupported card type.');
    }
    final guid = field(FlashcardColumn.guid).trim();
    final prompt = field(FlashcardColumn.prompt);
    final answer = field(FlashcardColumn.answer);
    final hint = field(FlashcardColumn.hint);
    try {
      return FlashcardNote(
        id: 'import_${_fingerprint(guid.isEmpty ? [kind.name, prompt, answer, hint] : ['guid', guid])}',
        kind: kind,
        prompt: prompt,
        answer: answer,
        hint: hint,
        tags: field(
          FlashcardColumn.tags,
        ).split(RegExp(r'\s+')).where((tag) => tag.isNotEmpty),
        externalId: guid.isEmpty ? null : guid,
      );
    } on FormatException catch (error) {
      throw FormatException('Row $line: ${error.message}');
    }
  }

  static Future<Uint8List> write(
    List<FlashcardNote> notes, {
    required bool tabs,
  }) => Isolate.run(
    () => _write(notes, tabs: tabs),
    debugName: 'noter:write-flashcard-table',
  );

  static Uint8List _write(List<FlashcardNote> notes, {required bool tabs}) {
    if (notes.any(
      (note) =>
          note.prompt.trim().isEmpty ||
          (note.kind != FlashcardKind.cloze && note.answer.trim().isEmpty),
    )) {
      throw const FormatException(
        'Use an Anki package or Notixer archive for cards with a media-only side.',
      );
    }
    final codec = Csv(fieldDelimiter: tabs ? '\t' : ',', autoDetect: false);
    return utf8.encode(
      codec.encode([
        FlashcardColumn.values.map((field) => field.name).toList(),
        for (final note in notes)
          [
            note.prompt,
            note.answer,
            note.hint,
            note.kind.name,
            note.tags.join(' '),
            note.externalId ?? note.id,
          ],
      ]),
    );
  }
}

String _fingerprint(List<String> values) =>
    sha256.convert(utf8.encode(jsonEncode(values))).toString();

typedef FlashcardTableImport = ({
  List<FlashcardNote> notes,
  int added,
  int updated,
  int skipped,
});

Future<FlashcardTableImport> previewFlashcardTableImport(
  FlashcardTable table,
  List<FlashcardNote> existing,
  Map<FlashcardColumn, int> columns, {
  required bool header,
  required FlashcardDuplicates duplicates,
}) => Isolate.run(
  () => mergeFlashcardTable(
    existing,
    table.items(hasHeader: header, columns: columns),
    duplicates,
  ),
  debugName: 'noter:flashcard-table-import',
);

FlashcardTableImport mergeFlashcardTable(
  Iterable<FlashcardNote> existing,
  Iterable<FlashcardNote> incoming,
  FlashcardDuplicates strategy, {
  bool preserveExistingMedia = true,
}) {
  String key(FlashcardNote note) => note.externalId ?? note.id;
  final notes = {for (final note in existing) note.id: note};
  final byExternalId = <String, FlashcardNote>{
    for (final note in notes.values) key(note): note,
  };
  var added = 0, updated = 0, skipped = 0;
  for (final item in incoming) {
    final previous = byExternalId[key(item)] ?? notes[item.id];
    if (previous != null && strategy == FlashcardDuplicates.skip) {
      skipped++;
      continue;
    }
    final copy = previous != null && strategy == FlashcardDuplicates.copy;
    final note = FlashcardNote(
      id: copy ? LocalNotebookRepository.newId() : previous?.id ?? item.id,
      kind: item.kind,
      prompt: item.prompt,
      answer: item.answer,
      hint: item.hint,
      tags: item.tags,
      promptAssets: preserveExistingMedia
          ? previous?.promptAssets ?? item.promptAssets
          : item.promptAssets,
      answerAssets: preserveExistingMedia
          ? previous?.answerAssets ?? item.answerAssets
          : item.answerAssets,
      source: previous?.source,
      externalId: copy ? null : item.externalId,
    );
    notes[note.id] = note;
    if (!copy) byExternalId[key(note)] = note;
    if (previous != null && !copy) {
      updated++;
    } else {
      added++;
    }
  }
  return (
    notes: notes.values.toList(),
    added: added,
    updated: updated,
    skipped: skipped,
  );
}
