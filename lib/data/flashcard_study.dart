import 'package:fsrs/fsrs.dart' as fsrs;

/// Persist the inputs to FSRS so scheduling is reproducible with a controlled
/// clock. Native PDF review history uses its own existing rating model.
class FlashcardReview {
  const FlashcardReview(this.id, this.cardId, this.at, this.rating);
  final String id, cardId;
  final DateTime at;
  final fsrs.Rating rating;

  Map<String, Object> toJson() => {
    'id': id,
    'card': cardId,
    'at': at.toUtc().toIso8601String(),
    'rating': rating.name,
  };

  factory FlashcardReview.fromJson(Object? value) {
    if (value
        case {
          'id': String id,
          'card': String card,
          'at': String date,
          'rating': String rating,
        }
        when id.length <= 120 &&
            id.isNotEmpty &&
            card.length <= 160 &&
            card.isNotEmpty) {
      final time = DateTime.tryParse(date);
      final score = fsrs.Rating.values
          .where((value) => value.name == rating)
          .firstOrNull;
      if (time != null && time.isUtc && score != null) {
        return FlashcardReview(id, card, time, score);
      }
    }
    throw const FormatException('Invalid flashcard review.');
  }
}

class FlashcardStudy {
  FlashcardStudy(Iterable<FlashcardReview> reviews)
    : _scheduler = fsrs.Scheduler(enableFuzzing: false) {
    final ordered = reviews.toList()
      ..sort((left, right) {
        final time = left.at.compareTo(right.at);
        return time != 0 ? time : left.id.compareTo(right.id);
      });
    for (final review in ordered) {
      _schedules[review.cardId] = _next(
        review.cardId,
        review.rating,
        review.at,
      );
    }
  }

  final fsrs.Scheduler _scheduler;
  final _schedules = <String, fsrs.Card>{};
  DateTime? due(String cardId) => _schedules[cardId]?.due;

  fsrs.Card _next(String cardId, fsrs.Rating rating, DateTime now) => _scheduler
      .reviewCard(
        _schedules[cardId] ?? fsrs.Card(cardId: 0, due: now.toUtc()),
        rating,
        reviewDateTime: now.toUtc(),
      )
      .card;

  DateTime preview(String cardId, fsrs.Rating rating, DateTime at) =>
      _next(cardId, rating, at).due;
}
