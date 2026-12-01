import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:fsrs/fsrs.dart' as fsrs;
import 'package:http/io_client.dart';
import 'package:http/http.dart' as http;
import 'package:noter/data/flashcard_deck.dart';
import 'package:noter/data/flashcard_study.dart';
import 'package:noter/data/markdown_document.dart';
import 'package:noter/data/notebook.dart';
import 'package:noter/data/paper.dart';
import 'package:noter/live/live_sessions.dart';
import 'package:noter/sync/notebook_sync.dart';
import 'package:noter/sync/server_remote.dart';
import 'package:noter/sync/sync_crypto.dart';

// Only this opt-in integration test bypasses Flutter's default mock HTTP
// override. Unit/widget tests retain their normal isolated networking.
class _RealNetwork extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final url = Platform.environment['NOTER_TEST_SERVER'];
  test(
    'Two real devices sync PDFs and flashcard reviews through Loco and PostgreSQL',
    () async {
      final root = await Directory.systemTemp.createTemp('noter-live-');
      final key = await SyncCrypto.generateRecoveryKey();
      final account = Platform.environment['NOTER_TEST_ACCOUNT']!;
      final a = LocalNotebookRepository(Directory('${root.path}/a'));
      final b = LocalNotebookRepository(Directory('${root.path}/b'));
      final crypto = await SyncCrypto.create(key, account);
      ServerRemote remote(String device, String token) => ServerRemote(
        server: Uri.parse(url!),
        token: token,
        crypto: crypto,
        client: IOClient(_RealNetwork().createHttpClient(null)),
        cache: Directory('${root.path}/cache-$device'),
      );
      final ra = remote('a', Platform.environment['NOTER_TEST_TOKEN_A']!);
      final rb = remote('b', Platform.environment['NOTER_TEST_TOKEN_B']!);
      try {
        await ra.verifyKey();
        await rb.verifyKey();
        var note = await a.create(
          'E2EE secret title',
          await createPaper('grid'),
        );
        await NotebookSync(a, ra).run();
        await NotebookSync(b, rb).run();
        expect((await b.list()).single.title, note.title);
        final other = (await b.list()).single;
        note = await a.save(
          note.copy(title: 'Tablet secret'),
          await a.load(note.id),
        );
        await b.save(
          other.copy(title: 'Laptop secret'),
          await b.load(other.id),
        );
        await NotebookSync(a, ra).run();
        final report = await NotebookSync(b, rb).run();
        expect(report.conflicts, 1);
        await NotebookSync(a, ra).run();
        expect((await a.list()).length, 2);
        expect((await b.list()).length, 2);
        await a.delete(note.id);
        await NotebookSync(a, ra).run();
        await NotebookSync(b, rb).run();
        expect((await b.list()).length, 1);
        await _syncFlashcards(a, b, ra, rb);
      } finally {
        ra.close();
        rb.close();
        await root.delete(recursive: true);
      }
    },
    skip: url == null
        ? 'Run tools/test-sync-server.py with FLUTTER_BIN'
        : false,
  );

  test(
    'Two real devices discover and decrypt a same-account broadcast',
    () => HttpOverrides.runWithHttpOverrides(() async {
      final server = Uri.parse(url!);
      final account = Platform.environment['NOTER_TEST_ACCOUNT']!;
      final key = await SyncCrypto.generateRecoveryKey();
      final host = LiveSessions((
        server: server,
        token: Platform.environment['NOTER_TEST_TOKEN_A']!,
        crypto: await SyncCrypto.create(key, account),
      ));
      final desktop = LiveSessions((
        server: server,
        token: Platform.environment['NOTER_TEST_TOKEN_B']!,
        crypto: await SyncCrypto.create(key, account),
      ));
      final named = await http.put(
        server.resolve('/api/v1/device/name'),
        headers: {
          'Authorization': 'Bearer ${host.credentials.token}',
          'Content-Type': 'application/json',
        },
        body: '{"name":"Studio tablet"}',
      );
      expect(named.statusCode, 204);
      final channel = await host.start();
      addTearDown(
        () => HttpOverrides.runWithHttpOverrides(
          () => host.end(channel.id),
          _RealNetwork(),
        ),
      );
      final hostSocket = await channel.join('host', host.credentials.token);
      addTearDown(() => hostSocket.sink.close());
      final hostEvents = StreamIterator(
        hostSocket.stream.timeout(const Duration(seconds: 5)),
      );
      addTearDown(hostEvents.cancel);
      expect(await hostEvents.moveNext(), isTrue);

      final plans = await desktop.active();
      expect(plans.single.id, channel.id);
      expect(plans.single.hostName, 'Studio tablet');
      final receiver = await desktop.channel(plans.single.id);
      final viewer = await receiver.join(
        'account-viewer',
        desktop.credentials.token,
      );
      addTearDown(() => viewer.sink.close());
      final viewerEvents = StreamIterator(
        viewer.stream.timeout(const Duration(seconds: 5)),
      );
      addTearDown(viewerEvents.cancel);
      expect(await viewerEvents.moveNext(), isTrue);
      expect(viewerEvents.current, 'joined');
      expect(await hostEvents.moveNext(), isTrue);
      expect(hostEvents.current, '{"viewers":1}');

      hostSocket.sink.add(
        await channel.encode({'type': 'snapshot', 'add': []}, 1),
      );
      expect(await viewerEvents.moveNext(), isTrue);
      expect(await receiver.decode(viewerEvents.current), {
        'type': 'snapshot',
        'add': [],
        'v': 1,
        'seq': 1,
      });

      await host.end(channel.id);
      expect(await viewerEvents.moveNext(), isTrue);
      expect(viewerEvents.current, 'ended');
      expect(await desktop.active(), isEmpty);
    }, _RealNetwork()),
    skip: url == null
        ? 'Run tools/test-sync-server.py with FLUTTER_BIN'
        : false,
  );
}

