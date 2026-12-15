import 'dart:io';
import 'dart:typed_data';
import 'package:dart_pdf_editor/dart_pdf_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:noter/data/document_session.dart';
import 'package:noter/data/flashcard_deck.dart';
import 'package:noter/data/flashcard_profile.dart';
import 'package:noter/data/flashcard_study.dart';
import 'package:noter/data/learning.dart';
import 'package:noter/data/markdown_document.dart';
import 'package:noter/data/notebook.dart';
import 'package:noter/data/paper.dart';
import 'package:noter/editor/operations.dart';
import 'package:noter/ui/editor.dart';
import 'package:noter/ui/editor_pane.dart';
import 'package:noter/ui/document_workspace.dart';
import 'package:noter/ui/flashcard_deck_page.dart';
import 'package:noter/ui/study_page.dart';
import 'package:noter/ui/workspace_today.dart';
import 'package:pdf_document/pdf_document.dart'
    show PdfAnnotationEditing, PdfRect;

import 'widget_test.dart' show settleFileIo;

Future<void> waitStudyIo(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 200; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 30));
    if (done()) {
      await tester.pumpAndSettle();
      return;
    }
  }
  fail('Study operation did not complete.');
}

class _CountingRepository extends LocalNotebookRepository {
  _CountingRepository(super.directory);

  int loads = 0;

  @override
  Future<Uint8List> load(String id) {
    loads++;
    return super.load(id);
  }
}

