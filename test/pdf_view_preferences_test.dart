import 'dart:io';

import 'package:dart_pdf_editor/dart_pdf_editor.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noter/data/document_session.dart';
import 'package:noter/data/notebook.dart';
import 'package:noter/data/paper.dart';
import 'package:noter/ui/editor.dart';
import 'package:noter/ui/editor_pane.dart';

import 'widget_test.dart' show settleFileIo;

Finder _painter(String name) => find.byWidgetPredicate(
  (widget) =>
      widget is CustomPaint && widget.painter.runtimeType.toString() == name,
);

void main() {
  testWidgets(
    'rulers are optional in continuous, single-page and split views',
    (tester) async {
      final (repository, bytes, note) = (await tester.runAsync(() async {
        final directory = await Directory.systemTemp.createTemp(
          'noter-rulers-',
        );
        addTearDown(() => directory.delete(recursive: true));
        final repository = LocalNotebookRepository(directory);
        final bytes = await createPaper('blank', pages: 2);
        final note = await repository.create('Source', bytes);
        await repository.create('Reference', bytes);
        await repository.catalog.drawingPreferences.setStraightStrokes(true);
        return (repository, bytes, note);
      }))!;
      await tester.binding.setSurfaceSize(const Size(1300, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: EditorPage(note: note, bytes: bytes, repository: repository),
        ),
      );
      final pane = tester.state<EditorPaneState>(find.byType(EditorPane));
      await settleFileIo(
        tester,
        () =>
            pane.viewer.globalRectOf(
              0,
              pane.editing.document.page(0).cropBox,
            ) !=
            null,
      );
      final rulers = _painter('_PageRulerPainter');
      expect(rulers, findsNothing);
      Future<void> menu(String name) async {
        await tester.tap(find.byTooltip('Tools and export'));
        await tester.pumpAndSettle();
        final target = find.ancestor(
          of: find.text(name),
          matching: find.bySubtype<PopupMenuItem<String>>(),
        );
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target.hitTestable());
        await tester.pump();
      }

      await menu('Open second view');
      final reference = find.text('Reference');
      for (var i = 0; i < 80 && reference.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)),
        );
        await tester.pump(const Duration(milliseconds: 30));
      }
      expect(reference, findsOneWidget);
      await tester.tap(reference);
      await settleFileIo(
        tester,
        () => find.byType(EditorPane).evaluate().length >= 2,
      );
      final panes = tester
          .stateList<EditorPaneState>(find.byType(EditorPane))
          .toList();
      final primary = panes.first;
      final secondary = panes.last;
      secondary.toggleSinglePage();
      await settleFileIo(
        tester,
        () =>
            secondary.viewer.globalRectOf(
              0,
              secondary.editing.document.page(0).cropBox,
            ) !=
            null,
      );
      expect(rulers, findsNothing);
      final geometry = [
        for (final part in panes)
          (part.viewer.currentPage, part.viewer.zoom, part.editing.revisionId),
      ];
      await menu('Show page rulers');
      await settleFileIo(
        tester,
        () => panes.every(
          (part) => part.widget.session.preferences.showPageRulers,
        ),
      );
      for (final finder in find.byType(EditorPane).evaluate()) {
        expect(
          find.descendant(of: find.byWidget(finder.widget), matching: rulers),
          findsWidgets,
        );
      }
      expect([
        for (final part in panes)
          (part.viewer.currentPage, part.viewer.zoom, part.editing.revisionId),
      ], geometry);
      final reopened = LocalNotebookRepository(repository.directory);
      await tester.runAsync(reopened.catalog.displayPreferences.load);
      expect(reopened.catalog.displayPreferences.showPdfPageRulers, isTrue);
      await menu('Show page rulers');
      await settleFileIo(tester, () => rulers.evaluate().isEmpty);
      expect(primary.widget.session.preferences.showPageRulers, isFalse);
      expect(secondary.widget.session.preferences.showPageRulers, isFalse);
      expect(repository.catalog.drawingPreferences.straightStrokes, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'mouse pen cursor follows a consumed stroke and clears when it leaves',
    (tester) async {
      var disposed = false;
      final session = (await tester.runAsync(() async {
        final directory = await Directory.systemTemp.createTemp(
          'noter-pen-pointer-',
        );
        addTearDown(() => directory.delete(recursive: true));
        final repo = LocalNotebookRepository(directory);
        final bytes = await createPaper('blank');
        final note = await repo.create('Drawing', bytes);
        final session = DocumentSession(
          note,
          bytes,
          repo,
          preferencesStore: PdfMemoryPreferencesStore(),
        );
        addTearDown(() {
          if (!disposed) session.dispose();
        });
        await Future.wait([session.ready, session.toolReady]);
        return session;
      }))!;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: EditorPane(
              session: session,
              active: true,
              split: false,
              onActivate: () {},
              startDrawing: true,
            ),
          ),
        ),
      );
      final pane = tester.state<EditorPaneState>(find.byType(EditorPane));
      final preview = _painter('_HoverCursorPainter');
      await settleFileIo(
        tester,
        () =>
            preview.evaluate().isNotEmpty &&
            pane.viewer.globalRectOf(
                  0,
                  pane.editing.document.page(0).cropBox,
                ) !=
                null,
      );
      final page = pane.viewer.globalRectOf(
        0,
        pane.editing.document.page(0).cropBox,
      )!;
      final start = page.center;
      final end = start + const Offset(45, 54);
      final mouse = TestPointer(3, PointerDeviceKind.mouse);
      Offset? cursor() {
        final dynamic painter = tester
            .widget<CustomPaint>(preview.first)
            .painter;
        final Offset? at = painter.penCursor as Offset?;
        return at == null ? null : tester.getTopLeft(preview.first) + at;
      }

      Future<void> deliver(PointerEvent event) async {
        if (!pane.handleCustomInput(event)) {
          await tester.sendEventToBinding(event);
        }
        await tester.pump();
      }

      await deliver(mouse.hover(start));
      expect(cursor(), start);
      await deliver(mouse.down(start));
      await deliver(mouse.move(end));
      expect(cursor(), end);
      await deliver(mouse.up());
      expect(cursor(), end);
      expect(session.ink.index.strokes, hasLength(1));
      await deliver(mouse.down(end));
      await deliver(mouse.move(start));
      await deliver(mouse.cancel());
      expect(cursor(), isNull);
      await deliver(mouse.hover(start));
      expect(cursor(), start);
      pane.editing.tool = PdfEditTool.select;
      await tester.pump();
      pane.editing.tool = PdfEditTool.ink;
      await tester.pump();
      expect(cursor(), isNull);
      await deliver(mouse.hover(start));
      await deliver(mouse.hover(const Offset(-10, -10)));
      expect(cursor(), isNull);
      pane.viewer.setZoom(pane.viewer.zoom * 1.25);
      await tester.pump();
      final pointAtZoom = tester
          .getRect(preview.first)
          .intersect(tester.getRect(find.byType(PdfViewer)))
          .center;
      await deliver(mouse.hover(pointAtZoom));
      expect(cursor(), pointAtZoom);
      await tester.pumpWidget(const SizedBox.shrink());
      session.dispose();
      disposed = true;
    },
  );
}
