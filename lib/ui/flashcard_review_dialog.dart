import 'package:flutter/material.dart';
import 'package:fsrs/fsrs.dart' as fsrs;

import '../data/flashcard_deck.dart';
import '../data/flashcard_study.dart';

Future<fsrs.Rating?> showFlashcardReview(
  BuildContext context, {
  required Flashcard card,
  required FlashcardStudy schedule,
  required DateTime at,
  required String progress,
}) {
  var revealed = false;
  return showDialog<fsrs.Rating>(
    context: context,
    builder: (_) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        scrollable: true,
        title: Text(progress),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText(card.prompt),
            if (card.hint.isNotEmpty && !revealed) Text(card.hint),
            if (revealed) ...[const Divider(), SelectableText(card.answer)],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Finish'),
          ),
          if (!revealed)
            FilledButton(
              onPressed: () => update(() => revealed = true),
              child: const Text('Reveal answer'),
            )
          else
            for (final (score, label) in const [
              (fsrs.Rating.again, 'Again'),
              (fsrs.Rating.hard, 'Hard'),
              (fsrs.Rating.good, 'Good'),
              (fsrs.Rating.easy, 'Easy'),
            ])
              OutlinedButton(
                onPressed: () => Navigator.pop(context, score),
                child: Text(
                  '$label · ${_interval(schedule.preview(card.id, score, at).difference(at))}',
                ),
              ),
        ],
      ),
    ),
  );
}

String _interval(Duration duration) {
  if (duration.inDays >= 1) return '${duration.inDays} d';
  if (duration.inHours >= 1) return '${duration.inHours} h';
  return '${duration.inMinutes.clamp(1, 60)} min';
}
