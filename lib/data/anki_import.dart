import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:html/dom.dart' as html;
import 'package:html/parser.dart' as html;
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'anki_archive.dart';
import 'flashcard_deck.dart';
import 'media.dart';

class AnkiImportPreview {
  AnkiImportPreview(this.decks, this.assets, this.warnings);

  final Map<String, List<FlashcardNote>> decks;
  final Map<String, Uint8List> assets;
  final List<String> warnings;
  int get total => decks.values.fold(0, (total, deck) => total + deck.length);
}

Future<AnkiImportPreview> readAnkiPackage(Uint8List bytes) => Isolate.run(
  () => _readPackage(bytes),
  debugName: 'noter:read-anki-package',
);

AnkiImportPreview _readPackage(Uint8List bytes) {
  final archive = AnkiArchive.open(bytes);
  final folder = Directory.systemTemp.createTempSync('notixer-anki-');
  try {
    final path = p.join(folder.path, 'collection.sqlite');
    File(path).writeAsBytesSync(archive.database());
    final database = sqlite3.open(path, mode: OpenMode.readOnly);
    try {
      database.execute('PRAGMA trusted_schema = OFF');
      database.execute('PRAGMA query_only = ON');
      database.createCollation(
        name: 'unicase',
        function: (a, b) =>
            (a ?? '').toLowerCase().compareTo((b ?? '').toLowerCase()),
      );
      return _readCollection(database, archive);
    } on SqliteException {
      throw const FormatException(
        'The Anki collection is unreadable or uses an unsupported schema.',
      );
    } finally {
      database.close();
    }
  } finally {
    folder.deleteSync(recursive: true);
  }
}

typedef _AnkiModel = ({FlashcardKind kind, int front, int back});

_AnkiModel? _model(int templates, List<String> fields, {required bool cloze}) {
  final normalized = fields.map((name) => name.toLowerCase()).toList();
  final front = normalized.indexOf(cloze ? 'text' : 'front');
  final back = normalized.indexOf(cloze ? 'back extra' : 'back');
  if (front < 0 ||
      back < 0 ||
      fields.length != 2 ||
      templates < 1 ||
      templates > 2) {
    return null;
  }
  return (
    kind: cloze
        ? FlashcardKind.cloze
        : templates == 2
        ? FlashcardKind.reverse
        : FlashcardKind.basic,
    front: front,
    back: back,
  );
}

AnkiImportPreview _readCollection(Database db, AnkiArchive archive) {
  final media = _PackagedMedia(archive);
  final dbTables = db
      .select(
        "SELECT name FROM sqlite_schema WHERE type = 'table' AND sql NOT LIKE 'CREATE VIRTUAL TABLE%'",
      )
      .map((row) => row['name'] as String)
      .toSet();
  const required = {'cards', 'notes', 'col'};
  if (!dbTables.containsAll(required)) {
    throw const FormatException(
      'The Anki collection is missing its notes or cards table.',
    );
  }
  final deckNames = <int, String>{};
  final models = <int, _AnkiModel>{};
  if (dbTables.containsAll({'decks', 'notetypes', 'fields', 'templates'})) {
    for (final row in db.select(
      'SELECT id, substr(name, 1, 200) AS name FROM decks LIMIT 10001',
    )) {
      deckNames[row['id'] as int] = (row['name'] as String).replaceAll(
        '\u001f',
        '::',
      );
    }
    final fieldNames = <int, List<String>>{};
    for (final row in db.select(
      'SELECT ntid, substr(name, 1, 200) AS name FROM fields ORDER BY ntid, ord LIMIT 10001',
    )) {
      (fieldNames[row['ntid'] as int] ??= []).add(row['name'] as String);
    }
    final templateCounts = {
      for (final row in db.select(
        'SELECT ntid, count(*) AS total FROM templates GROUP BY ntid LIMIT 10001',
      ))
        row['ntid'] as int: row['total'] as int,
    };
    for (final row in db.select('SELECT id FROM notetypes LIMIT 10001')) {
      final id = row['id'] as int;
      final fields = fieldNames[id] ?? [];
      final model = _model(
        templateCounts[id] ?? 0,
        fields,
        cloze: fields.any((name) => name.toLowerCase() == 'text'),
      );
      if (model != null) models[id] = model;
    }
  } else {
    final row = db
        .select(
          'SELECT substr(models, 1, 4194305) AS models, substr(decks, 1, 4194305) AS decks FROM col LIMIT 1',
        )
        .single;
    Map<String, dynamic> metadata(String key) {
      final text = row[key] as String;
      if (text.length > 4 * 1024 * 1024) {
        throw const FormatException('Anki collection metadata is too large.');
      }
      final decoded = jsonDecode(text);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Invalid Anki collection metadata.');
      }
      return decoded;
    }

    for (final value in metadata('decks').values) {
      if (value case {'id': int id, 'name': String name}) {
        deckNames[id] = name;
      }
    }
    for (final value in metadata('models').values) {
      if (value case {
        'id': int id,
        'type': int type,
        'flds': List fields,
        'tmpls': List templates,
      }) {
        final ordered =
            fields
                .whereType<Map>()
                .where(
                  (entry) => entry['ord'] is int && entry['name'] is String,
                )
                .toList()
              ..sort((a, b) => (a['ord'] as int).compareTo(b['ord'] as int));
        final model = _model(templates.length, [
          for (final field in ordered) field['name'] as String,
        ], cloze: type == 1);
        if (model != null) models[id] = model;
      }
    }
  }

  final destinations = <int, int>{};
  var split = false;
  final cards = db.select('SELECT nid, did FROM cards ORDER BY id LIMIT 50001');
  if (cards.length > 50000) {
    throw const FormatException(
      'Import at most 50,000 generated cards at once.',
    );
  }
  for (final row in cards) {
    final note = row['nid'] as int;
    final destination = row['did'] as int;
    if (destinations.putIfAbsent(note, () => destination) != destination) {
      split = true;
    }
  }

  final imported = <String, List<FlashcardNote>>{};
  var unsupported = 0;
  final rows = db.select(
    'SELECT id, substr(guid, 1, 161) AS guid, mid, substr(tags, 1, 8193) AS tags, substr(flds, 1, 131073) AS fields FROM notes ORDER BY id LIMIT 10001',
  );
  if (rows.length > 10000) {
    throw const FormatException(
      'Import at most 10,000 learning items at once.',
    );
  }
  for (final row in rows) {
    final model = models[row['mid']];
    final fields = row['fields'] as String;
    final guid = row['guid'] as String;
    final tags = (row['tags'] as String).trim();
    if (model == null ||
        fields.length > 131072 ||
        guid.isEmpty ||
        tags.length > 8192) {
      unsupported++;
      continue;
    }
    final separated = fields.split('\u001f');
    if (separated.length != 2) {
      unsupported++;
      continue;
    }
    final front = media.field(separated[model.front]);
    final back = media.field(separated[model.back]);
    final destination = deckNames[destinations[row['id']]] ?? 'Imported deck';
    try {
      final id = sha256.convert(utf8.encode(jsonEncode(['guid', guid])));
      final card = FlashcardNote(
        id: 'import_$id',
        kind: model.kind,
        prompt: front.text,
        answer: back.text,
        promptAssets: front.assets,
        answerAssets: back.assets,
        externalId: guid,
        tags: tags.split(RegExp(r'\s+')).where((tag) => tag.isNotEmpty),
      );
      (imported[destination] ??= []).add(card);
    } on FormatException {
      unsupported++;
    }
  }
  final warnings = [
    if (unsupported != 0)
      '$unsupported unsupported or invalid learning items were skipped.',
    if (split)
      'Cards from one learning item were found in several Anki decks. Their contents are grouped in the first deck.',
    if (media.unavailable.isNotEmpty)
      '${media.unavailable.length} external, missing or unsupported media references were skipped.',
    'Anki scheduling, custom templates and scripts are excluded. Supported fields are imported as text with local images and audio.',
  ];
  if (imported.isEmpty) {
    throw const FormatException(
      'No supported Basic, Reverse or Cloze items were found.',
    );
  }
  return AnkiImportPreview(imported, media.assets, warnings);
}

