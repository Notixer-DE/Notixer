import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:noter/data/flashcard_deck.dart';
import 'package:noter/data/flashcard_profile.dart';
import 'package:noter/data/flashcard_study.dart';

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
