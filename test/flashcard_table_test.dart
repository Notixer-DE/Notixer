import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noter/data/flashcard_deck.dart';
import 'package:noter/data/flashcard_table.dart';

void main() {
  for (final tabs in [false, true]) {
    test(
      '${tabs ? 'TSV' : 'CSV'} keeps Unicode, quotes and multiline fields',
      () async {
        final cards = [
          FlashcardNote(
            id: 'existing',
            externalId: '0001',
            kind: FlashcardKind.reverse,
            prompt: 'Frage, "質問"\nsecond line',
            answer: 'First\tsecond\n📝',
            hint: 'Hint',
            tags: ['language', 'important'],
          ),
          FlashcardNote(
            id: 'cloze',
            kind: FlashcardKind.cloze,
            prompt: 'Capital: {{c1::Rome::city}}',
            answer: '',
          ),
        ];
        final bytes = await FlashcardTable.write(cards, tabs: tabs);
        final parsed = await FlashcardTable.read(
          utf8.encode('\uFEFF${utf8.decode(bytes)}'),
        );
        final imported = parsed.items(
          hasHeader: true,
          columns: parsed.detectedColumns(),
        );
        expect(imported.first.prompt, cards.first.prompt);
        expect(imported.first.answer, cards.first.answer);
        expect(imported.first.tags, cards.first.tags);
        expect(imported.first.kind, FlashcardKind.reverse);
        expect(imported.first.externalId, '0001');
        expect(imported.last.cards.single.prompt, 'Capital: [city]');
        expect(imported.last.externalId, 'cloze');
      },
    );
  }

  test(
    'duplicates skip by default, update the original ID, or create a copy',
    () async {
      final old = FlashcardNote(
        id: 'original',
        externalId: 'xyz',
        kind: FlashcardKind.basic,
        prompt: 'Original prompt',
        answer: 'Answer',
        source: const FlashcardSource('source', 'page=2'),
      );
      final table = await FlashcardTable.read(
        utf8.encode('guid;front;back\nxyz;New question;New answer'),
      );
      final imported = table.items(
        hasHeader: true,
        columns: table.detectedColumns(),
      );
      final skipped = mergeFlashcardTable(
        [old],
        imported,
        FlashcardDuplicates.skip,
      );
      expect(skipped.skipped, 1);
      expect(skipped.notes.single, old);
      final updated = await previewFlashcardTableImport(
        table,
        [old],
        table.detectedColumns(),
        header: true,
        duplicates: FlashcardDuplicates.update,
      );
      expect(updated.updated, 1);
      expect(updated.notes.single.cards.single.id, old.cards.single.id);
      expect(updated.notes.single.source!.anchor, 'page=2');
      expect(updated.notes.single.prompt, 'New question');
      final copy = mergeFlashcardTable(
        [old],
        imported,
        FlashcardDuplicates.copy,
      );
      expect(copy.added, 1);
      expect(copy.notes.last.id, isNot(old.id));
      expect(copy.notes.last.externalId, isNull);
    },
  );

  test('rejects invalid mapping and binary files', () async {
    await expectLater(
      FlashcardTable.read(utf8.encode('a\u0000,b')),
      throwsFormatException,
    );
    final table = await FlashcardTable.read(utf8.encode('Question,Answer'));
    expect(
      () => table.items(
        hasHeader: false,
        columns: {FlashcardColumn.prompt: 0, FlashcardColumn.answer: 0},
      ),
      throwsFormatException,
    );
  });
}
