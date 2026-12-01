import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:noter/data/flashcard_deck.dart';
import 'package:noter/data/flashcard_study.dart';
import 'package:noter/data/knowledge.dart';
import 'package:noter/data/library_backup.dart';
import 'package:noter/data/markdown_document.dart';
import 'package:noter/data/notebook.dart';

void main() {
  test(
    'restoring a library reconnects card sources to the restored copies',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'noter-deck-restore-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final repository = LocalNotebookRepository(directory);
      final source = await repository.create(
        'Original notes',
        MarkdownDocument('Background').encode(),
        paper: 'markdown',
      );
      final deck = await createFlashcardDeck(
        repository,
        'Study',
        notes: [
          FlashcardNote(
            id: 'item',
            kind: FlashcardKind.basic,
            prompt: 'Question',
            answer: 'Answer',
            source: FlashcardSource(source.id, 'line=1'),
          ),
        ],
      );
      final store = LibraryBackup(repository);
      final restored = await store.restore(await store.snapshot());
      final copy = restored.singleWhere((note) => note.isFlashcardDeck);
      final sourceCopy = restored.singleWhere((note) => !note.isFlashcardDeck);
      final (_, restoredDeck) = await decodeFlashcardDeck(
        await repository.load(copy.id),
      );
      final (_, originalDeck) = await decodeFlashcardDeck(
        await repository.load(deck.id),
      );
      expect(copy.id, isNot(deck.id));
      expect(restoredDeck.notes.single.source!.noteId, sourceCopy.id);
      expect(restoredDeck.notes.single.source!.anchor, 'line=1');
      expect(originalDeck.notes.single.source!.noteId, source.id);
    },
  );

  test('reverse cards keep independent IDs after editing the contents', () {
    FlashcardNote reverse(String answer) => FlashcardNote(
      id: 'item',
      kind: FlashcardKind.reverse,
      prompt: 'Question',
      answer: answer,
    );
    final first = reverse('Answer').cards;
    final edited = reverse('Updated').cards;
    expect(first.map((card) => card.id), ['item:forward', 'item:reverse']);
    expect(edited.map((card) => card.id), first.map((card) => card.id));
    expect(edited.last.prompt, 'Updated');
    expect(edited.last.answer, 'Question');
  });

  test('same-group clozes hide together, with separate cards per group', () {
    final cloze = FlashcardNote(
      id: 'cloze',
      kind: FlashcardKind.cloze,
      prompt:
          '{{c1::Rome::city}} is in {{c1::Italy}}. {{c2::Tiber}} flows there.',
      answer: '',
    );
    expect(cloze.cards.map((card) => card.id), [
      'cloze:cloze:1',
      'cloze:cloze:2',
    ]);
    expect(cloze.cards.first.prompt, '[city] is in […]. Tiber flows there.');
    expect(cloze.cards.last.prompt, 'Rome is in Italy. […] flows there.');
    expect(cloze.cards.first.answer, 'Rome is in Italy. Tiber flows there.');
    expect(
      () => FlashcardNote(
        id: 'nested',
        kind: FlashcardKind.cloze,
        prompt: '{{c1:: {{c2::nested}} }}',
        answer: '',
      ),
      throwsFormatException,
    );
  });

  test('cloze generation is bounded before rendering card faces', () {
    expect(
      () => FlashcardNote(
        id: 'cloze',
        kind: FlashcardKind.cloze,
        prompt: List.generate(33, (i) => '{{c${i + 1}::text}}').join(' '),
        answer: '',
      ),
      throwsFormatException,
    );
  });

  test(
    'FSRS review replay is time-ordered, deterministic and isolated by card',
    () {
      final start = DateTime.utc(2026, 12, 1, 10);
      final again = FlashcardReview(
        'again',
        'item:forward',
        start,
        fsrs.Rating.again,
      );
      final good = FlashcardReview(
        'good',
        'item:forward',
        start.add(const Duration(minutes: 2)),
        fsrs.Rating.good,
      );
      final study = FlashcardStudy([good, again]);
      expect(study.due('item:reverse'), isNull);
      expect(
        study.due('item:forward'),
        FlashcardStudy([again, good]).due('item:forward'),
      );
      final due = study.due('item:forward');
      final at = start.add(const Duration(days: 1));
      expect(
        study
            .preview('item:forward', fsrs.Rating.again, at)
            .isBefore(study.preview('item:forward', fsrs.Rating.easy, at)),
        isTrue,
      );
      expect(study.due('item:forward'), due);
    },
  );

  test('rating undo preserves review history and replays after reload', () {
    final at = DateTime.utc(2026, 12, 1);
    final first = FlashcardReview('first', 'item', at, fsrs.Rating.again);
    final second = FlashcardReview(
      'second',
      'item',
      at.add(const Duration(minutes: 2)),
      fsrs.Rating.good,
    );
    final other = FlashcardReview('other', 'reverse', at, fsrs.Rating.easy);
    final undo = FlashcardReview.undo(
      'undo',
      at.add(const Duration(minutes: 3)),
      second,
    );
    final deck = FlashcardDeck([], reviews: [undo, second, other, first]);
    final reloaded = FlashcardDeck.fromDocument(deck.toDocument());
    expect(reloaded.reviews.map((event) => event.toJson()), [
      undo.toJson(),
      second.toJson(),
      other.toJson(),
      first.toJson(),
    ]);
    final expected = FlashcardStudy([first, other]);
    final schedule = FlashcardStudy(reloaded.reviews);
    expect(schedule.due('item'), expected.due('item'));
    expect(schedule.due('reverse'), expected.due('reverse'));
    expect(
      schedule.due('item'),
      isNot(FlashcardStudy([first, second]).due('item')),
    );
  });

  test(
    'global search returns the matching learning item with a stable anchor',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'noter-deck-search-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final repository = LocalNotebookRepository(directory);
      final note = await createFlashcardDeck(repository, 'Botany');
      Future<void> write(String answer) => repository.save(
        note,
        FlashcardDeck([
          FlashcardNote(
            id: 'metabolism',
            kind: FlashcardKind.basic,
            prompt: 'How do plants store energy?',
            answer: answer,
          ),
        ]).toDocument().encode(),
      );
      await write('Through photosynthesis.');
      const query = KnowledgeView('Search', query: 'PHOTOSYNTHESIS');
      final cold = await KnowledgeStore(repository).scan(query);
      expect(cold.hits.single.anchor, 'card=metabolism');
      expect(cold.hits.single.note.id, note.id);
      final warm = await KnowledgeStore(
        LocalNotebookRepository(directory),
      ).scan(query);
      expect(warm.hits.single.snippet, 'Through photosynthesis.');
      await write('Through the production of glucose.');
      expect((await KnowledgeStore(repository).scan(query)).hits, isEmpty);
    },
  );

  test(
    'native archive roundtrip keeps the card asset during Markdown pruning',
    () async {
      final directory = await Directory.systemTemp.createTemp('notixer-deck-');
      addTearDown(() => directory.delete(recursive: true));
      final repository = LocalNotebookRepository(directory);
      final note = await createFlashcardDeck(repository, 'Study');
      expect(note.isFlashcardDeck, isTrue);
      final item = FlashcardNote(
        id: 'content',
        kind: FlashcardKind.basic,
        prompt: '質問',
        answer: 'Antwort',
        source: const FlashcardSource('source', 'page=2'),
      );
      await repository.save(
        note,
        await encodeMarkdownAsync(
          FlashcardDeck([item]).toDocument(),
          removeOrphanedAssets: true,
        ),
      );
      final copied = await repository.importArchive(
        await repository.exportArchive(note),
      );
      expect(copied.id, isNot(note.id));
      expect(copied.isFlashcardDeck, isTrue);
      final roundtrip = FlashcardDeck.fromDocument(
        MarkdownDocument.decode(await repository.load(copied.id)),
      );
      expect(roundtrip.notes.single.toJson(), item.toJson());
    },
  );
}
