import 'package:fsrs/fsrs.dart' as fsrs;

/// Scheduling options are also stored with the rating that used them, so
/// changing a profile never changes how earlier reviews are replayed.
class FlashcardProfile {
  const FlashcardProfile._({
    required this.name,
    required this.retention,
    required this.maximumDays,
    required this.learningMinutes,
    required this.relearningMinutes,
    required this.newPerDay,
    required this.reviewsPerDay,
    required this.burySiblings,
    required this.dayStartHour,
    required this.ratingMinutes,
  });

  static const maxRatingMinutes = 36500 * 24 * 60;

  static const standard = FlashcardProfile._(
    name: 'Standard',
    retention: .9,
    maximumDays: 36500,
    learningMinutes: [1, 10],
    relearningMinutes: [10],
    newPerDay: 20,
    reviewsPerDay: 200,
    burySiblings: false,
    dayStartHour: 0,
    ratingMinutes: {},
  );

  factory FlashcardProfile({
    required String name,
    required double retention,
    required int maximumDays,
    required List<int> learningMinutes,
    required List<int> relearningMinutes,
    required int newPerDay,
    required int reviewsPerDay,
    required bool burySiblings,
    int dayStartHour = 0,
    Map<fsrs.Rating, int> ratingMinutes = const {},
  }) {
    bool validSteps(List<int> steps) =>
        steps.length <= 8 &&
        steps.every((minutes) => minutes >= 1 && minutes <= 1440);
    if (name.trim().isEmpty ||
        name.length > 80 ||
        !retention.isFinite ||
        retention < .7 ||
        retention > .99 ||
        maximumDays < 1 ||
        maximumDays > 36500 ||
        newPerDay < 0 ||
        newPerDay > 10000 ||
        reviewsPerDay < 0 ||
        reviewsPerDay > 10000 ||
        dayStartHour < 0 ||
        dayStartHour > 23 ||
        !validSteps(learningMinutes) ||
        !validSteps(relearningMinutes)) {
      throw const FormatException(
        'Check the profile name, retention, intervals and daily limits.',
      );
    }
    if (ratingMinutes.values.any(
      (minutes) => minutes < 1 || minutes > maxRatingMinutes,
    )) {
      throw const FormatException(
        'Use rating intervals between one minute and 36500 days.',
      );
    }
    return FlashcardProfile._(
      name: name.trim(),
      retention: retention,
      maximumDays: maximumDays,
      learningMinutes: List.unmodifiable(learningMinutes),
      relearningMinutes: List.unmodifiable(relearningMinutes),
      newPerDay: newPerDay,
      reviewsPerDay: reviewsPerDay,
      burySiblings: burySiblings,
      dayStartHour: dayStartHour,
      ratingMinutes: Map.unmodifiable(ratingMinutes),
    );
  }

  final String name;
  final double retention;
  final int maximumDays, newPerDay, reviewsPerDay;
  final int dayStartHour;
  final List<int> learningMinutes, relearningMinutes;
  final bool burySiblings;
  final Map<fsrs.Rating, int> ratingMinutes;

  Map<String, Object> toJson() => {
    'name': name,
    'retention': retention,
    'maximumDays': maximumDays,
    'learningMinutes': learningMinutes,
    'relearningMinutes': relearningMinutes,
    'newPerDay': newPerDay,
    'reviewsPerDay': reviewsPerDay,
    'burySiblings': burySiblings,
    'dayStartHour': dayStartHour,
    if (ratingMinutes.isNotEmpty)
      'ratingMinutes': {
        for (final rating in fsrs.Rating.values)
          rating.name: ?ratingMinutes[rating],
      },
  };

  factory FlashcardProfile.fromJson(Object? value) {
    if (value
        case {
          'name': String name,
          'retention': num retention,
          'maximumDays': int maximumDays,
          'learningMinutes': List<dynamic> learning,
          'relearningMinutes': List<dynamic> relearning,
          'newPerDay': int newPerDay,
          'reviewsPerDay': int reviewsPerDay,
          'burySiblings': bool burySiblings,
        }
        when learning.every((value) => value is int) &&
            relearning.every((value) => value is int)) {
      final start = value['dayStartHour'] ?? 0;
      if (start is! int) {
        throw const FormatException('Invalid study day start hour.');
      }
      final intervals = value['ratingMinutes'] ?? const {};
      if (intervals is! Map ||
          intervals.entries.any(
            (entry) =>
                !fsrs.Rating.values.any((rating) => rating.name == entry.key) ||
                entry.value is! int,
          )) {
        throw const FormatException('Invalid rating intervals.');
      }
      return FlashcardProfile(
        name: name,
        retention: retention.toDouble(),
        maximumDays: maximumDays,
        learningMinutes: learning.cast<int>(),
        relearningMinutes: relearning.cast<int>(),
        newPerDay: newPerDay,
        reviewsPerDay: reviewsPerDay,
        burySiblings: burySiblings,
        dayStartHour: start,
        ratingMinutes: {
          for (final rating in fsrs.Rating.values)
            if (intervals[rating.name] case final int minutes) rating: minutes,
        },
      );
    }
    throw const FormatException('Invalid flashcard learning profile.');
  }

  fsrs.Scheduler scheduler() => fsrs.Scheduler(
    desiredRetention: retention,
    maximumInterval: maximumDays,
    learningSteps: [
      for (final minutes in learningMinutes) Duration(minutes: minutes),
    ],
    relearningSteps: [
      for (final minutes in relearningMinutes) Duration(minutes: minutes),
    ],
    enableFuzzing: false,
  );
}
