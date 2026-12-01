import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:noter/data/flashcard_deck.dart';
import 'package:noter/data/flashcard_study.dart';
import 'package:noter/data/markdown_document.dart';
import 'package:noter/data/notebook.dart';
import 'package:noter/sync/notebook_sync.dart';

import 'sync_scenarios.dart' show MemoryRemote;

void main() {
  late LocalNotebookRepository a, b, c;
  late MemoryRemote remote;
  late Notebook note;

  Future<SyncReport> sync(LocalNotebookRepository device) =>
      NotebookSync(device, remote).run();

  Future<void> write(
    LocalNotebookRepository device,
    String answer,
    String? event,
  ) async {
    final reviews = event == null
        ? <FlashcardReview>[]
        : [
            FlashcardReview(
              event,
              'item:forward',
              DateTime.utc(2026, 12, 1, 10),
              fsrs.Rating.good,
            ),
          ];
    await device.save(
      (await device.list()).single,
      FlashcardDeck([
        FlashcardNote(
          id: 'item',
          kind: FlashcardKind.basic,
          prompt: 'Question',
          answer: answer,
        ),
      ], reviews: reviews).toDocument().encode(),
    );
  }

  Future<FlashcardDeck> read(
    LocalNotebookRepository device,
    Notebook note,
  ) async => FlashcardDeck.fromDocument(
    MarkdownDocument.decode(await device.load(note.id)),
  );

  Future<void> publishBoth() async {
    remote.frozenList = await remote.list();
    try {
      await sync(a);
      await sync(b);
    } finally {
      remote.frozenList = null;
    }
  }

  setUp(() async {
    final root = await Directory.systemTemp.createTemp('noter-flashcard-sync-');
    addTearDown(() => root.delete(recursive: true));
    a = LocalNotebookRepository(Directory('${root.path}/a'));
    b = LocalNotebookRepository(Directory('${root.path}/b'));
    c = LocalNotebookRepository(Directory('${root.path}/c'));
    remote = MemoryRemote();
    note = await createFlashcardDeck(a, 'Study');
    await write(a, 'Original answer', null);
    await sync(a);
    await sync(b);
  });

  test(
    'parallel reviews and the sole edit converge without conflict copies',
    () async {
      await write(a, 'Revised answer', 'tablet-review');
      await write(b, 'Original answer', 'laptop-review');
      await publishBoth();
      expect((await sync(b)).conflicts, 0);
      await sync(a);
      await sync(c);
      for (final device in [a, b, c]) {
        expect((await device.list()).single.id, note.id);
        final deck = await read(device, note);
        expect(deck.notes.single.answer, 'Revised answer');
        expect(deck.reviews.map((event) => event.id), [
          'laptop-review',
          'tablet-review',
        ]);
      }
      final previous = remote.revisions.length;
      await sync(a);
      await sync(b);
      expect(remote.revisions.length, previous);
    },
  );

  test(
    'a rating from an outdated open deck cannot overwrite recent edits',
    () async {
      final old = (await a.list()).single;
      final previous = await a.load(note.id);
      await write(a, 'A saved correction', 'existing-review');
      final change = a.saveFlashcardDeck(old, previous, previous: previous);
      await expectLater(change, throwsFormatException);
      final saved = await read(a, note);
      expect(saved.notes.single.answer, 'A saved correction');
      expect(saved.reviews.single.id, 'existing-review');
    },
  );

  test(
    'two different card edits keep both versions and retain the reviews',
    () async {
      await write(a, 'Tablet answer', 'tablet-review');
      await write(b, 'Laptop answer', 'laptop-review');
      await publishBoth();
      expect((await sync(a)).conflicts, 1);
      await sync(b);
      for (final device in [a, b]) {
        final decks = await device.list();
        expect(decks, hasLength(2));
        expect(decks.every((deck) => deck.isFlashcardDeck), isTrue);
        final original = await read(device, note);
        expect(original.reviews.map((event) => event.id), [
          'laptop-review',
          'tablet-review',
        ]);
        final copy = await read(
          device,
          decks.singleWhere((deck) => deck.id != note.id),
        );
        expect(
          {copy.notes.single.answer, original.notes.single.answer},
          {'Tablet answer', 'Laptop answer'},
        );
        expect(copy.reviews, hasLength(1));
      }
    },
  );
}
