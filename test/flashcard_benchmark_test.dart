import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:noter/data/flashcard_deck.dart';
import 'package:noter/data/flashcard_study.dart';

void main() {
  test(
    'a 10,000-card deck with media roundtrips and builds its due queue',
    () async {
      final assets = <String, Uint8List>{};
      for (final name in ['pdf-desktop', 'journal-tablet', 'today-phone']) {
        final bytes = await File('website/screenshots/$name.png').readAsBytes();
        assets['assets/${sha256.convert(bytes)}.png'] = bytes;
      }
      final paths = assets.keys.toList();
      final created = DateTime.utc(2026, 12, 1);
      final report = <String, int>{};
      final encode = Stopwatch()..start();
      final archive = FlashcardDeck(
        [
          for (var index = 0; index < 10000; index++)
            FlashcardNote(
              id: 'item-$index',
              kind: FlashcardKind.basic,
              prompt: 'Question $index about the course material',
              answer: 'A separate answer for learning item $index',
              promptAssets: index % 20 == 0
                  ? [paths[index % paths.length]]
                  : [],
            ),
        ],
        assets: assets,
        reviews: [
          for (var index = 0; index < 1000; index++)
            FlashcardReview(
              'event-$index',
              'item-$index:forward',
              created,
              fsrs.Rating.again,
            ),
        ],
      ).toDocument().encode();
      report['encode_ms'] = encode.elapsedMilliseconds;
      final decode = Stopwatch()..start();
      final (_, restored) = await decodeFlashcardDeck(archive);
      report['decode_ms'] = decode.elapsedMilliseconds;
      final scan = Stopwatch()..start();
      final schedules = FlashcardStudy(
        restored.reviews,
        profile: restored.profile,
      );
      final due = schedules.dueCards(
        restored.notes.expand((note) => note.cards.map((card) => card.id)),
        created.add(const Duration(days: 1)),
      );
      report['queue_ms'] = scan.elapsedMilliseconds;
      report['archive_bytes'] = archive.length;
      report['media_bytes'] = assets.values.fold(
        0,
        (total, bytes) => total + bytes.length,
      );
      stdout.writeln('10,000-card archive and queue $report');
      expect(restored.notes, hasLength(10000));
      expect(restored.assets.keys, unorderedEquals(paths));
      expect(due, hasLength(1020));
    },
  );
}