void main() {
  late Directory root;
  late LocalNotebookRepository repo;
  late DocumentSession session;
  var disposed = false;
  final now = DateTime.utc(2026, 1, 1, 12);

  setUp(() async {
    disposed = false;
    root = await Directory.systemTemp.createTemp('noter-study-ui-');
    repo = LocalNotebookRepository(root);
    final bytes = await createPaper('blank');
    final note = await repo.create('Lecture', bytes);
    session = DocumentSession(
      note,
      bytes,
      repo,
      preferencesStore: PdfMemoryPreferencesStore(),
      clock: () => now,
      autosaveDelay: const Duration(days: 1),
      checkpointInterval: const Duration(days: 1),
    );
    await session.preferences.ready;
    session.editing.insertPagesFromBytes(await createPaper('blank'));
    addTape(session.editing, 1, const PdfRect(50, 500, 230, 560));
    await session.save();
  });
  tearDown(() async {
    if (!disposed) session.dispose();
    // Each test waits for its I/O before unmounting. Do not await a Future
    // created in the widget's fake-clock zone from this real-clock teardown.
    await root.delete(recursive: true);
  });

  testWidgets('Study navigation offers shuffled practice without saving', (
    tester,
  ) async {
    final seed = await tester.runAsync(() async {
      final note = await createFlashcardDeck(repo, 'Practice deck');
      final bytes = FlashcardDeck(
        [
          for (final id in ['alpha', 'beta', 'paused'])
            FlashcardNote(
              id: id,
              kind: FlashcardKind.basic,
              prompt: 'Question $id',
              answer: 'Answer $id',
            ),
        ],
        reviews: [
          for (final id in ['alpha', 'beta'])
            FlashcardReview(
              'rating-$id',
              '$id:forward',
              DateTime.now().toUtc(),
              fsrs.Rating.easy,
            ),
          FlashcardReview.control(
            'pause',
            'paused:forward',
            now,
            FlashcardCardAction.pause,
          ),
        ],
      ).toDocument().encode();
      return (await repo.save(note, bytes), bytes);
    });
    final (note, originalBytes) = seed!;
    await tester.pumpWidget(
      MaterialApp(home: DocumentWorkspace(repository: repo)),
    );
    final study = find.byKey(const ValueKey('workspace-study'));
    await settleFileIo(
      tester,
      () => find.text('Due to-dos').evaluate().isNotEmpty,
    );
    if (study.evaluate().isEmpty) {
      await tester.tap(find.byKey(const ValueKey('workspace-more')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('more-study')));
    } else {
      await tester.tap(study);
    }
    final freeStudy = find.widgetWithText(OutlinedButton, 'Free study');
    await settleFileIo(tester, () => freeStudy.evaluate().isNotEmpty);
    await tester.tap(freeStudy);
    final dialog = find.byType(AlertDialog);
    final seen = <String>{};
    for (final advance in ['Next card', 'Done']) {
      await tester.pumpAndSettle();
      final prompts = tester
          .widgetList<SelectableText>(
            find.descendant(of: dialog, matching: find.byType(SelectableText)),
          )
          .map((text) => text.data)
          .toList();
      expect(prompts, hasLength(1));
      expect(seen.add(prompts.single!), isTrue);
      await tester.tap(find.text('Reveal answer'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Hard ·'), findsNothing);
      await tester.tap(find.text(advance));
    }
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
    expect(seen, {'Question alpha', 'Question beta'});
    expect(await tester.runAsync(() => repo.load(note.id)), originalBytes);
    await tester.pumpWidget(const SizedBox.shrink());
    var flushed = false;
    repo.flush().then((_) => flushed = true);
    await settleFileIo(tester, () => flushed);
  });

  for (final fromDeck in [false, true]) {
    testWidgets(
      '${fromDeck ? 'deck' : 'workspace'} repeats a hard card after the other due cards',
      (tester) async {
        final seed = await tester.runAsync(() async {
          await session.rateTape(session.tapes.single.id, ReviewRating.known);
          final note = await createFlashcardDeck(repo, 'Short deck');
          final bytes = FlashcardDeck([
            for (final id in ['first', 'second'])
              FlashcardNote(
                id: id,
                kind: FlashcardKind.basic,
                prompt: '$id question',
                answer: '$id answer',
              ),
          ]).toDocument().encode();
          return (await repo.save(note, bytes), bytes);
        });
        final (note, bytes) = seed!;
        await tester.pumpWidget(
          MaterialApp(
            home: fromDeck
                ? FlashcardDeckPage(note: note, bytes: bytes, repository: repo)
                : StudyPage(repository: repo, clock: () => now),
          ),
        );
        final start = find.text(
          fromDeck ? 'Study due cards' : 'first question',
        );
        await waitStudyIo(tester, () => start.evaluate().isNotEmpty);
        await tester.tap(start);
        Finder question(String id) => find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('$id question'),
        );
        Future<void> rate(String id, String label) async {
          await waitStudyIo(tester, () => question(id).evaluate().isNotEmpty);
          await tester.tap(find.text('Reveal answer'));
          await tester.pumpAndSettle();
          await tester.tap(find.textContaining('$label ·'));
        }

        await rate('first', 'Hard');
        await rate('second', 'Easy');
        await waitStudyIo(
          tester,
          () => question('first').evaluate().isNotEmpty,
        );
        expect(find.text('Repeat card'), findsOneWidget);
        await tester.tap(find.text('Finish'));
        await waitStudyIo(
          tester,
          () => find.byType(AlertDialog).evaluate().isEmpty,
        );
        final stored = await tester.runAsync(
          () async => FlashcardDeck.fromDocument(
            MarkdownDocument.decode(await repo.load(note.id)),
          ),
        );
        expect(stored!.reviews.map((event) => event.rating), [
          fsrs.Rating.hard,
          fsrs.Rating.easy,
        ]);
        final first = stored.reviews.first;
        expect(
          FlashcardStudy(stored.reviews).due(first.cardId)!.isAfter(first.at),
          isTrue,
        );
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('a saved rating advances to the next due cover in the note', (
    tester,
  ) async {
    final first = session.tapes.single.id;
    addTape(session.editing, 0, const PdfRect(50, 400, 230, 460));
    await tester.runAsync(() => session.save());
    final key = GlobalKey<EditorPaneState>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EditorPane(
            key: key,
            session: session,
            active: true,
            split: false,
            onActivate: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final opening = key.currentState!.beginReview(first);
    await tester.pumpAndSettle();
    await opening;
    await tester.tap(find.text('Reveal answer'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remembered'));
    await waitStudyIo(
      tester,
      () =>
          !session.saving &&
          !session.dirty &&
          key.currentState!.viewer.currentPage == 0,
    );
    expect(session.note.learning.schedule(first)!.count, 1);
    expect(session.dueTapes.length, 1);
    expect(find.text('Reveal answer'), findsOneWidget);
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Remembered'))
          .onPressed,
      isNull,
    );
    await tester.pumpWidget(const SizedBox());
    session.dispose();
    disposed = true;
  });

  testWidgets(
    'learning controls require reveal and share progress, not reveal state',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final left = GlobalKey<EditorPaneState>();
      final right = GlobalKey<EditorPaneState>();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Row(
              children: [
                Expanded(
                  child: EditorPane(
                    key: left,
                    session: session,
                    active: true,
                    split: true,
                    showChrome: false,
                    onActivate: () {},
                  ),
                ),
                Expanded(
                  child: EditorPane(
                    key: right,
                    session: session,
                    active: false,
                    split: true,
                    showChrome: false,
                    onActivate: () {},
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final id = session.tapes.single.id;
      final leftReview = left.currentState!.beginReview(id);
      final rightReview = right.currentState!.beginReview(id);
      // Page commands animate; advance the fake clock before awaiting them.
      await tester.pumpAndSettle();
      await Future.wait([leftReview, rightReview]);
      await tester.pumpAndSettle();
      final leftPane = find.byKey(left), rightPane = find.byKey(right);
      Finder button(Finder pane, String text) => find.descendant(
        of: pane,
        matching: find.widgetWithText(TextButton, text),
      );
      expect(
        tester.widget<TextButton>(button(leftPane, 'Remembered')).onPressed,
        isNull,
      );
      await tester.tap(button(leftPane, 'Reveal answer'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextButton>(button(leftPane, 'Remembered')).onPressed,
        isNotNull,
      );
      expect(
        tester.widget<TextButton>(button(rightPane, 'Remembered')).onPressed,
        isNull,
      );
      final revision = session.editing.revisionId;
      await tester.tap(button(leftPane, 'Remembered'));
      await tester.pump();
      await waitStudyIo(tester, () => !session.saving && !session.dirty);
      expect(session.note.learning.schedule(id)!.count, 1);
      expect(session.editing.revisionId, revision);
      expect(
        tester.widget<TextButton>(button(rightPane, 'Remembered')).onPressed,
        isNull,
      );
      expect(find.textContaining('1 rating'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      session.dispose();
      disposed = true;
    },
  );

  testWidgets('legacy cover opacity is repaired and excluded from restyling', (
    tester,
  ) async {
    final tape = session.tapes.single;
    final editing = session.editing;
    editing.selectAnnotation(tape.page, tape.index);
    expect(editing.restyleSelected(opacity: .8), isFalse);
    editing.clearAnnotationSelection();
    final original = editing.document.page(tape.page).annotations[tape.index];
    expect(original.appearanceOpacity, 0);
    editing.apply(
      (pdf) => pdf.restyleAnnotation(tape.page, original, opacity: .8),
    );
    expect(
      editing.document
          .page(tape.page)
          .annotations[tape.index]
          .appearanceOpacity,
      .8,
    );
    final key = GlobalKey<EditorPaneState>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EditorPane(
            key: key,
            session: session,
            active: true,
            split: false,
            onActivate: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    key.currentState!.toggleLearning();
    await tester.pumpAndSettle();
    expect(session.tapes.single.id, tape.id);
    expect(
      editing.document
          .page(tape.page)
          .annotations[tape.index]
          .appearanceOpacity,
      0,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    session.dispose();
    disposed = true;
  });

  testWidgets(
    'due queue opens the exact original note, page and hidden target',
    (tester) async {
      tester.view.physicalSize = const Size(420, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final id = session.tapes.single.id;
      await tester.pumpWidget(
        MaterialApp(
          home: StudyPage(repository: repo, clock: () => now),
        ),
      );
      await waitStudyIo(
        tester,
        () => find.text('Lecture · Page 2').evaluate().isNotEmpty,
      );
      expect(find.textContaining('1 review due'), findsOneWidget);
      await tester.tap(find.text('Lecture · Page 2'));
      await waitStudyIo(
        tester,
        () =>
            find.text('Reveal answer').evaluate().isNotEmpty &&
            tester
                    .state<EditorPaneState>(find.byType(EditorPane))
                    .viewer
                    .currentPage ==
                1,
      );
      final editor = tester.widget<EditorPage>(find.byType(EditorPage));
      expect(editor.note.id, session.note.id);
      expect(editor.initialPage, 1);
      expect(editor.initialTapeId, id);
      expect(find.text('Reveal answer'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'the mixed queue advances to the PDF and can undo the card rating',
    (tester) async {
      final deck = await tester.runAsync(() async {
        final note = await createFlashcardDeck(repo, 'Biology');
        return repo.save(
          note,
          FlashcardDeck([
            FlashcardNote(
              id: 'flashcard',
              kind: FlashcardKind.basic,
              prompt: 'Which pigment absorbs light?',
              answer: 'Chlorophyll',
            ),
          ]).toDocument().encode(),
        );
      });
      await tester.pumpWidget(
        MaterialApp(
          home: StudyPage(repository: repo, clock: () => now),
        ),
      );
      final question = find.text('Which pigment absorbs light?');
      await waitStudyIo(tester, () => question.evaluate().isNotEmpty);
      expect(find.textContaining('2 reviews due'), findsOneWidget);
      await tester.tap(question);
      final reveal = find.widgetWithText(FilledButton, 'Reveal answer');
      await waitStudyIo(tester, () => reveal.evaluate().isNotEmpty);
      expect(find.text('Chlorophyll'), findsNothing);
      await tester.tap(reveal);
      await tester.pumpAndSettle();
      expect(find.text('Chlorophyll'), findsOneWidget);
      await tester.tap(find.textContaining('Good ·'));
      await waitStudyIo(
        tester,
        () => find.text('Reveal answer').evaluate().isNotEmpty,
      );
      final editor = tester.widget<EditorPage>(find.byType(EditorPage));
      expect(editor.initialTapeId, session.tapes.single.id);
      final deckId = deck!.id;
      final saved = await tester.runAsync(
        () async => FlashcardDeck.fromDocument(
          MarkdownDocument.decode(await repo.load(deckId)),
        ),
      );
      final rating = saved!.reviews.single;
      expect(rating.rating, fsrs.Rating.good);
      await tester.runAsync(() async {
        final latest = (await repo.list()).singleWhere(
          (doc) => doc.id == deckId,
        );
        await repo.save(
          latest,
          FlashcardDeck([
            FlashcardNote(
              id: 'flashcard',
              kind: FlashcardKind.basic,
              prompt: 'Which pigment absorbs light?',
              answer: 'Chlorophyll a',
            ),
          ], reviews: saved.reviews).toDocument().encode(),
        );
      });
      await tester.tap(find.byTooltip('Back to library'));
      final undo = find.byTooltip('Undo last card rating');
      final undoButton = find.widgetWithIcon(IconButton, Icons.undo);
      await waitStudyIo(
        tester,
        () =>
            undo.evaluate().isNotEmpty &&
            tester.widget<IconButton>(undoButton).onPressed != null,
      );
      await tester.tap(undo);
      await waitStudyIo(tester, () => question.evaluate().isNotEmpty);
      expect(undo, findsNothing);
      final restored = await tester.runAsync(
        () async => FlashcardDeck.fromDocument(
          MarkdownDocument.decode(await repo.load(deckId)),
        ),
      );
      expect(restored!.notes.single.answer, 'Chlorophyll a');
      expect(restored.reviews, hasLength(2));
      expect(restored.reviews.last.undoes, rating.id);
      expect(FlashcardStudy(restored.reviews).due(rating.cardId), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'study continues on the same PDF page without rebuilding the editor',
    (tester) async {
      addTape(session.editing, 1, const PdfRect(50, 400, 230, 460));
      await tester.runAsync(() => session.save());
      await tester.pumpWidget(
        MaterialApp(
          home: StudyPage(repository: repo, clock: () => now),
        ),
      );
      await waitStudyIo(
        tester,
        () => find.text('Lecture · Page 2').evaluate().length == 2,
      );
      await tester.tap(find.text('Lecture · Page 2').first);
      await waitStudyIo(
        tester,
        () => find.text('Reveal answer').evaluate().isNotEmpty,
      );
      final editor = tester.state(find.byType(EditorPage));
      await tester.tap(find.text('Reveal answer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remembered'));
      await waitStudyIo(
        tester,
        () => find.textContaining('Review 2 of 2').evaluate().isNotEmpty,
      );
      expect(tester.state(find.byType(EditorPage)), same(editor));
      expect(find.text('Reveal answer'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'global study queue continues to another note after a saved rating',
    (tester) async {
      final other = await tester.runAsync(() async {
        final bytes = await createPaper('blank');
        final note = await repo.create('Second subject', bytes);
        final otherSession = DocumentSession(
          note,
          bytes,
          repo,
          preferencesStore: PdfMemoryPreferencesStore(),
          autosaveDelay: const Duration(days: 1),
          checkpointInterval: const Duration(days: 1),
        );
        await otherSession.ready;
        addTape(otherSession.editing, 0, const PdfRect(60, 500, 200, 560));
        await otherSession.save();
        final saved = otherSession.note;
        otherSession.dispose();
        return saved;
      });
      await tester.pumpWidget(
        MaterialApp(
          home: StudyPage(repository: repo, clock: () => now),
        ),
      );
      await waitStudyIo(
        tester,
        () => find.text('Lecture · Page 2').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Lecture · Page 2'));
      await waitStudyIo(
        tester,
        () => find.text('Reveal answer').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Reveal answer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remembered'));
      await waitStudyIo(tester, () {
        final editors = find.byType(EditorPage).evaluate();
        return editors.length == 1 &&
            (editors.single.widget as EditorPage).note.id == other!.id;
      });
      expect(find.text('Reveal answer'), findsOneWidget);
      final notes = await tester.runAsync(repo.list);
      expect(
        notes!
            .singleWhere((n) => n.id == session.note.id)
            .learning
            .events
            .length,
        1,
      );
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Today shows items as they become due without reopening their files',
    (tester) async {
      final todayRepository = _CountingRepository(root);
      await tester.runAsync(() async {
        await session.rateTape(session.tapes.single.id, ReviewRating.again);
        final note = await createFlashcardDeck(repo, 'Vocabulary');
        await repo.save(
          note,
          FlashcardDeck(
            [
              FlashcardNote(
                id: 'item',
                kind: FlashcardKind.basic,
                prompt: 'Question',
                answer: 'Answer',
              ),
              FlashcardNote(
                id: 'later',
                kind: FlashcardKind.basic,
                prompt: 'Question for the next study day',
                answer: 'Other answer',
              ),
            ],
            reviews: [
              FlashcardReview('first', 'item:forward', now, fsrs.Rating.again),
            ],
            profile: FlashcardProfile.fromJson({
              ...FlashcardProfile.standard.toJson(),
              'newPerDay': 1,
            }),
          ).toDocument().encode(),
        );
      });
      var clock = now;
      await tester.pumpWidget(
        MaterialApp(
          home: WorkspaceToday(
            repository: todayRepository,
            current: true,
            revision: 0,
            recentIds: const [],
            onOpen: (_) {},
            onCreateFile: () {},
            onImportFile: () {},
            onTasks: () {},
            onStudy: () async {},
            onJournal: ({required addEntry}) {},
            onChangeTask: (_) async {},
            changeDocumentTask: (_) async => null,
            reviewClock: () => clock,
          ),
        ),
      );
      await waitStudyIo(
        tester,
        () => find.text('0 reviews due').evaluate().isNotEmpty,
      );
      final loads = todayRepository.loads;
      expect(loads, greaterThanOrEqualTo(2));
      clock = now.add(const Duration(minutes: 1));
      await tester.pump(const Duration(minutes: 1));
      await tester.pumpAndSettle();
      expect(find.text('1 review due'), findsOneWidget);
      clock = now.add(const Duration(minutes: 10));
      await tester.pump(const Duration(minutes: 1));
      await tester.pumpAndSettle();
      expect(find.text('2 reviews due'), findsOneWidget);
      final local = clock.toLocal();
      clock = DateTime(local.year, local.month, local.day + 1);
      await tester.pump(const Duration(minutes: 1));
      await tester.pumpAndSettle();
      expect(find.text('3 reviews due'), findsOneWidget);
      expect(todayRepository.loads, loads);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'future and deleted tasks are not due; refresh observes newly due tasks',
    (tester) async {
      await tester.runAsync(
        () => session.rateTape(session.tapes.single.id, ReviewRating.known),
      );
      var clock = now;
      await tester.pumpWidget(
        MaterialApp(
          home: StudyPage(repository: repo, clock: () => clock),
        ),
      );
      await waitStudyIo(
        tester,
        () => find.text('All done for now.').evaluate().isNotEmpty,
      );
      clock = now.add(const Duration(days: 1));
      await tester.tap(find.byTooltip('Reload reviews'));
      await waitStudyIo(
        tester,
        () => find.text('Lecture · Page 2').evaluate().isNotEmpty,
      );
      session.editing.selectAnnotation(1, 0);
      session.editing.deleteSelected();
      bool? saved;
      session.save().then((ok) => saved = ok);
      await waitStudyIo(tester, () => saved != null);
      expect(saved, isTrue);
      await tester.tap(find.byTooltip('Reload reviews'));
      await waitStudyIo(
        tester,
        () => find.text('All done for now.').evaluate().isNotEmpty,
      );
      expect(find.textContaining('0 reviews due'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      session.dispose();
      disposed = true;
    },
  );
}
