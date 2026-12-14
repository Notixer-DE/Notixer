import 'package:noter/ui/phone_toolbar.dart';
import 'dart:io';
import 'package:dart_pdf_editor/dart_pdf_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:noter/ui/noter_theme.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noter/data/catalog.dart';
import 'package:noter/data/document_session.dart';
import 'package:noter/data/notebook.dart';
import 'package:noter/data/paper.dart';
import 'package:noter/ui/document_tab.dart';
import 'package:noter/ui/editor.dart';
import 'package:noter/ui/editor_pane.dart';
import 'package:noter/ui/editor_toolbar.dart';
import 'widget_test.dart' show settleFileIo;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late LocalNotebookRepository repository;
  late DocumentSession session;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('noter-toolbar-');
    repository = LocalNotebookRepository(directory);
    final bytes = await createPaper('blank');
    final note = await repository.create('Toolbar', bytes);
    session = DocumentSession(
      note,
      bytes,
      repository,
      preferencesStore: PdfMemoryPreferencesStore(),
    );
    await Future.wait([session.ready, session.toolReady]);
  });
  tearDown(() async {
    session.dispose();
    await directory.delete(recursive: true);
  });

  bool selected(WidgetTester tester, String label) => tester
      .widget<PhoneButton>(
        find.byWidgetPredicate((w) => w is PhoneButton && w.label == label),
      )
      .selected;
  List<int> presets(WidgetTester tester) => [
    for (var i = 0; i < repository.catalog.presets.length; i++)
      if (tester
          .widget<PhoneButton>(find.byKey(ValueKey('pen-preset-$i')))
          .selected)
        i,
  ];

  Future<void> mount(WidgetTester tester, {PenPreset? preferred}) async {
    await tester.binding.setSurfaceSize(const Size(1600, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              EditorToolbar(
                menu: const SizedBox.shrink(),
                session: session,
                catalog: repository.catalog,
                preferredPreset: preferred,
                onTextSelection: () {},
                onTool: (_) {},
                onLasso: () {},
                onTape: () {},
                onImage: () {},
                onPreset: (_) {},
                onEditPreset: (_) {},
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
  }

  void apply(PenPreset preset) {
    session.editing.tool = PdfEditTool.values.byName(preset.tool);
    session.preferences
      ..color = Color(preset.color)
      ..strokeWidth = preset.width
      ..opacity = preset.opacity;
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    var done = false;
    final flushing = repository.flush().then((_) => done = true);
    for (var i = 0; i < 150 && !done; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    expect(done, isTrue);
    await flushing;
  }

  testWidgets('phone toolbar supports mouse, pen and touch in dark mode', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final tab = DocumentTabController(session.note.title);
    addTearDown(tab.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: NoterTheme.dark,
        home: EditorPage(
          note: session.note,
          bytes: session.editing.bytes,
          repository: repository,
          tabController: tab,
        ),
      ),
    );
    final pane = tester.state<EditorPaneState>(find.byType(EditorPane));
    await settleFileIo(tester, () => pane.widget.session.toolsReady);
    await tester.pumpAndSettle();
    final bar = find.byKey(const ValueKey('phone-pdf-bar'));
    final pen = find.byTooltip('Pen');
    expect(tester.getSize(pen), const Size(24, 20));
    final palette = find.byKey(const ValueKey('phone-pdf-colors'));
    expect(palette, findsNothing);
    final bounds = tester.getRect(find.byType(PdfEditorView));
    for (final (kind, label, tool) in [
      (PointerDeviceKind.mouse, 'Highlighter', PdfEditTool.highlight),
      (PointerDeviceKind.stylus, 'Eraser', PdfEditTool.eraser),
      (PointerDeviceKind.touch, 'Pen', PdfEditTool.ink),
    ]) {
      await tester.tap(find.byTooltip(label), kind: kind);
      await tester.pumpAndSettle();
      expect(pane.editing.tool, tool);
      expect(
        palette,
        tool == PdfEditTool.eraser ? findsNothing : findsOneWidget,
      );
      expect(tester.getRect(find.byType(PdfEditorView)), bounds);
      expect(tester.takeException(), isNull);
    }
    expect(tester.getSize(palette).height, 24);
    expect(tester.getTopLeft(palette).dy, tester.getBottomLeft(bar).dy);
    await tester.tap(
      find.byTooltip('Quick color · Teal'),
      kind: PointerDeviceKind.stylus,
    );
    await tester.pumpAndSettle();
    expect(pane.editing.color, const Color(0xFF238B7E));
    expect(tester.getRect(find.byType(PdfEditorView)), bounds);
    await tester.tap(find.byTooltip('File menu'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(CheckedPopupMenuItem<String>, 'Show color bar'),
    );
    await settleFileIo(tester, () => palette.evaluate().isEmpty);
    expect(repository.catalog.displayPreferences.phoneColors, isFalse);
    expect(tester.getRect(find.byType(PdfEditorView)), bounds);
    for (final (label, control) in [
      ('Current color', 'Color (hex)'),
      ('Stroke width', 'Opacity:'),
    ]) {
      final button = find.byTooltip(label);
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.textContaining(control), findsWidgets);
      expect(tester.getSize(bar).height, 24);
      expect(tester.getRect(find.byType(PdfEditorView)), bounds);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('Close tool settings'));
      await tester.pumpAndSettle();
    }
    final preset = find.byKey(const ValueKey('pen-preset-0'));
    await tester.ensureVisible(preset);
    await tester.pumpAndSettle();
    await tester.longPress(preset);
    await tester.pumpAndSettle();
    expect(find.text('Edit pen preset'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('File menu'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Toolbar size'));
    await tester.pumpAndSettle();
    for (final size in ['Small · 24 dp', 'Medium · 32 dp', 'Large · 48 dp']) {
      expect(find.text(size), findsOneWidget);
    }
    await tester.tap(find.text('Medium · 32 dp'));
    await settleFileIo(tester, () => tester.getSize(bar).height == 32);
    expect(tester.getSize(pen), const Size(30, 28));
    expect(pane.widget.session.ink.index.strokes, isEmpty);
    expect(tester.takeException(), isNull);
    await finish(tester);
  });

  testWidgets(
    'eraser diameter is independent of pen width and configurable for the side button',
    (tester) async {
      await mount(tester);
      session.editing.tool = PdfEditTool.eraser;
      await tester.pump();
      final originalWidth = session.preferences.strokeWidth;
      await tester.tap(find.byTooltip('Tool settings'));
      await tester.pumpAndSettle();
      final slider = find.byKey(const ValueKey('eraser-diameter'));
      await tester.ensureVisible(slider);
      final rect = tester.getRect(slider);
      await tester.tapAt(Offset(rect.right - 12, rect.center.dy));
      await tester.pump();
      expect(session.preferences.eraserRadius, greaterThan(8));
      expect(session.preferences.strokeWidth, originalWidth);
      expect(find.textContaining('Eraser diameter:'), findsOneWidget);
      await tester.tap(find.byTooltip('Close tool settings'));
      await tester.pumpAndSettle();
      await finish(tester);
    },
  );

  testWidgets(
    'tracks marker style across manual changes and shared pressure settings',
    (tester) async {
      final marker = repository.catalog.presets[2];
      apply(marker);
      await mount(tester);
      expect(selected(tester, 'Highlighter'), isTrue);
      expect(selected(tester, 'Pen'), isFalse);
      expect(presets(tester), [2]);
      for (final change in [
        () => session.preferences.color = Colors.red,
        () => session.preferences.strokeWidth = marker.width + 1,
        () => session.preferences.opacity = .7,
      ]) {
        change();
        await tester.pump();
        expect(presets(tester), isEmpty);
        apply(marker);
        await tester.pump();
        expect(presets(tester), [2]);
      }
      final changing = repository.catalog.drawingPreferences
          .setPressureSensitive('highlight', false);
      var done = false;
      changing.then((_) => done = true);
      for (var i = 0; i < 100 && !done; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump();
      }
      expect(done, isTrue);
      await tester.pump();
      expect(presets(tester), [2]);
      session.editing.tool = PdfEditTool.freeText;
      await tester.pump();
      expect(selected(tester, 'Insert text'), isTrue);
      expect(selected(tester, 'Highlighter'), isFalse);
      await finish(tester);
    },
  );

  testWidgets(
    'identical favourites have one winner and retain the clicked choice',
    (tester) async {
      final first = repository.catalog.presets.first;
      final duplicate = PenPreset(
        'Kopie',
        first.tool,
        first.color,
        first.width,
        first.opacity,
      );
      await tester.runAsync(() => repository.catalog.setPreset(1, duplicate));
      apply(first);
      await mount(tester, preferred: repository.catalog.presets[1]);
      expect(presets(tester), [1]);
      await finish(tester);
    },
  );

  testWidgets(
    'both split panes follow Read and Draw and retain the last preset',
    (tester) async {
      PdfViewer.debugAutoRenderWorkerEnabled = false;
      addTearDown(() => PdfViewer.debugAutoRenderWorkerEnabled = true);
      await tester.binding.setSurfaceSize(const Size(1600, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final tab = DocumentTabController(session.note.title);
      addTearDown(tab.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: EditorPage(
            note: session.note,
            bytes: session.editing.bytes,
            repository: repository,
            tabController: tab,
          ),
        ),
      );
      EditorPaneState pane(int index) =>
          tester.state<EditorPaneState>(find.byType(EditorPane).at(index));
      await settleFileIo(tester, () => pane(0).widget.session.toolsReady);
      expect(pane(0).widget.session.editing.tool, isNull);
      await tester.tap(find.byTooltip('File menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open second view'));
      final sameNote = find.text('Open the same note again');
      for (var i = 0; i < 200 && sameNote.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 30));
      }
      expect(sameNote, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 250));
      await tester.tap(sameNote);
      await settleFileIo(
        tester,
        () => find.byType(EditorPane).evaluate().length == 2,
      );

      final divider = find.byWidgetPredicate(
        (widget) =>
            widget is Semantics && widget.properties.label == 'View sizes',
      );
      final dividerFocus = find
          .descendant(of: divider, matching: find.byType(Focus))
          .first;
      Focus.of(
        tester.element(
          find
              .descendant(of: dividerFocus, matching: find.byType(MouseRegion))
              .first,
        ),
      ).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(tester.widget<Semantics>(divider).properties.value, '55 percent');

      pane(0).widget.onActivate();
      await tester.pump();
      final draw = find.byKey(const ValueKey('pdf-mode-draw'));
      final read = find.byKey(const ValueKey('pdf-mode-read'));
      await tester.tap(draw);
      await tester.pumpAndSettle();
      expect(pane(0).widget.session.editing.tool, PdfEditTool.ink);
      pane(1).widget.onActivate();
      await tester.pumpAndSettle();
      expect(pane(1).widget.session.editing.tool, PdfEditTool.ink);

      await tester.runAsync(
        () => repository.catalog.drawingPreferences.setPressureSensitive(
          'ink',
          false,
        ),
      );
      for (final index in [0, 1, 0]) {
        await tester.tap(find.byKey(ValueKey('pen-preset-$index')));
        await tester.pumpAndSettle();
        expect(pane(1).widget.session.pressureSensitive('ink'), isFalse);
        expect(
          pane(1).widget.session.preferences.color.toARGB32(),
          repository.catalog.presets[index].color,
        );
      }
      await tester.runAsync(repository.catalog.drawingPreferences.flush);
      final reopened = LibraryCatalog(repository.catalog.file);
      await tester.runAsync(reopened.load);
      expect(reopened.drawingPreferences.pressureSensitive('ink'), isFalse);
      reopened.drawingPreferences.dispose();
      reopened.dispose();

      await tester.tap(find.byKey(const ValueKey('pen-preset-2')));
      await settleFileIo(
        tester,
        () => pane(1).widget.session.editing.tool == PdfEditTool.highlight,
      );
      final ruler = find.byTooltip('Straight strokes (ruler)');
      bool rulerSelected() => selected(tester, 'Straight strokes (ruler)');
      expect(rulerSelected(), isFalse);
      await tester.tap(ruler);
      await settleFileIo(tester, rulerSelected);
      await tester.tap(find.byKey(const ValueKey('pen-preset-0')));
      await tester.pumpAndSettle();
      expect(rulerSelected(), isFalse);
      await tester.tap(find.byKey(const ValueKey('pen-preset-2')));
      await tester.pumpAndSettle();
      expect(rulerSelected(), isTrue);
      pane(1).toggleLasso();
      await tester.pumpAndSettle();
      expect(pane(1).lassoActive, isTrue);
      await tester.tap(read);
      await tester.pumpAndSettle();
      expect(repository.catalog.drawingPreferences.lastTool?.tool, 'highlight');
      await tester.tap(draw);
      await tester.pumpAndSettle();
      expect(pane(1).widget.session.editing.tool, PdfEditTool.highlight);

      pane(1).toggleLasso();
      await tester.pumpAndSettle();
      pane(0).widget.onActivate();
      await tester.pumpAndSettle();
      await tester.tap(read);
      await tester.pumpAndSettle();
      expect(pane(1).lassoActive, isFalse);
      expect(pane(0).widget.session.editing.tool, isNull);
      expect(tester.takeException(), isNull);
      await finish(tester);
    },
  );

  testWidgets(
    'lasso and tape show their own activity instead of the select tool',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1600, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: EditorPage(
            note: session.note,
            bytes: session.editing.bytes,
            repository: repository,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final pane = tester.state<EditorPaneState>(find.byType(EditorPane));
      pane.toggleLasso();
      await tester.pumpAndSettle();
      expect(selected(tester, 'Lasso selection'), isTrue);
      expect(selected(tester, 'Select'), isFalse);
      pane.toggleTape();
      await tester.pumpAndSettle();
      expect(selected(tester, 'Draw study cover'), isTrue);
      expect(selected(tester, 'Lasso selection'), isFalse);
      pane.normalTool();
      pane.widget.session.eraser.setBaseTool(PdfEditTool.highlight);
      await tester.pumpAndSettle();
      expect(selected(tester, 'Draw study cover'), isFalse);
      expect(selected(tester, 'Highlighter'), isTrue);
      await finish(tester);
    },
  );
}
