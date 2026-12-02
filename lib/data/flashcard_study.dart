import 'dart:convert';

import 'package:fsrs/fsrs.dart' as fsrs;

import 'flashcard_profile.dart';

enum FlashcardCardAction { pause, resume, reset }

/// Persist the inputs to FSRS so scheduling is reproducible with a controlled
/// clock. Native PDF review history uses its own existing rating model.
class FlashcardReview {
  const FlashcardReview(
    this.id,
    this.cardId,
    this.at,
    fsrs.Rating this.rating, {
    this.profile,
  }) : undoes = null,
       action = null;

  FlashcardReview.undo(this.id, this.at, FlashcardReview review)
    : cardId = review.cardId,
      rating = null,
      profile = null,
      action = null,
      undoes = review.id {
    if (review.rating == null || id == review.id) {
      throw ArgumentError('An undo must refer to a different rating event.');
    }
  }

  const FlashcardReview._undo(this.id, this.cardId, this.at, this.undoes)
    : rating = null,
      profile = null,
      action = null;

  const FlashcardReview.control(
    this.id,
    this.cardId,
    this.at,
    FlashcardCardAction this.action,
  ) : rating = null,
      profile = null,
      undoes = null;

  final String id, cardId;
  final DateTime at;
  final fsrs.Rating? rating;
  final String? undoes;
  final FlashcardProfile? profile;
  final FlashcardCardAction? action;

  Map<String, Object> toJson() => {
    'id': id,
    'card': cardId,
    'at': at.toUtc().toIso8601String(),
    if (rating case final score?) 'rating': score.name,
    'undoes': ?undoes,
    'profile': ?profile?.toJson(),
    'action': ?action?.name,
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
        final action = value['action'];
        if (score != null && target == null && action == null) {
          return FlashcardReview(
            id,
            card,
            time,
            score,
            profile: value['profile'] == null
                ? null
                : FlashcardProfile.fromJson(value['profile']),
          );
        }
        if (value['rating'] == null &&
            action == null &&
            target is String &&
            target.isNotEmpty &&
            target.length <= 120 &&
            target != id) {
          return FlashcardReview._undo(id, card, time, target);
        }
        if (value['rating'] == null && target == null && action is String) {
          final command = FlashcardCardAction.values
              .where((item) => item.name == action)
              .firstOrNull;
          if (command != null) {
            return FlashcardReview.control(id, card, time, command);
          }
        }
      }
    }
    throw const FormatException('Invalid flashcard review.');
  }
}

class FlashcardStudy {
  FlashcardStudy(
    Iterable<FlashcardReview> reviews, {
    this.profile = FlashcardProfile.standard,
  }) {
    final reverted = {
      for (final review in reviews)
        if (review.undoes case final target?) (review.cardId, target),
    };
    final ordered =
        reviews
            .where(
              (review) =>
                  review.undoes == null &&
                  (review.action != null ||
                      !reverted.contains((review.cardId, review.id))),
            )
            .toList()
          ..sort((left, right) {
            final time = left.at.compareTo(right.at);
            return time != 0 ? time : left.id.compareTo(right.id);
          });
    for (final review in ordered) {
      switch (review.action) {
        case FlashcardCardAction.pause:
          _paused.add(review.cardId);
          continue;
        case FlashcardCardAction.resume:
          _paused.remove(review.cardId);
          continue;
        case FlashcardCardAction.reset:
          _schedules.remove(review.cardId);
          _active.remove(review.cardId);
          continue;
        case null:
          break;
      }
      (_active[review.cardId] ??= []).add(review);
      _schedules[review.cardId] = _next(
        review.cardId,
        review.rating!,
        review.at,
        review.profile ?? FlashcardProfile.standard,
      );
    }
  }

