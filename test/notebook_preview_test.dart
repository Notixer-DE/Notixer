import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noter/data/markdown_document.dart';
import 'package:noter/data/notebook.dart';
import 'package:noter/data/paper.dart';
import 'package:noter/ui/notebook_preview.dart';
import 'package:noter/ui/library.dart';
import 'package:noter/ui/noter_theme.dart';
import 'package:pdf_document/pdf_document.dart';

import 'widget_test.dart' show settleFileIo;

class _Repository extends LocalNotebookRepository {
  _Repository(super.directory);
  int loads = 0, concurrent = 0, maximum = 0;
  int markdownLoads = 0;
  bool fail = false;
  Completer<void>? pdfStarted, releasePdf;
  @override
  Future<Uint8List> load(String id) {
    markdownLoads++;
    return super.load(id);
  }

  @override
  Future<Uint8List> loadPdf(String id) async {
    loads++;
    concurrent++;
    if (concurrent > maximum) maximum = concurrent;
    try {
      pdfStarted?.complete();
      await releasePdf?.future;
      if (fail) throw const FormatException('unreadable preview');
      return await super.loadPdf(id);
    } finally {
      concurrent--;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late _Repository repository;
  late Notebook note;
  late NotebookPreviewCache cache;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('noter-preview-');
    repository = _Repository(directory);
    final document = PdfDocument.open(await createPaper('lined'));
    final editor = PdfEditor(document)
      ..appendPagesFrom(PdfDocument.open(await createPaper('grid')));
    note = await repository.create('Note', editor.save());
    cache = NotebookPreviewCache(repository);
  });
  tearDown(() async {
    cache.dispose();
    await directory.delete(recursive: true);
  });

  test('extracts and caches only the first page of a document', () async {
    final first = await cache.load(note, () => true);
    expect(first, isNotNull);
    expect(first!.pageCount, 1);
    expect(await cache.load(note, () => true), same(first));
    expect(repository.loads, 1);
    await cache.load(
      note.copy(modified: note.modified.add(const Duration(seconds: 1))),
      () => true,
    );
    expect(repository.loads, 2);
  });

  testWidgets(
    'Files grid loads only after scrolling and reuses rendered PDFs',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.runAsync(() async {
        final bytes = await createPaper('lined');
        for (var i = 0; i < 24; i++) {
          await repository.create('Document $i', bytes);
        }
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: NoterTheme.light,
          home: LibraryPage(repository: repository),
        ),
      );
      await settleFileIo(
        tester,
        () => find.text('Document 23').evaluate().isNotEmpty,
      );
      expect(repository.loads, 0);
      await tester.tap(find.byTooltip('Grid view'));
      final tiles = find.byType(NotebookGridPdfPreview);
      final rasters = find.descendant(
        of: tiles,
        matching: find.byType(RawImage),
      );
      await settleFileIo(tester, () => rasters.evaluate().length >= 2);
      final first = tester.widget<RawImage>(rasters.first).image!.clone();
      addTearDown(first.dispose);
      expect(first.width, lessThanOrEqualTo(448));
      expect(first.height, lessThanOrEqualTo(448));

      final position = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position;
      final gesture = await tester.startGesture(const Offset(170, 660));
      await gesture.moveBy(const Offset(0, -40));
      await tester.pump();
      final duringScroll = repository.loads;
      for (var i = 0; i < 4; i++) {
        await gesture.moveBy(const Offset(0, -420));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pump(const Duration(milliseconds: 450));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 16));
      expect(position.pixels, greaterThan(1100));
      expect(repository.loads, duringScroll);
      expect(rasters, findsNothing);
      await gesture.up();
      await tester.pumpAndSettle();
      await settleFileIo(tester, () => rasters.evaluate().isNotEmpty);
      expect(repository.loads, greaterThan(duringScroll));

      position.jumpTo(0);
      await settleFileIo(tester, () => rasters.evaluate().isNotEmpty);
      expect(
        tester.widget<RawImage>(rasters.first).image!.isCloneOf(first),
        isTrue,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      var flushed = false;
      repository.flush().then((_) => flushed = true);
      await settleFileIo(tester, () => flushed);
    },
  );

  test('serializes work and evicts older cached documents', () async {
    final requests = [
      for (var i = 0; i < 26; i++)
        cache.load(
          note.copy(modified: note.modified.add(Duration(seconds: i))),
          () => true,
        ),
    ];
    expect(await Future.wait(requests), everyElement(isNotNull));
    expect(repository.maximum, 1);
    expect(repository.loads, 26);
    await cache.load(note, () => true);
    expect(repository.loads, 27);
  });

  test('a new visible card can reuse a request from a disposed card', () async {
    final old = cache.load(note, () => false);
    final current = cache.load(note, () => true);
    expect(current, same(old));
    expect(await current, isNotNull);
    expect(repository.loads, 1);
  });

  test('reuses Markdown previews until the file revision changes', () async {
    var markdown = await repository.create(
      'Checklist',
      MarkdownDocument('- [ ] Draft\n- [x] Done').encode(),
      paper: 'markdown',
    );
    expect(await cache.loadMarkdown(markdown, () => false), isNull);
    expect(repository.markdownLoads, 0);
    final first = cache.loadMarkdown(markdown, () => true);
    expect(cache.loadMarkdown(markdown, () => true), same(first));
    expect((await first)?.$2, 1);
    expect((await first)?.$3, 2);
    expect(repository.markdownLoads, 1);

    markdown = await repository.save(
      markdown.copy(
        modified: markdown.modified.add(const Duration(seconds: 1)),
      ),
      MarkdownDocument('- [x] Done').encode(),
    );
    expect((await cache.loadMarkdown(markdown, () => true))?.$3, 1);
    expect(repository.markdownLoads, 2);
  });

  test('waiting for a PDF does not delay a Markdown preview', () async {
    final markdown = await repository.create(
      'Checklist',
      MarkdownDocument('- [ ] Draft').encode(),
      paper: 'markdown',
    );
    repository.pdfStarted = Completer<void>();
    final blocking = repository.releasePdf = Completer<void>();
    final pdfPreview = cache.load(note, () => true);
    await repository.pdfStarted!.future;
    try {
      final preview = await cache
          .loadMarkdown(markdown, () => true)
          .timeout(const Duration(seconds: 3));
      expect(preview?.$3, 1);
    } finally {
      blocking.complete();
    }
    expect(await pdfPreview, isNotNull);
  });

  test(
    'skips offscreen or disposed work and tolerates unreadable PDFs',
    () async {
      expect(await cache.load(note, () => false), isNull);
      expect(repository.loads, 0);
      repository.fail = true;
      expect(await cache.load(note, () => true), isNull);
      expect(repository.loads, 1);
      repository.fail = false;
      expect(await cache.load(note, () => true), isNotNull);
      expect(repository.loads, 2);
      cache.dispose();
      expect(await cache.load(note, () => true), isNull);
      expect(repository.loads, 2);
    },
  );
}
