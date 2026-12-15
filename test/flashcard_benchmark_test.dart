import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:noter/data/flashcard_deck.dart';
import 'package:noter/data/flashcard_study.dart';
import 'package:noter/data/markdown_document.dart';
import 'package:noter/data/notebook.dart';
import 'package:noter/sync/server_remote.dart' show syncBlockBytes;

void main() {
  test(
    'a 10,000-card deck with media roundtrips and builds its due queue',
    () async {
      final assets = <String, Uint8List>{};
      for (final name in [
        'draw-desktop',
        'draw-tablet-768',
        'draw-tablet-landscape',
      ]) {
        final bytes = await File('docs/mobile-pdf/$name.png').readAsBytes();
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

  test('rating a deck preserves sync blocks for unchanged media', () {
    final media = _pcmWave(3 * syncBlockBytes);
    final path = 'assets/${sha256.convert(media)}.wav';
    final deck = FlashcardDeck(
      [
        FlashcardNote(
          id: 'listening',
          kind: FlashcardKind.basic,
          prompt: 'Listen and identify the rhythm.',
          answer: 'Four beats.',
          promptAssets: [path],
        ),
      ],
      assets: {path: media},
    );
    final created = DateTime.utc(2026, 12, 1, 10);
    final note = Notebook(
      id: 'deck',
      title: 'Listening',
      created: created,
      modified: created,
      paper: 'markdown',
      linkPath: '${Notebook.flashcardDeckDirectory}/deck.md',
    );
    final ratedAt = created.add(const Duration(hours: 1));
    final rated = deck.withReviews([
      FlashcardReview('rating', 'listening:forward', ratedAt, fsrs.Rating.good),
    ]);
    final before = LocalNotebookRepository.encode(
      note,
      deck.toDocument().encode(),
    );
    final after = LocalNotebookRepository.encode(
      note.copy(modified: ratedAt),
      rated.toDocument().encode(),
    );
    Set<Digest> blocks(Uint8List bytes) => {
      for (var offset = 0; offset < bytes.length; offset += syncBlockBytes)
        sha256.convert(
          Uint8List.sublistView(
            bytes,
            offset,
            min(offset + syncBlockBytes, bytes.length),
          ),
        ),
    };
    final previous = blocks(before);
    final current = blocks(after);
    expect(current, hasLength(4));
    expect(current.difference(previous), hasLength(2));
    final (saved, bytes) = LocalNotebookRepository.decode(after);
    final reopened = FlashcardDeck.fromDocument(MarkdownDocument.decode(bytes));
    expect(saved.modified, ratedAt);
    expect(reopened.reviews.single.id, 'rating');
    expect(sha256.convert(reopened.assets[path]!), sha256.convert(media));
  });
}

Uint8List _pcmWave(int dataLength) {
  final bytes = Uint8List(44 + dataLength);
  final header = ByteData.sublistView(bytes)
    ..setUint32(0, 0x52494646) // RIFF
    ..setUint32(4, bytes.length - 8, Endian.little)
    ..setUint32(8, 0x57415645) // WAVE
    ..setUint32(12, 0x666d7420) // fmt
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 1, Endian.little) // PCM
    ..setUint16(22, 1, Endian.little)
    ..setUint32(24, 44100, Endian.little)
    ..setUint32(28, 88200, Endian.little)
    ..setUint16(32, 2, Endian.little)
    ..setUint16(34, 16, Endian.little)
    ..setUint32(36, 0x64617461) // data
    ..setUint32(40, dataLength, Endian.little);
  final random = Random(123);
  for (var offset = 44; offset < bytes.length; offset += 4) {
    header.setUint32(offset, random.nextInt(1 << 32), Endian.little);
  }
  return bytes;
}