  final FlashcardProfile profile;
  final _schedulers = <String, fsrs.Scheduler>{};
  final _schedules = <String, fsrs.Card>{};
  final _active = <String, List<FlashcardReview>>{};
  final _paused = <String>{};
  bool isPaused(String cardId) => _paused.contains(cardId);
  DateTime? due(String cardId) => _schedules[cardId]?.due;
  bool isRetry(String cardId) => switch (_schedules[cardId]?.state) {
    fsrs.State.learning || fsrs.State.relearning => true,
    _ => false,
  };

  bool canRepeatInSession(FlashcardReview review) {
    final id = review.cardId;
    final reviewDue = due(id);
    return (review.rating == fsrs.Rating.again ||
            review.rating == fsrs.Rating.hard) &&
        !isPaused(id) &&
        reviewDue != null &&
        reviewDue.difference(review.at) < const Duration(hours: 1) &&
        _active[id]?.lastOrNull?.id == review.id;
  }

  fsrs.Card _next(
    String cardId,
    fsrs.Rating rating,
    DateTime now,
    FlashcardProfile profile,
  ) {
    final at = now.toUtc();
    final scheduled = _schedulers
        .putIfAbsent(
          jsonEncode([
            profile.retention,
            profile.maximumDays,
            profile.learningMinutes,
            profile.relearningMinutes,
          ]),
          profile.scheduler,
        )
        .reviewCard(
          _schedules[cardId] ?? fsrs.Card(cardId: 0, due: at),
          rating,
          reviewDateTime: at,
        )
        .card;
    final minutes = profile.ratingMinutes[rating];
    return minutes == null
        ? scheduled
        : scheduled.copyWith(due: at.add(Duration(minutes: minutes)));
  }

  DateTime preview(String cardId, fsrs.Rating rating, DateTime at) =>
      _next(cardId, rating, at, profile).due;

  (DateTime start, DateTime end) studyDay(DateTime now) {
    final today = now.toLocal();
    final hour = profile.dayStartHour;
    final day = today.hour < hour ? today.day - 1 : today.day;
    return (
      DateTime(today.year, today.month, day, hour),
      DateTime(today.year, today.month, day + 1, hour),
    );
  }

  List<String> dueCards(Iterable<String> cardIds, DateTime now) {
    final (start, tomorrow) = studyDay(now);
    bool todayOnly(DateTime value) =>
        !value.isBefore(start) && value.isBefore(tomorrow);
    final valid = cardIds.toSet();
    final reviewed = {
      for (final id in valid)
        if (_active[id]?.reversed.any((review) => todayOnly(review.at)) ??
            false)
          id,
    };
    final newToday = reviewed
        .where((id) => todayOnly(_active[id]!.first.at))
        .length;
    var newLeft = profile.newPerDay - newToday;
    var reviewsLeft = profile.reviewsPerDay - (reviewed.length - newToday);
    final siblingsSeen = <String, String>{
      for (final id in reviewed) id.split(':').first: id,
    };
    final candidates =
        valid
            .where((id) => !isPaused(id) && due(id)?.isAfter(now) != true)
            .toList()
          ..sort((a, b) {
            if (isRetry(a) != isRetry(b)) return isRetry(a) ? -1 : 1;
            final first = due(a), second = due(b);
            if (first == null && second != null) return 1;
            if (first != null && second == null) return -1;
            final time = first == null ? 0 : first.compareTo(second!);
            return time != 0 ? time : a.compareTo(b);
          });
    final result = <String>[];
    final includedFamilies = <String>{};
    for (final id in candidates) {
      final family = id.split(':').first;
      final sibling = siblingsSeen[family];
      if (profile.burySiblings &&
          ((sibling != null && !reviewed.contains(id)) ||
              includedFamilies.contains(family))) {
        continue;
      }
      if (!isRetry(id) && !reviewed.contains(id)) {
        if (due(id) == null) {
          if (newLeft <= 0) continue;
          newLeft--;
        } else {
          if (reviewsLeft <= 0) continue;
          reviewsLeft--;
        }
      }
      result.add(id);
      includedFamilies.add(family);
    }
    return result;
  }
}
