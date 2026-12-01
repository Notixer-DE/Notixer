import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'flashcard_deck.dart';

Future<Uint8List> writeAnkiPackage(String name, FlashcardDeck deck) =>
    Isolate.run(
      () => _writePackage(name, deck),
      debugName: 'noter:write-anki-package',
    );

Uint8List _writePackage(String title, FlashcardDeck deck) {
  if (deck.notes.isEmpty) {
    throw const FormatException('Add a card before exporting an Anki deck.');
  }
  final folder = Directory.systemTemp.createTempSync('notixer-anki-');
  try {
    final path = p.join(folder.path, 'collection.anki2');
    final db = sqlite3.open(path);
    try {
      _writeCollection(db, title, deck);
    } finally {
      db.close();
    }
    final database = File(path).readAsBytesSync();
    final collection = Archive();
    void add(String name, Uint8List bytes) => collection.addFile(
      ArchiveFile(name, bytes.length, bytes)..lastModTime = 315532800,
    );

    add('collection.anki2', database);
    final names = deck.assets.keys.toList()..sort();
    add(
      'media',
      utf8.encode(
        jsonEncode({
          for (final (index, asset) in names.indexed)
            '$index': p.posix.basename(asset),
        }),
      ),
    );
    for (final (index, asset) in names.indexed) {
      add('$index', deck.assets[asset]!);
    }
    return ZipEncoder().encodeBytes(collection);
  } finally {
    folder.deleteSync(recursive: true);
  }
}

int _numericId(String key) {
  final hex = sha256.convert(utf8.encode(key)).toString().substring(0, 12);
  return 1000000000000 + int.parse(hex, radix: 16) % 700000000000;
}

String _field(String content, List<String> assets) {
  final text = const HtmlEscape()
      .convert(content)
      .replaceAll('\r\n', '\n')
      .replaceAll('\n', '<br>');
  final attachments = [
    for (final name in assets)
      if (flashcardAssetFormat(name)?.kind == 'image')
        '<img src="${p.posix.basename(name)}">'
      else
        '[sound:${p.posix.basename(name)}]',
  ];
  return [text, ...attachments].where((field) => field.isNotEmpty).join('<br>');
}

