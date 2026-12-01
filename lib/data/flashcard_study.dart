import 'package:fsrs/fsrs.dart' as fsrs;

/// Persist the inputs to FSRS so scheduling is reproducible with a controlled
/// clock. Native PDF review history uses its own existing rating model.
class FlashcardReview {
  const FlashcardReview(this.id, this.cardId, this.at, fsrs.Rating this.rating)
    : undoes = null;

  FlashcardReview.undo(this.id, this.at, FlashcardReview review)
    : cardId = review.cardId,
      rating = null,
      undoes = review.id {
    if (review.rating == null || id == review.id) {
      throw ArgumentError('An undo must refer to a different rating event.');
    }
  }

  const FlashcardReview._undo(this.id, this.cardId, this.at, this.undoes)
    : rating = null;

  final String id, cardId;
  final DateTime at;
  final fsrs.Rating? rating;
  final String? undoes;

  Map<String, Object> toJson() => {
    'id': id,
    'card': cardId,
    'at': at.toUtc().toIso8601String(),
    if (rating case final score?) 'rating': score.name,
    'undoes': ?undoes,
  };

  factory FlashcardReview.fromJson(Object? value) {
    if (value case {'id': String id, 'card': String card, 'at': String date}
        when id.length <= 120 &&
            id.isNotEmpty &&
            card.length <= 160 &&
            card.isNotEmpty) {
      final time = DateTime.tryParse(date);
      if (time != null && time.isUtc) {
        final score = fsrs.Rating.values
            .where((rating) => rating.name == value['rating'])
            .firstOrNull;
        final target = value['undoes'];
        if (score != null && target == null) {
          return FlashcardReview(id, card, time, score);
        }
        if (value['rating'] == null &&
            target is String &&
            target.isNotEmpty &&
            target.length <= 120 &&
            target != id) {
          return FlashcardReview._undo(id, card, time, target);
        }
      }
    }
    throw const FormatException('Invalid flashcard review.');
  }
}

class FlashcardStudy {
  FlashcardStudy(Iterable<FlashcardReview> reviews)
    : _scheduler = fsrs.Scheduler(enableFuzzing: false) {
    final reverted = {
      for (final review in reviews)
        if (review.undoes case final target?) (review.cardId, target),
    };
    final ordered =
        reviews
            .where(
              (review) =>
                  review.rating != null &&
                  !reverted.contains((review.cardId, review.id)),
            )
            .toList()
          ..sort((left, right) {
            final time = left.at.compareTo(right.at);
            return time != 0 ? time : left.id.compareTo(right.id);
          });
    for (final review in ordered) {
      _schedules[review.cardId] = _next(
        review.cardId,
        review.rating!,
        review.at,
      );
    }
  }

  final fsrs.Scheduler _scheduler;
  final _schedules = <String, fsrs.Card>{};
  DateTime? due(String cardId) => _schedules[cardId]?.due;
  bool isRetry(String cardId) => switch (_schedules[cardId]?.state) {
    fsrs.State.learning || fsrs.State.relearning => true,
    _ => false,
  };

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