Future<void> _syncFlashcards(
  LocalNotebookRepository a,
  LocalNotebookRepository b,
  ServerRemote ra,
  ServerRemote rb,
) async {
  final first = NotebookSync(a, ra);
  final second = NotebookSync(b, rb);
  final note = await createFlashcardDeck(a, 'Synced study deck');
  final at = DateTime.utc(2026, 12, 1, 10);

  Future<void> save(
    LocalNotebookRepository device,
    String answer, {
    FlashcardReview? review,
  }) async {
    final current = (await device.list()).singleWhere(
      (doc) => doc.id == note.id,
    );
    final deck = FlashcardDeck(
      [
        FlashcardNote(
          id: 'item',
          kind: FlashcardKind.reverse,
          prompt: 'Question',
          answer: answer,
        ),
      ],
      reviews: [?review],
    );
    await device.save(current, deck.toDocument().encode());
  }

  await save(a, 'Original answer');
  await first.run();
  await second.run();
  // Both edits use the locally downloaded base before either device syncs.
  await save(
    a,
    'Corrected answer',
    review: FlashcardReview('tablet', 'item:forward', at, fsrs.Rating.good),
  );
  await save(
    b,
    'Original answer',
    review: FlashcardReview('laptop', 'item:forward', at, fsrs.Rating.again),
  );
  expect((await first.run()).conflicts, 0);
  expect((await second.run()).conflicts, 0);
  await first.run();

  final due = <DateTime?>[];
  for (final device in [a, b]) {
    final stored = (await device.list()).where((doc) => doc.isFlashcardDeck);
    expect(stored.single.id, note.id);
    final deck = FlashcardDeck.fromDocument(
      MarkdownDocument.decode(await device.load(note.id)),
    );
    expect(deck.notes.single.answer, 'Corrected answer');
    expect(deck.reviews.map((event) => event.id), ['laptop', 'tablet']);
    final schedule = FlashcardStudy(deck.reviews);
    due.add(schedule.due('item:forward'));
    expect(schedule.due('item:reverse'), isNull);
  }
  expect(due.first, isNotNull);
  expect(due.last, due.first);
  final revisionCount = (await ra.list()).length;
  await first.run();
  await second.run();
  expect(await ra.list(), hasLength(revisionCount));
}
