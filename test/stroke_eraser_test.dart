import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Color;
import 'package:dart_pdf_editor/dart_pdf_editor.dart';
import 'package:flutter/material.dart' hide Color;
import 'package:flutter_test/flutter_test.dart';
import 'package:noter/data/catalog.dart';
import 'package:noter/data/document_session.dart';
import 'package:noter/data/notebook.dart';
import 'package:noter/data/paper.dart';
import 'package:noter/data/ink.dart';
import 'package:noter/editor/ink_gestures.dart';
import 'package:noter/editor/pdf_stroke_eraser.dart';
import 'package:noter/ui/editor_toolbar.dart';
import 'package:noter/ui/ink_layer.dart';
import 'package:pdf_document/pdf_document.dart'
    show PdfAnnotationEditing, PdfRect;

void main() {
  late Directory root;
  late LocalNotebookRepository repo;
  late DocumentSession session;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('noter-stroke-eraser-');
    repo = LocalNotebookRepository(root);
    final bytes = await createPaper('blank');
    final note = await repo.create('Striche', bytes);
    session = DocumentSession(
      note,
      bytes,
      repo,
      preferencesStore: PdfMemoryPreferencesStore(),
      autosaveDelay: const Duration(days: 1),
      checkpointInterval: const Duration(days: 1),
    );
    await session.ready;
    await session.toolReady;
  });
  tearDown(() async {
    session.dispose();
    await repo.flush();
    await root.delete(recursive: true);
  });

  test('whole eraser removes a physical gesture across every cached chunk', () {
    final page = inkPageId(session.editing.document, 0);
    final live = LiveInk(session.ink);
    for (final y in [100.0, 200.0]) {
      live.begin(page, 0xff123456, 2);
      for (var i = 0; i < 300; i++) {
        live.add(20 + i * .5, y, .5);
      }
      live.finish();
    }
    final before = session.ink.index.strokes.toList();
    final group = before.first.group;
    expect(before.where((s) => s.group == group).length, greaterThan(1));
    final erase = InkEraserGesture(session.ink, page, 4, wholeStroke: true)
      ..add(const Offset(90, 100));
    erase.finish();
    expect(session.ink.index.strokes.every((s) => s.group != group), isTrue);
    expect(session.ink.index.strokes, isNotEmpty);
    session.editing.undo();
    expect(
      session.ink.index.strokes.map((s) => s.id),
      unorderedEquals(before.map((s) => s.id)),
    );
    session.editing.redo();
    expect(session.ink.index.strokes.every((s) => s.group != group), isTrue);
    final cancel = InkEraserGesture(session.ink, page, 4, wholeStroke: true)
      ..add(const Offset(90, 200));
    cancel.finish(cancel: true);
    expect(session.ink.hidden, isEmpty);
    expect(session.ink.index.strokes, isNotEmpty);
    live.dispose();
  });

  test(
    'legacy grouped PDF ink loses only the touched physical stroke with undo',
    () {
      session.preferences
        ..color = const Color(0xff123456)
        ..opacity = .75
        ..strokeWidth = 3;
      session.editing.addInkStroke(
        0,
        [(20, 100), (90, 100), (160, 100)],
        pressures: [.2, .6, .8],
      );
      session.editing.addInkStroke(
        0,
        [(20, 200), (90, 200), (160, 200)],
        pressures: [.3, .5, .7],
      );
      session.editing.finishInk();
      final before = session.editing.document.page(0).annotations.single;
      expect(before.inkList, hasLength(2));
      final erase = PdfWholeStrokeEraser(session.editing, 0, 4)
        ..add(const Offset(90, 100));
      erase.finish();
      final after = session.editing.document.page(0).annotations.single;
      expect(after.inkList, hasLength(1));
      expect(after.inkList!.single, before.inkList!.last);
      expect(after.color, before.color);
      expect(after.borderWidth, before.borderWidth);
      expect(after.appearanceOpacity, closeTo(before.appearanceOpacity, .001));
      session.editing.undo();
      expect(
        session.editing.document.page(0).annotations.single.inkList,
        hasLength(2),
      );
      session.editing.redo();
      expect(
        session.editing.document.page(0).annotations.single.inkList,
        hasLength(1),
      );
    },
  );

  test(
    'partial erasure separates physical remainders across cached chunks',
    () {
      final page = inkPageId(session.editing.document, 0);
      final live = LiveInk(session.ink)..begin(page, 0xff123456, 2);
      for (var i = 0; i < 450; i++) {
        live.add(20 + i * .5, 100, .5);
      }
      live.finish();
      final original = session.ink.index.strokes.toList();
      expect(original, hasLength(greaterThan(2)));
      final erase = InkEraserGesture(session.ink, page, 4)
        ..add(const Offset(135, 100));
      erase.finish();
      final remainders = session.ink.index.strokes.toList();
      expect(remainders.map((chunk) => chunk.group).toSet(), hasLength(2));
      final whole = InkEraserGesture(session.ink, page, 4, wholeStroke: true)
        ..add(const Offset(65, 100));
      whole.finish();
      expect(session.ink.index.strokes, isNotEmpty);
      expect(session.ink.index.strokes.every((s) => s.points[0] > 135), isTrue);
      session.editing.undo();
      session.editing.undo();
      expect(
        session.ink.index.strokes.map((s) => s.id),
        unorderedEquals(original.map((s) => s.id)),
      );
      expect(
        session.ink.index.strokes.map((s) => s.group).toSet(),
        hasLength(1),
      );
      live.dispose();
    },
  );

  for (final wholeStroke in [false, true]) {
    test(
      'eraser preserves a nearby thin highlighter (whole: $wholeStroke)',
      () {
        final page = inkPageId(session.editing.document, 0);
        final marker = InkStroke(
          id: 'thin-highlighter',
          page: page,
          order: 0,
          color: 0x59ffd740,
          width: 2,
          points: Float32List.fromList([20, 96, 0, 160, 96, .1]),
        );
        final pen = InkStroke(
          id: 'short-pen',
          page: page,
          order: 1,
          color: 0xff202020,
          width: 2,
          points: Float32List.fromList([85, 100.8, .5, 95, 100.8, .5]),
        );
        session.ink.apply(InkEdit(add: [marker, pen]));
        final erase =
            InkEraserGesture(session.ink, page, 4, wholeStroke: wholeStroke)
              ..add(const Offset(80, 100.8))
              ..add(const Offset(100, 100.8));
        expect(session.ink.hidden, contains(pen.id));
        expect(session.ink.hidden, isNot(contains(marker.id)));
        erase.finish();
        expect(session.ink.index.strokes, [marker]);

        final eraseMarker = InkEraserGesture(
          session.ink,
          page,
          4,
          wholeStroke: wholeStroke,
        )..add(const Offset(90, 100.2));
        expect(session.ink.hidden, contains(marker.id));
        eraseMarker.finish();
        expect(session.ink.index[marker.id], isNull);
      },
    );
  }

  test('an unsuccessful erase clears hidden strokes and preview fragments', () {
    final controller = _RejectingInk();
    final original = _line('1:0');
    controller.apply(InkEdit(add: [original]));
    final erase = InkEraserGesture(controller, original.page, 4)
      ..add(const Offset(90, 100));
    expect(controller.preview.strokes, isNotEmpty);
    expect(controller.hidden, contains(original.id));
    controller.reject = true;
    expect(erase.finish, throwsStateError);
    expect(controller.hidden, isEmpty);
    expect(controller.preview.strokes, isEmpty);
    expect(controller.index[original.id], original);
    controller.dispose();
  });

  test('one undo restores vector and legacy PDF ink sliced together', () {
    session.editing.apply(
      (pdf) => pdf.addInk(0, [
        [(20, 100), (90, 100), (160, 100)],
      ], strokeWidth: 2),
    );
    final editing = session.editing;
    final annotation = editing.document.page(0).annotations.single.inkList;
    final page = inkPageId(editing.document, 0);
    final original = _line(page);
    session.ink.apply(InkEdit(add: [original]));
    final erase = InkEraserGesture(session.ink, page, 4)
      ..add(const Offset(90, 100));
    editing.finishEraserWithPdf(erase.finish);
    expect(editing.sliceErase(0, [(89, 100), (90, 100)]), isTrue);
    expect(session.ink.index[original.id], isNull);
    expect(
      editing.document.page(0).annotations.single.inkList,
      isNot(annotation),
    );
    editing.undo();
    expect(session.ink.index[original.id], original);
    expect(editing.document.page(0).annotations.single.inkList, annotation);
  });

  test('whole eraser previews highlight quads and ignores gaps', () {
    const quads = [PdfRect(20, 140, 120, 150), PdfRect(25, 100, 75, 110)];
    session.editing.apply((pdf) => pdf.addHighlight(0, quads));
    final gap = PdfWholeStrokeEraser(session.editing, 0, 4);
    expect(gap.add(const Offset(105, 110)), isFalse);
    expect(gap.preview, isEmpty);
    gap.finish();
    expect(session.editing.document.page(0).annotations, hasLength(1));
    final erase = PdfWholeStrokeEraser(session.editing, 0, 4);
    expect(erase.add(const Offset(35, 145)), isTrue);
    expect(erase.preview, orderedEquals(quads));
    expect(session.editing.document.page(0).annotations, hasLength(1));
    erase.finish();
    expect(session.editing.document.page(0).annotations, isEmpty);
  });

  testWidgets('eraser mode is configurable and survives a catalog restart', (
    tester,
  ) async {
    final drawing = repo.catalog.drawingPreferences;
    session.editing.tool = PdfEditTool.eraser;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EditorToolbar(
            menu: const SizedBox.shrink(),
            session: session,
            catalog: repo.catalog,
            onTextSelection: () {},
            onTool: (_) {},
            onLasso: () {},
            onTape: () {},
            onImage: () {},
            onPreset: (_) {},
            onEditPreset: (_) {},
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip('Tool settings'));
    await tester.pumpAndSettle();
    final toggle = tester.widget<SwitchListTile>(
      find.byKey(const ValueKey('whole-stroke-eraser')),
    );
    expect(toggle.value, isFalse);
    await tester.runAsync(() async {
      toggle.onChanged!(true);
      await drawing.flush();
    });
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<SwitchListTile>(
            find.byKey(const ValueKey('whole-stroke-eraser')),
          )
          .value,
      isTrue,
    );
    final reopened = LibraryCatalog(repo.catalog.file);
    await tester.runAsync(reopened.load);
    expect(reopened.drawingPreferences.wholeStrokeEraser, isTrue);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });
}

InkStroke _line(String page) => InkStroke(
  id: 'eraser-line',
  page: page,
  order: 0,
  color: 0xff123456,
  width: 2,
  points: Float32List.fromList([20, 100, .5, 90, 100, .5, 160, 100, .5]),
);

class _RejectingInk extends InkController {
  _RejectingInk() : super(InkDocument(generation: 'eraser-limit'));

  bool reject = false;

  @override
  void apply(InkEdit edit) {
    if (reject) throw StateError('ink limit');
    super.apply(edit);
  }
}
