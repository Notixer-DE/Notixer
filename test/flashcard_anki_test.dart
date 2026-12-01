import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noter/data/anki_archive.dart';
import 'package:noter/data/anki_export.dart';
import 'package:noter/data/anki_import.dart';
import 'package:noter/data/flashcard_deck.dart';
import 'package:noter/data/markdown_document.dart';

void main() {
  test(
    'legacy package roundtrip preserves content, media and variants',
    () async {
      final png = base64.decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a66QAAAAASUVORK5CYII=',
      );
      final path = 'assets/${sha256.convert(png)}.png';
      final deck = FlashcardDeck(
        [
          FlashcardNote(
            id: 'reverse',
            externalId: 'original-anki-guid',
            kind: FlashcardKind.reverse,
            prompt: 'Frage & "質問"',
            answer: 'First line\nSecond line',
            tags: ['language'],
            answerAssets: [path],
          ),
          FlashcardNote(
            id: 'cloze',
            kind: FlashcardKind.cloze,
            prompt: 'Two {{c1::groups}}: {{c3::Rome}}',
            answer: 'Extra',
          ),
        ],
        assets: {path: png},
      );
      final encoded = await writeAnkiPackage('Languages', deck);
      final decoded = await readAnkiPackage(encoded);
      final items = decoded.decks['Languages']!;
      final reverse = items.firstWhere(
        (note) => note.kind == FlashcardKind.reverse,
      );
      expect(reverse.externalId, 'original-anki-guid');
      expect(reverse.tags, ['language']);
      expect(reverse.prompt, 'Frage & "質問"');
      expect(reverse.answer, 'First line\nSecond line');
      expect(reverse.cards.last.promptAssets, [path]);
      final cloze = items.firstWhere(
        (note) => note.kind == FlashcardKind.cloze,
      );
      expect(cloze.cards, hasLength(2));
      expect(cloze.cards.last.answer, endsWith('Extra'));
      expect(decoded.assets[path], png);
      final native = await encodeMarkdownAsync(
        FlashcardDeck(items, assets: decoded.assets).toDocument(),
        removeOrphanedAssets: true,
      );
      expect(
        FlashcardDeck.fromDocument(
          MarkdownDocument.decode(native),
        ).assets[path],
        png,
      );
    },
  );

  test(
    'Anki package rejects paths and unknown versions before reading media',
    () {
      Uint8List pack(String name, List<int> content) =>
          ZipEncoder().encodeBytes(
            Archive()
              ..addFile(
                ArchiveFile('collection.anki2', 100, List.filled(100, 0)),
              )
              ..addFile(ArchiveFile(name, content.length, content)),
          );
      expect(
        () => AnkiArchive.open(pack('../ignored', [0])),
        throwsFormatException,
      );
      expect(
        () => AnkiArchive.open(pack('meta', [8, 77])),
        throwsFormatException,
      );
    },
  );
}
