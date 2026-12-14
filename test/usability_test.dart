import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noter/data/display_preferences.dart';
import 'package:noter/data/markdown_library.dart';
import 'package:noter/data/notebook.dart';
import 'package:noter/sync/sync_controller.dart';
import 'package:noter/ui/customization.dart';
import 'package:noter/ui/library.dart';
import 'package:noter/ui/noter_theme.dart';
import 'markdown_widget_test.dart' show markdownIo;

class _Stalled extends SyncController {
  _Stalled(super.repository);
  final wait = Completer<void>();
  @override
  bool busy = false;
  @override
  bool get canCancel => busy;
  @override
  Future<void> load() async {
    enabled = automatic = true;
  }

  @override
  Future<void> synchronize({String? noteId, bool onlyIfChanged = false}) async {
    busy = true;
    notifyListeners();
    await wait.future;
    busy = false;
    notifyListeners();
  }
}

void main() {
  late Directory dir;
  late LocalNotebookRepository repo;
  late DisplayPreferences display;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('notixer-usability');
    repo = LocalNotebookRepository(dir);
    display = repo.catalog.displayPreferences;
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });
  test(
    'switching input profiles restores independent sizes and tools',
    () async {
      await display.selectProfile(PdfDensity.minimal);
      await display.setPdfDensity(PdfDensity.micro);
      await display.set('favoriteTools', ['Ruler']);
      await display.selectProfile(PdfDensity.standard);
      expect(display.density, PdfDensity.standard);
      await display.set('favoriteTools', ['Pen']);
      await display.reload();
      await display.selectProfile(PdfDensity.minimal);
      expect(display.density, PdfDensity.minimal);
      expect(display.pdfDensity, PdfDensity.micro);
      expect(display.strings('favoriteTools'), ['Ruler']);
      await display.selectProfile(PdfDensity.standard);
      expect(display.strings('favoriteTools'), ['Pen']);
    },
  );
  test('profiles, palette, tools and theme survive reopening', () async {
    await display.setDensity(PdfDensity.micro);
    await display.update({
      'accent': accents[2],
      'amoled': true,
      'toolOrder': ['Ruler', 'Ruler', 'old tool'],
      'hiddenTools': ['Pen'],
      'favoriteTools': ['Undo'],
    });
    for (final c in [1, 2, 1, 3, 4, 5, 6]) {
      await display.rememberColor(c);
    }
    final again = DisplayPreferences(display.file);
    await again.load();
    expect(again.pdfDensity, PdfDensity.micro);
    expect(again.density, PdfDensity.micro);
    expect(toolOrder(again).first, 'Ruler');
    expect(toolOrder(again).length, tools.length);
    expect(again.strings('recentColors'), ['6', '5', '4', '3', '1']);
    expect(again.strings('hiddenTools'), ['Pen']);
    expect(again.strings('favoriteTools'), ['Undo']);
    final theme = NoterTheme.personalized(Brightness.dark, again);
    expect(theme.scaffoldBackgroundColor, Colors.black);
    expect(
      theme.colorScheme.primary,
      isNot(NoterTheme.dark.colorScheme.primary),
    );
    expect(theme.listTileTheme.minTileHeight, 40);
  });
  test('an open file cannot be replaced by an in-flight download', () async {
    final note = await MarkdownLibrary(repo).create('Local');
    final before = await repo.snapshotForSync(note.id);
    final opening = <String>{};
    final task = repo.applySync(
      note.id,
      before!.raw,
      null,
      isOpen: opening.contains,
    );
    opening.add(note.id);
    await expectLater(task, throwsA(isA<OpenDuringSync>()));
    expect((await repo.list()).single.title, 'Local');
  });
  testWidgets('files stay accessible during a stalled startup sync', (
    tester,
  ) async {
    final sync = _Stalled(repo);
    await tester.runAsync(
      () => MarkdownLibrary(repo).create('Available offline'),
    );
    bool opened = false;
    await tester.pumpWidget(
      MaterialApp(
        home: LibraryPage(
          repository: repo,
          syncController: sync,
          onOpenNotebook: (note, {bool newlyCreated = false}) async {
            opened = true;
          },
        ),
      ),
    );
    await markdownIo(tester, () => sync.busy);
    await tester.ensureVisible(find.text('Available offline'));
    await tester.tap(find.text('Available offline'));
    await tester.pump();
    expect(opened, isTrue);
    expect(sync.busy, isTrue);
    sync.wait.complete();
    await markdownIo(tester, () => !sync.busy);
    await tester.pumpWidget(const SizedBox());
    sync.dispose();
  });
  testWidgets('settings search and tool customization work on a small phone', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsIndex(items: const [], display: display),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'customize');
    await tester.pumpAndSettle();
    expect(find.text('Interface size'), findsNothing);
    await tester.tap(find.text('Customize toolbar'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Show Pen'));
    await tester.tap(find.byTooltip('Favorite Highlighter'));
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    await markdownIo(
      tester,
      () => display.strings('hiddenTools').contains('Pen'),
    );
    expect(display.strings('favoriteTools'), ['Highlighter']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('settings adapt to large type and all interface sizes', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final size in PdfDensity.values) {
      await tester.runAsync(() => display.setDensity(size));
      await tester.pumpWidget(
        MaterialApp(
          theme: NoterTheme.personalized(Brightness.light, display),
          home: Scaffold(
            body: SettingsIndex(items: const [], display: display),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox());
  });
}
