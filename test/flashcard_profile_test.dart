import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:noter/data/flashcard_deck.dart';
import 'package:noter/data/flashcard_profile.dart';
import 'package:noter/data/flashcard_profile_library.dart';
import 'package:noter/data/flashcard_study.dart';
import 'package:noter/data/notebook.dart';

FlashcardProfile profile({
  int step = 1,
  int newLimit = 20,
  bool bury = false,
  int studyDayHour = 0,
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
);

void main() {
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