class _PackagedMedia {
  _PackagedMedia(this.archive)
    : _index = {
        for (final entry in archive.mediaIndex().entries)
          entry.value.name: (entry.key, entry.value),
      };

  final AnkiArchive archive;
  final Map<String, (String, AnkiMediaEntry)> _index;
  final assets = <String, Uint8List>{};
  final unavailable = <String>{};
  final _resolved = <String, String?>{};
  var _assetBudget = 48 * 1024 * 1024;

  String? _asset(String reference, String expectedKind) =>
      _resolved.putIfAbsent('$expectedKind:$reference', () {
        final uri = Uri.tryParse(reference);
        final name =
            uri != null &&
                !uri.hasScheme &&
                !uri.hasAuthority &&
                uri.pathSegments.length == 1
            ? uri.pathSegments.single
            : '';
        final original = _index[name];
        final format = MediaFormat.of(p.extension(name));
        if (original == null || format == null || format.kind != expectedKind) {
          unavailable.add(reference);
          return null;
        }
        final bytes = archive.media(
          original.$1,
          original.$2,
          remaining: _assetBudget,
        );
        if (bytes == null) {
          unavailable.add(reference);
          return null;
        }
        try {
          format.validate(bytes);
        } on FormatException {
          unavailable.add(reference);
          return null;
        }
        final path = 'assets/${sha256.convert(bytes)}.${format.extension}';
        assets.putIfAbsent(path, () {
          _assetBudget -= bytes.length;
          return bytes;
        });
        return path;
      });

  ({String text, List<String> assets}) field(String htmlField) {
    final output = StringBuffer();
    final referenced = <String>{};
    void attachment(String? name, String kind) {
      if (name != null && name.isNotEmpty && referenced.length < 32) {
        final path = _asset(name, kind);
        if (path != null) referenced.add(path);
      }
    }

    void text(String content) {
      output.write(
        content.replaceAllMapped(
          RegExp(r'\[sound:([^\]]+)\]', caseSensitive: false),
          (match) {
            attachment(match[1], 'audio');
            return '';
          },
        ),
      );
    }

    final pending = html.parseFragment(htmlField).nodes.reversed.toList();
    while (pending.isNotEmpty) {
      final node = pending.removeLast();
      if (node is html.Text) {
        text(node.data);
      } else if (node is html.Element) {
        final tag = node.localName;
        if (const {
          'script',
          'style',
          'iframe',
          'object',
          'embed',
          'svg',
          'textarea',
        }.contains(tag)) {
          continue;
        }
        if (tag == 'img') {
          attachment(node.attributes['src'], 'image');
        } else if (tag == 'audio' || tag == 'source') {
          attachment(node.attributes['src'], 'audio');
        }
        if (const {'br', 'div', 'p', 'li', 'tr'}.contains(tag) &&
            output.isNotEmpty) {
          output.writeln();
        }
        pending.addAll(node.nodes.reversed);
      }
    }
    return (text: output.toString().trim(), assets: referenced.toList());
  }
}