void _writeCollection(Database db, String title, FlashcardDeck deck) {
  db.execute('''
CREATE TABLE col (id INTEGER PRIMARY KEY, crt INTEGER, mod INTEGER, scm INTEGER,
  ver INTEGER, dty INTEGER, usn INTEGER, ls INTEGER, conf TEXT, models TEXT,
  decks TEXT, dconf TEXT, tags TEXT);
CREATE TABLE notes (id INTEGER PRIMARY KEY, guid TEXT, mid INTEGER, mod INTEGER,
  usn INTEGER, tags TEXT, flds TEXT, sfld INTEGER, csum INTEGER, flags INTEGER, data TEXT);
CREATE TABLE cards (id INTEGER PRIMARY KEY, nid INTEGER, did INTEGER, ord INTEGER,
  mod INTEGER, usn INTEGER, type INTEGER, queue INTEGER, due INTEGER, ivl INTEGER,
  factor INTEGER, reps INTEGER, lapses INTEGER, left INTEGER, odue INTEGER,
  odid INTEGER, flags INTEGER, data TEXT);
CREATE TABLE revlog (id INTEGER PRIMARY KEY, cid INTEGER, usn INTEGER, ease INTEGER,
  ivl INTEGER, lastIvl INTEGER, factor INTEGER, time INTEGER, type INTEGER);
CREATE TABLE graves (usn INTEGER, oid INTEGER, type INTEGER);
CREATE INDEX notes_checksum ON notes(csum);
CREATE INDEX cards_note ON cards(nid);
CREATE INDEX cards_schedule ON cards(did, queue, due);
''');
  final now = DateTime.now().toUtc().millisecondsSinceEpoch;
  final mod = now ~/ 1000;
  final name = title.trim().isEmpty ? 'Notixer' : title.replaceAll('::', ' – ');
  final deckId = _numericId('Notixer deck $name');
  if (deck.notes.any(
    (note) => '${note.prompt}${note.answer}'.contains('\u001f'),
  )) {
    throw const FormatException(
      'A card contains a control character that Anki uses between fields.',
    );
  }
  final kinds = deck.notes.map((note) => note.kind).toSet();
  final modelIds = {
    for (final kind in kinds) kind: _numericId('notixer model ${kind.name}'),
  };
  Map<String, Object> metadata(int id, String label) => {
    'id': id,
    'name': label,
    'mod': mod,
    'usn': 0,
    'desc': '',
    'dyn': 0,
    'conf': 1,
    'collapsed': false,
    'browserCollapsed': false,
    for (final key in ['newToday', 'revToday', 'lrnToday', 'timeToday'])
      key: [0, 0],
    'extendNew': 0,
    'extendRev': 0,
  };

  db.execute('INSERT INTO col VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)', [
    1,
    mod - mod % 86400,
    now,
    now,
    11,
    0,
    0,
    0,
    jsonEncode({
      'curDeck': deckId,
      'curModel': modelIds.values.first,
      'nextPos': deck.notes.length + 1,
      'schedVer': 2,
    }),
    jsonEncode({
      for (final type in modelIds.entries)
        '${type.value}': _noteType(type.key, type.value, mod),
    }),
    jsonEncode({
      '1': metadata(1, 'Default'),
      '$deckId': metadata(deckId, name),
    }),
    '{}',
    '{}',
  ]);
  final insertNote = db.prepare(
    'INSERT INTO notes VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?)',
  );
  final insertCard = db.prepare(
    'INSERT INTO cards VALUES (?, ?, ?, ?, ?, ?, 0, 0, ?, 0, 0, 0, 0, 0, 0, 0, 0, ?)',
  );
  try {
    db.execute('BEGIN');
    var position = 0;
    for (final note in deck.notes) {
      final id = _numericId('Notixer item ${note.id}');
      final content =
          '${_field(note.prompt, note.promptAssets)}\u001f${_field(note.answer, note.answerAssets)}';
      final checksum = sha1.convert(utf8.encode(note.prompt)).toString();
      insertNote.execute([
        id,
        note.externalId ??
            sha256.convert(utf8.encode(note.id)).toString().substring(0, 16),
        modelIds[note.kind]!,
        mod,
        -1,
        ' ${note.tags.join(' ')} ',
        content,
        note.prompt,
        int.parse(checksum.substring(0, 8), radix: 16),
        '',
      ]);
      for (final (index, card) in note.cards.indexed) {
        final order = note.kind == FlashcardKind.cloze
            ? int.parse(card.id.split(':').last) - 1
            : index;
        insertCard.execute([
          _numericId('Notixer card ${card.id}'),
          id,
          deckId,
          order,
          mod,
          -1,
          ++position,
          '{}',
        ]);
      }
    }
    db.execute('COMMIT');
  } finally {
    insertNote.close();
    insertCard.close();
  }
}

Map<String, Object?> _noteType(FlashcardKind kind, int id, int mod) {
  final cloze = kind == FlashcardKind.cloze;
  final reverse = kind == FlashcardKind.reverse;
  Map<String, Object?> template(
    String name,
    int order,
    String question,
    String answer,
  ) => {
    'name': name,
    'ord': order,
    'qfmt': question,
    'afmt': answer,
    'bqfmt': '',
    'bafmt': '',
    'bfont': '',
    'bsize': 0,
    'did': null,
  };
  return {
    'id': id,
    'name': switch (kind) {
      FlashcardKind.basic => 'Notixer Basic',
      FlashcardKind.reverse => 'Notixer Reverse',
      FlashcardKind.cloze => 'Notixer Cloze',
    },
    'type': cloze ? 1 : 0,
    'mod': mod,
    'usn': 0,
    'did': null,
    'sortf': 0,
    'css': '.card { font-family: sans-serif; font-size: 20px; }',
    'latexPre': '',
    'latexPost': '',
    'latexsvg': false,
    'flds': [
      for (final (order, label)
          in (cloze ? ['Text', 'Back Extra'] : ['Front', 'Back']).indexed)
        {
          'name': label,
          'ord': order,
          'sticky': false,
          'rtl': false,
          'font': 'Arial',
          'size': 20,
          'description': '',
        },
    ],
    'tmpls': [
      if (cloze)
        template(
          'Cloze',
          0,
          '{{cloze:Text}}',
          '{{cloze:Text}}<hr>{{Back Extra}}',
        )
      else
        template('Forward', 0, '{{Front}}', '{{FrontSide}}<hr>{{Back}}'),
      if (reverse)
        template('Reverse', 1, '{{Back}}', '{{FrontSide}}<hr>{{Front}}'),
    ],
    'req': [
      [
        0,
        'any',
        [0],
      ],
      if (reverse)
        [
          1,
          'any',
          [1],
        ],
    ],
  };
}
