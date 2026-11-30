import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noter/data/knowledge.dart';
import 'package:noter/data/library_backup.dart';
import 'package:noter/data/markdown_document.dart';
import 'package:noter/data/markdown_library.dart';
import 'package:noter/data/media.dart';
import 'package:noter/data/media_gateway.dart';
import 'package:noter/data/notebook.dart';
import 'package:noter/sync/notebook_sync.dart';
import 'package:noter/ui/document_workspace.dart';
import 'package:noter/ui/media_page.dart';
import 'sync_scenarios.dart';
import 'widget_test.dart' show settleFileIo;

final samplePng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=',
);
final sampleAudio = Uint8List.fromList([
  0,
  0,
  0,
  24,
  ...'ftypM4A '.codeUnits,
  0,
  0,
  0,
  0,
]);
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late LocalNotebookRepository a, b;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('notixer-media-');
    a = LocalNotebookRepository(Directory('${root.path}/a'));
    b = LocalNotebookRepository(Directory('${root.path}/b'));
  });
  tearDown(() async {
    await a.flush();
    await b.flush();
    await root.delete(recursive: true);
  });

  test('QuickTime atoms and ID3-prefixed AAC use bounded signatures', () {
    final mov = MediaFormat.of('mov')!;
    final aac = MediaFormat.of('aac')!;
    final quickTime = Uint8List.fromList([
      0,
      0,
      0,
      8,
      ...'wide'.codeUnits,
      0,
      0,
      0,
      9,
      ...'mdat'.codeUnits,
      0,
    ]);
    expect(() => mov.validate(quickTime), returnsNormally);
    final truncated = Uint8List.fromList(quickTime)..[11] = 24;
    expect(() => mov.validate(truncated), throwsFormatException);
    final taggedAac = Uint8List.fromList([
      ...'ID3'.codeUnits,
      4,
      0,
      0,
      0,
      0,
      0,
      2,
      1,
      2,
      255,
      241,
    ]);
    expect(() => aac.validate(taggedAac), returnsNormally);
    expect(
      () => aac.validate(Uint8List.sublistView(taggedAac, 0, 11)),
      throwsFormatException,
    );
    expect(
      () => aac.validate(Uint8List.fromList(taggedAac)..[9] = 255),
      throwsFormatException,
    );
  });

  test(
    'media metadata update streams the original payload and rejects stale edits',
    () async {
      final note = await a.create('Original', sampleAudio, paper: 'media:m4a');
      final folder = await a.catalog.ensureFolder('Audio');
      final updated = await a.saveMediaMetadata(
        note.copy(title: 'Organized', folderId: folder.id, tags: ['Listening']),
      );
      expect(await a.load(updated.id), sampleAudio);
      final saved = (await a.list()).single;
      expect(saved.title, 'Organized');
      expect(saved.folderName, 'Audio');
      expect(saved.tags, ['Listening']);
      await expectLater(
        a.saveMediaMetadata(note.copy(title: 'Stale')),
        throwsFormatException,
      );
      final history = await a.recovery(id: note.id);
      final original = history.singleWhere((entry) => entry.note.id == note.id);
      expect(original.note.title, 'Original');
      expect(await a.recoveryPdf(original), sampleAudio);
    },
  );

  testWidgets('media tabs rename the file and move it to recoverable trash', (
    tester,
  ) async {
    final note = (await tester.runAsync(
      () => a.create('Original diagram', samplePng, paper: 'media:png'),
    ))!;
    final workspace = GlobalKey<DocumentWorkspaceState>();
    await tester.pumpWidget(
      MaterialApp(
        home: DocumentWorkspace(key: workspace, repository: a),
      ),
    );
    final media = find.byType(MediaPage);
    unawaited(workspace.currentState!.openNotebook(note));
    await settleFileIo(tester, () => media.evaluate().isNotEmpty);

    await tester.tap(
      find.descendant(of: media, matching: find.byTooltip('File menu')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rename'));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.enterText(find.byType(TextFormField), 'Renamed diagram');
    await tester.tap(find.text('Save'));
    await settleFileIo(
      tester,
      () =>
          find.byType(AlertDialog).evaluate().isEmpty &&
          find.text('Renamed diagram').evaluate().isNotEmpty,
    );
    expect((await tester.runAsync(a.list))!.single.title, 'Renamed diagram');

    await tester.tap(
      find.descendant(of: media, matching: find.byTooltip('File menu')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Move to Trash'));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.widgetWithText(FilledButton, 'Move to Trash'));
    await settleFileIo(tester, () => media.evaluate().isEmpty);
    expect(workspace.currentState!.openNotebookIds, isEmpty);
    expect(
      (await tester.runAsync(a.recovery))!.single.note.title,
      'Renamed diagram',
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
  test(
    'media survives folders, archive, backup, sync, deletion and restore',
    () async {
      final folder = await a.catalog.ensureFolder('Recordings');
      var note = await a.create('Voice', sampleAudio, paper: 'media:m4a');
      note = await a.save(
        note.copy(folderId: folder.id, tags: ['Lecture']),
        sampleAudio,
      );
      expect(note.isPdf, false);
      expect(note.isMedia, true);
      expect(note.documentPath, endsWith('.m4a'));
      final decoded = await LocalNotebookRepository.decodeValidated(
        await a.exportArchive(note),
      );
      expect(decoded.$1.mediaFormat!.kind, 'audio');
      expect(decoded.$2, sampleAudio);
      final remote = MemoryRemote();
      await NotebookSync(a, remote).run();
      await NotebookSync(b, remote).run();
      final copy = (await b.list()).single;
      expect(copy.tags, ['Lecture']);
      expect(b.catalog.folderName(copy.folderId), 'Recordings');
      expect(await b.load(copy.id), sampleAudio);
      final backup = await LibraryBackup(a).snapshot();
      final restored = await LibraryBackup(b).restore(backup);
      expect(restored, isNotEmpty);
      await a.delete(note.id);
      final trash = await a.recovery();
      final recovered = await a.restore(trash.single);
      expect(recovered.id, isNot(note.id));
      expect(await a.load(recovered.id), sampleAudio);
      final tasks = await KnowledgeStore(
        a,
      ).scan(const KnowledgeView('Tasks', openTasks: true));
      expect(tasks.hits, isEmpty);
      expect(tasks.warnings, isEmpty);
    },
  );
  test(
    'Markdown audio attachments and links to standalone media export and reimport',
    () async {
      var note = await MarkdownLibrary(a).create('Meeting');
      final image = await a.create('Photo', samplePng, paper: 'media:png');
      final (doc, path) = MarkdownDocument(
        '',
      ).withAttachment(sampleAudio, 'm4a');
      note = await a.save(
        note,
        doc
            .copy(
              source:
                  '[Voice]($path)\n\n[Photo](${MarkdownLibrary.linkTo(note, image)})',
            )
            .encode(),
      );
      final bundle = await MarkdownLibrary(a).exportBundle(note);
      final imported = await MarkdownLibrary(b).importBundle(bundle);
      expect(
        imported.where((n) => n.isMedia).single.mediaFormat!.kind,
        'image',
      );
      final text = imported.where((n) => n.isMarkdown).single;
      final restored = MarkdownDocument.decode(await b.load(text.id));
      expect(restored.assets[path], sampleAudio);
      expect(
        MarkdownLibrary.target(
          imported,
          text,
          markdownLinks(restored.source).last.href,
        )?.isMedia,
        true,
      );
    },
  );
  test(
    'media validation rejects renamed data and capture files are consumed safely',
    () async {
      expect(
        () => MediaFormat.of('mp3')!.validate(samplePng),
        throwsFormatException,
      );
      expect(
        () => MarkdownDocument('').withAttachment(Uint8List(0), 'm4a'),
        throwsFormatException,
      );
      final file = File('${root.path}/camera.png');
      await file.writeAsBytes(samplePng);
      final media = await MediaGateway.consumeCapture(file.path);
      expect(media.bytes, samplePng);
      expect(await file.exists(), true);
      await media.release();
      expect(await file.exists(), false);
      await file.writeAsBytes(samplePng);
      await expectLater(
        MediaGateway.consumeCapture(file.path, limit: 1),
        throwsFormatException,
      );
      expect(await file.readAsBytes(), samplePng);
      await MediaGateway.discardCapture(file.path);
      expect(await file.exists(), false);
    },
  );
}
