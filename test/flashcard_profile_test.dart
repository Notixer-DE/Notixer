import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:noter/data/flashcard_deck.dart';
import 'package:noter/data/flashcard_profile.dart';
import 'package:noter/data/flashcard_profile_library.dart';
import 'package:noter/data/flashcard_study.dart';
import 'package:noter/data/notebook.dart';
import 'package:noter/ui/flashcard_profile_dialog.dart';

FlashcardProfile profile({
  int step = 1,
  int newLimit = 20,
  bool bury = false,
  int studyDayHour = 0,
  Map<fsrs.Rating, int> ratingMinutes = const {},
}) => FlashcardProfile(
  name: 'Test profile',
  retention: .9,
  maximumDays: 180,
  learningMinutes: [step],
  relearningMinutes: [10],
  newPerDay: newLimit,
  reviewsPerDay: 0,
  burySiblings: bury,
  dayStartHour: studyDayHour,
  ratingMinutes: ratingMinutes,
);

void main() {
  test('rating intervals roundtrip and stay with each saved rating', () {
    final at = DateTime.utc(2026, 12, 1, 10);
    final configured = profile(
      ratingMinutes: {
        fsrs.Rating.again: 7,
        fsrs.Rating.hard: 120,
        fsrs.Rating.good: 1440,
        fsrs.Rating.easy: 7 * 1440,
      },
    );
    final active = FlashcardStudy([], profile: configured);
    final reviews = [
      for (final rating in configured.ratingMinutes.keys)
        FlashcardReview(
          rating.name,
          rating.name,
          at,
          rating,
          profile: configured,
        ),
    ];
    final reloaded = FlashcardDeck.fromDocument(
      FlashcardDeck([], reviews: reviews, profile: configured).toDocument(),
    );
    final standard = FlashcardStudy(reloaded.reviews);
    for (final entry in configured.ratingMinutes.entries) {
      final expected = at.add(Duration(minutes: entry.value));
      expect(active.preview(entry.key.name, entry.key, at), expected);
      expect(standard.due(entry.key.name), expected);
    }
    expect(standard.canRepeatInSession(reviews.first), isTrue);
    expect(standard.canRepeatInSession(reviews[1]), isFalse);
    expect(
      FlashcardProfile.fromJson(
        FlashcardProfile.standard.toJson(),
      ).ratingMinutes,
      isEmpty,
    );
    expect(
      () => profile(ratingMinutes: {fsrs.Rating.hard: 0}),
      throwsFormatException,
    );
  });

  testWidgets('profile settings save a rating interval in the chosen unit', (
    tester,
  ) async {
    FlashcardProfile? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                saved = await showFlashcardProfile(context, profile());
              },
              child: const Text('Open profile'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open profile'));
    await tester.pumpAndSettle();
    final hard = find.widgetWithText(TextField, 'Hard');
    await tester.ensureVisible(hard);
    await tester.enterText(hard, '2');
    final row = find.ancestor(of: hard, matching: find.byType(Row)).first;
    await tester.tap(find.descendant(of: row, matching: find.text('Minutes')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Hours').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save profile'));
    await tester.pumpAndSettle();
    expect(saved?.ratingMinutes, {fsrs.Rating.hard: 120});
  });
  test(
    'saved defaults survive restart and new decks use their own profile snapshot',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'noter-profile-library-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final repo = LocalNotebookRepository(directory);
      final library = repo.catalog.flashcardProfiles;
      final chosen = profile(step: 5, newLimit: 12);
      await library.save(chosen);
      await library.setDefault(chosen);
      final first = await createFlashcardDeck(repo, 'First');
      final reopened = LocalNotebookRepository(directory);
      final libraryAgain = reopened.catalog.flashcardProfiles;
      await libraryAgain.load();
      expect(libraryAgain.defaultProfile.newPerDay, 12);
      final newer = profile(step: 8, newLimit: 24);
      await libraryAgain.save(
        newer,
        previous: FlashcardProfileLibrary.key(chosen),
      );
      final second = await createFlashcardDeck(reopened, 'Second');
      final (_, one) = await decodeFlashcardDeck(await reopened.load(first.id));
      final (_, two) = await decodeFlashcardDeck(
        await reopened.load(second.id),
      );
      expect(one.profile.newPerDay, 12);
      expect(two.profile.newPerDay, 24);
      await libraryAgain.remove(newer);
      expect(libraryAgain.defaultProfile, same(FlashcardProfile.standard));
    },
  );

  test(
    'pause, resume and reset survive a deck reload without deleting ratings',
    () {
      final at = DateTime.utc(2026, 12, 1, 10);
      final rating = FlashcardReview(
        'rating',
        'card:front',
        at,
        fsrs.Rating.again,
      );
      final paused = FlashcardReview.control(
        'pause',
        'card:front',
        at.add(const Duration(seconds: 1)),
        FlashcardCardAction.pause,
      );
      final resumed = FlashcardReview.control(
        'resume',
        'card:front',
        at.add(const Duration(seconds: 2)),
        FlashcardCardAction.resume,
      );
      final reset = FlashcardReview.control(
        'reset',
        'card:front',
        at.add(const Duration(seconds: 3)),
        FlashcardCardAction.reset,
      );
      final due = at.add(const Duration(minutes: 2));
      expect(
        FlashcardStudy([rating, paused]).dueCards(['card:front'], due),
        isEmpty,
      );
      expect(
        FlashcardStudy([rating, paused, resumed]).dueCards(['card:front'], due),
        ['card:front'],
      );
      final reloaded = FlashcardDeck.fromDocument(
        FlashcardDeck(
          [],
          reviews: [reset, resumed, paused, rating],
        ).toDocument(),
      );
      final study = FlashcardStudy(reloaded.reviews);
      expect(study.due('card:front'), isNull);
      expect(study.isPaused('card:front'), isFalse);
      expect(
        reloaded.reviews.where((event) => event.rating != null).single.id,
        'rating',
      );
    },
  );

  test(
    'a profile change affects new ratings and preserves replay of earlier ones',
    () {
      final at = DateTime.utc(2026, 12, 1, 10);
      final recorded = FlashcardReview(
        'review',
        'old',
        at,
        fsrs.Rating.again,
        profile: profile(step: 5),
      );
      final deck = FlashcardDeck(
        [],
        reviews: [recorded],
        profile: profile(step: 20),
      );
      final reloaded = FlashcardDeck.fromDocument(deck.toDocument());
      final study = FlashcardStudy(reloaded.reviews, profile: reloaded.profile);
      expect(study.due('old'), at.add(const Duration(minutes: 5)));
      expect(
        study.preview('new', fsrs.Rating.again, at),
        at.add(const Duration(minutes: 20)),
      );
    },
  );

  test(
    'due learning steps survive limits, siblings wait, and the local day advances',
    () {
      final at = DateTime(2026, 12, 1, 3, 10).toUtc();
      final settings = profile(newLimit: 1, bury: true, studyDayHour: 4);
      const cards = ['a:front', 'a:back', 'b:front'];
      expect(FlashcardStudy([], profile: settings).dueCards(cards, at), [
        'a:back',
      ]);
      final study = FlashcardStudy([
        FlashcardReview(
          'review',
          'a:front',
          at,
          fsrs.Rating.again,
          profile: settings,
        ),
      ], profile: settings);
      expect(study.dueCards(cards, at.add(const Duration(minutes: 2))), [
        'a:front',
      ]);
      expect(study.dueCards(cards, at.add(const Duration(minutes: 51))), [
        'a:front',
        'b:front',
      ]);
    },
  );
}
