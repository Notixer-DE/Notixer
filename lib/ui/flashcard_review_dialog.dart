import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:fsrs/fsrs.dart' as fsrs;

import '../data/flashcard_deck.dart';
import '../data/flashcard_study.dart';
import 'media_page.dart';

Future<fsrs.Rating?> showFlashcardReview(
  BuildContext context, {
  required Flashcard card,
  required FlashcardStudy schedule,
  required DateTime at,
  required String progress,
  required Map<String, Uint8List> assets,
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
            FlashcardAttachments(names: card.promptAssets, assets: assets),
            if (card.hint.isNotEmpty && !revealed) Text(card.hint),
            if (revealed) ...[
              const Divider(),
              SelectableText(card.answer),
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
  if (duration.inDays >= 1) return '${duration.inDays} d';
  if (duration.inHours >= 1) return '${duration.inHours} h';
  return '${duration.inMinutes.clamp(1, 60)} min';
}
