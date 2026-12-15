import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:fsrs/fsrs.dart' as fsrs;

import '../data/flashcard_deck.dart';
import '../data/flashcard_profile.dart';
import '../data/flashcard_study.dart';
import 'media_page.dart';

typedef FlashcardPracticeItem = ({
  Flashcard card,
  Map<String, Uint8List> assets,
});

Future<void> practiceFlashcards(
  BuildContext context,
  Iterable<FlashcardPracticeItem> items,
) async {
  final shuffled = items.toList()..shuffle();
  for (final (index, item) in shuffled.indexed) {
    if (!context.mounted) return;
    final advance = await _showFlashcard<bool>(
      context,
      card: item.card,
      progress: 'Free study · ${index + 1} of ${shuffled.length}',
      assets: item.assets,
      answerActions: (context) => [
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(index + 1 == shuffled.length ? 'Done' : 'Next card'),
        ),
      ],
    );
    if (advance != true) return;
  }
}

Future<fsrs.Rating?> showFlashcardReview(
  BuildContext context, {
  required Flashcard card,
  required FlashcardStudy schedule,
  required DateTime at,
  required String progress,
  required Map<String, Uint8List> assets,
}) => _showFlashcard<fsrs.Rating>(
  context,
  card: card,
  progress: progress,
  assets: assets,
  answerActions: (context) => [
    for (final (score, label) in const [
      (fsrs.Rating.again, 'Again'),
      (fsrs.Rating.hard, 'Hard'),
      (fsrs.Rating.good, 'Good'),
      (fsrs.Rating.easy, 'Easy'),
    ])
      OutlinedButton(
        style: OutlinedButton.styleFrom(
          backgroundColor: switch (score) {
            fsrs.Rating.again => const Color(0x24f45b63),
            fsrs.Rating.hard => const Color(0x28f9ae38),
            fsrs.Rating.good => const Color(0x2423c99e),
            fsrs.Rating.easy => Theme.of(context).colorScheme.primaryContainer,
          },
        ),
        onPressed: () => Navigator.pop(context, score),
        child: Text(
          '$label · ${_interval(schedule.preview(card.id, score, at).difference(at))}',
        ),
      ),
  ],
);

Future<T?> _showFlashcard<T>(
  BuildContext context, {
  required Flashcard card,
  required String progress,
  required Map<String, Uint8List> assets,
  required List<Widget> Function(BuildContext) answerActions,
}) {
  var revealed = false;
  return showDialog<T>(
    context: context,
    builder: (_) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        scrollable: true,
        title: Text(progress),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText(
              card.prompt,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            FlashcardAttachments(names: card.promptAssets, assets: assets),
            if (card.hint.isNotEmpty && !revealed) Text(card.hint),
            if (revealed) ...[
              const Divider(),
              SelectableText(
                card.answer,
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
              FlashcardAttachments(names: card.answerAssets, assets: assets),
            ],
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
            ...answerActions(context),
        ],
      ),
    ),
  );
}

class FlashcardAttachments extends StatelessWidget {
  const FlashcardAttachments({
    super.key,
    required this.names,
    required this.assets,
  });

  final List<String> names;
  final Map<String, Uint8List> assets;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (final (index, name) in names.indexed)
        if (assets[name] case final bytes?)
          if (flashcardAssetFormat(name) case final format?)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: format.kind == 'image'
                  ? Image.memory(
                      bytes,
                      width: 360,
                      height: 200,
                      fit: BoxFit.contain,
                      cacheWidth: 768,
                      semanticLabel: 'Card image ${index + 1}',
                      errorBuilder: (_, _, _) =>
                          const Text('Image could not be displayed.'),
                    )
                  : OutlinedButton.icon(
                      icon: const Icon(Icons.volume_up_outlined),
                      label: Text('Open audio ${index + 1}'),
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => MediaPage(
                            name: 'Card audio',
                            bytes: bytes,
                            format: format,
                          ),
                        ),
                      ),
                    ),
            ),
    ],
  );
}

String _interval(Duration duration) {
  final minutes = duration.inMinutes.clamp(
    1,
    FlashcardProfile.maxRatingMinutes,
  );
  if (minutes % 1440 == 0) return '${minutes ~/ 1440} d';
  if (minutes % 60 == 0) return '${minutes ~/ 60} h';
  return '$minutes min';
}
