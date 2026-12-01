import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dart_pdf_editor/dart_pdf_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noter/data/keyboard_shortcuts.dart';
import 'package:noter/data/markdown_library.dart';
import 'package:noter/data/notebook.dart';
import 'package:noter/data/markdown_document.dart';
import 'package:noter/data/todo_list.dart';
import 'package:noter/data/paper.dart';
import 'package:noter/ui/document_workspace.dart';
import 'package:noter/ui/workspace_navigation.dart';
import 'package:noter/ui/editor_pane.dart';
import 'package:noter/ui/keyboard_settings.dart';
import 'package:noter/ui/knowledge_page.dart';
import 'package:noter/ui/library.dart';
import 'package:noter/ui/quick_switcher.dart';
import 'package:noter/ui/markdown_editor.dart';
import 'package:noter/ui/todo_list_page.dart';

import 'widget_test.dart' show settleFileIo;

Future<void> _control(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
}

Future<void> _controlAlt(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
  await _control(tester, key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
}

Future<void> _controlShift(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await _control(tester, key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
}

void main() {
  test('all shortcut sections have distinct default bindings', () {
    expect(
      AppShortcut.values.map((action) => action.section).toSet(),
      ShortcutSection.values.toSet(),
    );
    expect(
      AppShortcut.values.map((action) => action.defaultBinding.keys).toSet(),
      hasLength(AppShortcut.values.length),
    );
  });
  test(
    'new PDF defaults preserve existing custom bindings on upgrade',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'noter-shortcuts-upgrade-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/shortcuts.json');
      final customSearch = AppShortcut.pdfHighlighter.defaultBinding;
      await file.writeAsString(
        jsonEncode({AppShortcut.knowledgeSearch.name: customSearch.toJson()}),
      );

      final shortcuts = KeyboardShortcuts(file);
      addTearDown(shortcuts.dispose);
      await shortcuts.load();
      expect(shortcuts[AppShortcut.knowledgeSearch]?.keys, customSearch.keys);
      expect(shortcuts[AppShortcut.pdfHighlighter], isNull);
      expect(
        shortcuts[AppShortcut.pdfEraser]?.keys,
        AppShortcut.pdfEraser.defaultBinding.keys,
      );

      await shortcuts.assign(
        AppShortcut.pdfHighlighter,
        const SingleActivator(LogicalKeyboardKey.f6),
      );
      final reopened = KeyboardShortcuts(file);
      addTearDown(reopened.dispose);
      await reopened.load();
      expect(
        reopened[AppShortcut.pdfHighlighter]?.trigger,
        LogicalKeyboardKey.f6,
      );
      expect(reopened[AppShortcut.knowledgeSearch]?.keys, customSearch.keys);
    },
  );

  test(
    'removing and resetting one shortcut preserves other assignments',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'noter-shortcut-reset-',
      );
      addTearDown(() => root.delete(recursive: true));
      final file = File('${root.path}/shortcuts.json');
      final shortcuts = KeyboardShortcuts(file);
      addTearDown(shortcuts.dispose);
      const custom = SingleActivator(LogicalKeyboardKey.f6);
      await shortcuts.assign(AppShortcut.pdfHighlighter, custom);
      await shortcuts.unassign(AppShortcut.quickSwitcher);
      final reopened = KeyboardShortcuts(file);
      addTearDown(reopened.dispose);
      await reopened.load();
      expect(reopened[AppShortcut.quickSwitcher], isNull);
      await reopened.resetAction(AppShortcut.quickSwitcher);
      expect(
        reopened[AppShortcut.quickSwitcher]?.keys,
        AppShortcut.quickSwitcher.defaultBinding.keys,
      );
      expect(reopened[AppShortcut.pdfHighlighter]?.keys, custom.keys);
    },
  );

  testWidgets(
    'PDF tools and page navigation honor reassigned shortcuts',
    (tester) async {
      final (root, repository, note) = (await tester.runAsync(() async {
        final root = await Directory.systemTemp.createTemp(
          'noter-pdf-shortcuts-',
        );
        final repository = LocalNotebookRepository(root);
        final note = await repository.create(
          'Keyboard PDF',
          await createPaper('blank', pages: 3),
        );
        return (root, repository, note);
      }))!;
      addTearDown(() => root.delete(recursive: true));
      await tester.pumpWidget(
        MaterialApp(
          home: DocumentWorkspace(
            repository: repository,
            initialArea: WorkspaceArea.files,
          ),
        ),
      );
      await settleFileIo(
        tester,
        () => find.text(note.title).evaluate().isNotEmpty,
      );
      await _control(tester, LogicalKeyboardKey.comma);
      final keyboardEntry = find.widgetWithText(ListTile, 'Keyboard shortcuts');
      await settleFileIo(tester, () => keyboardEntry.evaluate().isNotEmpty);
      await tester.tap(keyboardEntry);
      final settings = find.byType(KeyboardSettingsPage);
      await settleFileIo(tester, () => settings.evaluate().isNotEmpty);

      Future<void> assign(String label, LogicalKeyboardKey key) async {
        final item = find.widgetWithText(ListTile, label);
        final filter = find.widgetWithText(TextField, 'Find a shortcut');
        await tester.enterText(filter, label);
        await tester.pump();
        await tester.ensureVisible(item);
        await tester.pumpAndSettle();
        await tester.tap(item);
        await tester.pumpAndSettle();
        expect(find.widgetWithText(AlertDialog, label), findsOneWidget);
        await tester.sendKeyEvent(key);
        await tester.pump();
        await tester.tap(find.widgetWithText(FilledButton, 'Save'));
        await settleFileIo(
          tester,
          () => find
              .descendant(of: item, matching: find.text(key.keyLabel))
              .evaluate()
              .isNotEmpty,
        );
      }

      await assign('Next PDF page', LogicalKeyboardKey.f7);
      await assign('Highlighter', LogicalKeyboardKey.f6);
      await tester.pageBack();
      await settleFileIo(tester, () => settings.evaluate().isEmpty);
      await tester.tap(find.byKey(const ValueKey('workspace-files')));
      await settleFileIo(
        tester,
        () => find.text(note.title).evaluate().isNotEmpty,
      );
      await tester.tap(find.text(note.title));

      final editor = find.byType(EditorPane);
      await settleFileIo(
        tester,
        () =>
            editor.evaluate().isNotEmpty &&
            tester.state<EditorPaneState>(editor).widget.session.toolsReady,
      );
      final pane = tester.state<EditorPaneState>(editor);
      expect(find.byKey(const ValueKey('pdf-mode-read')), findsOneWidget);
      expect(pane.editing.tool, isNull);
      expect(find.byTooltip('Next page (F7)'), findsOneWidget);
      await _controlAlt(tester, LogicalKeyboardKey.keyE);
      expect(pane.editing.tool, PdfEditTool.eraser);
      await tester.sendKeyEvent(LogicalKeyboardKey.f6);
      expect(pane.editing.tool, PdfEditTool.highlight);
      await tester.pump();
      expect(find.byTooltip('Highlighter (F6)'), findsOneWidget);
      await _controlAlt(tester, LogicalKeyboardKey.keyD);
      expect(pane.editing.tool, PdfEditTool.ink);
      await tester.sendKeyEvent(LogicalKeyboardKey.f7);
      await settleFileIo(tester, () => pane.viewer.currentPage == 1);
      await _control(tester, LogicalKeyboardKey.pageUp);
      await settleFileIo(tester, () => pane.viewer.currentPage == 0);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(repository.flush);
    },
    timeout: const Timeout(Duration(seconds: 40)),
  );

  test('the stock Ctrl+K moves to quick switcher when a profile upgrades', () {
    final migrated = KeyboardShortcuts.decodeBindings({
      'defaultsVersion': 2,
      AppShortcut.knowledgeSearch.name: const SingleActivator(
        LogicalKeyboardKey.keyK,
        control: true,
      ).toJson(),
    });
    expect(
      migrated[AppShortcut.quickSwitcher]?.keys,
      AppShortcut.quickSwitcher.defaultBinding.keys,
    );
    expect(
      migrated[AppShortcut.knowledgeSearch]?.keys,
      AppShortcut.knowledgeSearch.defaultBinding.keys,
    );
  });

  testWidgets(
    'quick switcher opens files with arrows and Enter and remembers recent files',
    (tester) async {
      final (root, repository) = (await tester.runAsync(() async {
        final root = await Directory.systemTemp.createTemp(
          'noter-quick-switcher-',
        );
        final repository = LocalNotebookRepository(root);
        final markdown = MarkdownLibrary(repository);
        await markdown.create('First Meeting');
        await markdown.create('Second Meeting');
        return (root, repository);
      }))!;
      addTearDown(() => root.delete(recursive: true));
      await tester.pumpWidget(
        MaterialApp(home: DocumentWorkspace(repository: repository)),
      );
      await settleFileIo(
        tester,
        () => find.text('Due to-dos').evaluate().isNotEmpty,
      );
      await _control(tester, LogicalKeyboardKey.keyK);
      final picker = find.byType(QuickSwitcher);
      await settleFileIo(
        tester,
        () =>
            picker.evaluate().isNotEmpty &&
            find.byType(LinearProgressIndicator).evaluate().isEmpty,
      );
      final search = find.descendant(
        of: picker,
        matching: find.byType(TextField),
      );
      await tester.enterText(search, 'meeting markdown');
      final match = find.descendant(
        of: picker,
        matching: find.byType(ListTile),
      );
      await settleFileIo(tester, () => match.evaluate().length == 2);
      final title = (tester.widget<ListTile>(match.last).title! as Text).data!;
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(tester.widget<ListTile>(match.last).selected, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settleFileIo(
        tester,
        () => find.byType(MarkdownEditorPage).evaluate().isNotEmpty,
      );
      await _control(tester, LogicalKeyboardKey.keyK);
      await settleFileIo(
        tester,
        () => find
            .descendant(of: picker, matching: find.text(title))
            .evaluate()
            .isNotEmpty,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(picker, findsNothing);
      final state = tester.state<DocumentWorkspaceState>(
        find.byType(DocumentWorkspace),
      );
      var saved = false;
      unawaited(state.saveAll().then((value) => saved = value));
      await settleFileIo(tester, () => saved);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'default shortcuts support Cmd on macOS and repeated zoom',
    (tester) async {
      final shortcuts = KeyboardShortcuts(File('.unused-shortcut-settings'));
      addTearDown(shortcuts.dispose);
      final actions = <AppShortcut>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Focus(
            autofocus: true,
            onKeyEvent: (_, event) {
              final action = shortcuts.match(event);
              if (action == null) return KeyEventResult.ignored;
              actions.add(action);
              return KeyEventResult.handled;
            },
            child: const SizedBox(),
          ),
        ),
      );
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyEvent(LogicalKeyboardKey.numpad0);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.equal);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.equal);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.equal);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(actions, [
        AppShortcut.quickSwitcher,
        AppShortcut.resetZoom,
        AppShortcut.zoomIn,
        AppShortcut.zoomIn,
      ]);
      expect(shortcuts.displayLabel(AppShortcut.quickSwitcher), 'Cmd + K');
    },
    variant: const TargetPlatformVariant({TargetPlatform.macOS}),
  );

  testWidgets('Ctrl+F stays in a to-do list and reveals the chosen task', (
    tester,
  ) async {
    final (root, repo, note) = (await tester.runAsync(() async {
      final root = await Directory.systemTemp.createTemp('noter-task-find-');
      final repo = LocalNotebookRepository(root);
      final note = await createTodoList(repo, 'Meeting planning');
      await repo.save(
        note,
        MarkdownDocument('- [ ] Check agenda\n- [ ] Confirm room\n').encode(),
      );
      return (root, repo, note);
    }))!;
    addTearDown(() => root.delete(recursive: true));
    await tester.pumpWidget(
      MaterialApp(home: DocumentWorkspace(repository: repo)),
    );
    await settleFileIo(
      tester,
      () => find.text('Due to-dos').evaluate().isNotEmpty,
    );
    final state = tester.state<DocumentWorkspaceState>(
      find.byType(DocumentWorkspace),
    );
    await tester.runAsync(() => state.openNotebook(note));
    await settleFileIo(
      tester,
      () => find.byType(TodoListPage).evaluate().isNotEmpty,
    );
    await _control(tester, LogicalKeyboardKey.keyF);
    await tester.pumpAndSettle();
    final picker = find.byType(QuickSwitcher);
    final field = find.descendant(of: picker, matching: find.byType(TextField));
    await tester.enterText(field, 'room');
    await tester.pump();
    expect(
      find.descendant(of: picker, matching: find.text('Check agenda')),
      findsNothing,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(picker, findsNothing);
    expect(
      tester
          .widget<ListTile>(find.widgetWithText(ListTile, 'Confirm room'))
          .selected,
      isTrue,
    );
    var saved = false;
    unawaited(state.saveAll().then((value) => saved = value));
    await settleFileIo(tester, () => saved);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'workspace shortcuts open search and import and can be reassigned',
    (tester) async {
      final (root, repository, note) = (await tester.runAsync(() async {
        final root = await Directory.systemTemp.createTemp('noter-shortcuts-');
        final repository = LocalNotebookRepository(root);
        final note = await MarkdownLibrary(repository).create('Open note');
        return (root, repository, note);
      }))!;
      addTearDown(() => root.delete(recursive: true));
      const picker = MethodChannel('plugins.flutter.io/file_selector');
      final messenger = tester.binding.defaultBinaryMessenger;
      var pickerOpens = 0;
      messenger.setMockMethodCallHandler(picker, (call) async {
        expect(call.method, 'openFile');
        pickerOpens++;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(picker, null));

      await tester.pumpWidget(
        MaterialApp(
          home: DocumentWorkspace(
            repository: repository,
            initialArea: WorkspaceArea.files,
          ),
        ),
      );
      await settleFileIo(
        tester,
        () => find.text(note.title).evaluate().isNotEmpty,
      );

      await _controlShift(tester, LogicalKeyboardKey.keyK);
      final search = find.byType(KnowledgePage);
      await settleFileIo(tester, () => search.evaluate().isNotEmpty);
      expect(find.text('Search titles, text and tasks'), findsOneWidget);
      final field = tester.widget<EditableText>(
        find.descendant(of: search, matching: find.byType(EditableText)).first,
      );
      expect(field.focusNode.hasFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.text('Search titles, text and tasks'), findsOneWidget);
      expect(field.focusNode.hasFocus, isFalse);
      await _controlAlt(tester, LogicalKeyboardKey.keyJ);
      await settleFileIo(
        tester,
        () => find.text('Journal template').evaluate().isNotEmpty,
      );
      expect(find.text('Search titles, text and tasks'), findsNothing);
      await _controlShift(tester, LogicalKeyboardKey.keyK);
      await settleFileIo(
        tester,
        () => find.text('Search titles, text and tasks').evaluate().isNotEmpty,
      );
      expect(find.text('Search titles, text and tasks'), findsOneWidget);
      await tester.pageBack();
      await settleFileIo(
        tester,
        () =>
            search.evaluate().isEmpty ||
            find.text('Search titles, text and tasks').evaluate().isEmpty,
      );
      await tester.tap(find.byKey(const ValueKey('workspace-files')));
      await tester.pumpAndSettle();

      await tester.tap(find.text(note.title));
      final editor = find.byType(MarkdownEditorPage);
      await settleFileIo(tester, () => editor.evaluate().isNotEmpty);
      final librarySearch = tester.widget<TextField>(
        find.descendant(
          of: find.byType(LibraryPage, skipOffstage: false),
          matching: find.byType(TextField, skipOffstage: false),
          skipOffstage: false,
        ),
      );
      expect(librarySearch.focusNode!.canRequestFocus, isFalse);
      await tester.tap(find.byKey(const ValueKey('markdown-source')));
      await tester.pump();
      await _controlAlt(tester, LogicalKeyboardKey.keyM);
      await settleFileIo(
        tester,
        () => find.text('This note is empty.').evaluate().isNotEmpty,
      );
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await _control(tester, LogicalKeyboardKey.keyI);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await settleFileIo(tester, () => pickerOpens == 1);
      expect(editor, findsOneWidget);

      await tester.tap(find.byTooltip('Open library and another note'));
      await settleFileIo(
        tester,
        () =>
            find.byKey(const ValueKey('workspace-more')).evaluate().isNotEmpty,
      );
      expect(librarySearch.focusNode!.canRequestFocus, isTrue);
      await tester.tap(find.byKey(const ValueKey('workspace-more')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Keyboard shortcuts'));
      await tester.pumpAndSettle();
      expect(find.byType(KeyboardSettingsPage), findsOneWidget);
      expect(find.text('Ctrl + K'), findsOneWidget);
      expect(find.text('Ctrl + Shift + I'), findsOneWidget);
      await tester.tap(find.text('Open global search'));
      await tester.pumpAndSettle();
      await _control(tester, LogicalKeyboardKey.keyF);
      await tester.pump();
      expect(
        find.text('Already assigned to Search file titles.'),
        findsOneWidget,
      );
      expect(pickerOpens, 1);
      await _control(tester, LogicalKeyboardKey.keyJ);
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await settleFileIo(
        tester,
        () => find.text('Ctrl + J').evaluate().length == 1,
      );

      final reloaded = KeyboardShortcuts(
        File('${root.path}/.keyboard-shortcuts.json'),
      );
      await tester.runAsync(reloaded.load);
      expect(
        reloaded[AppShortcut.knowledgeSearch]?.trigger,
        LogicalKeyboardKey.keyJ,
      );
      reloaded.dispose();

      await tester.pageBack();
      await settleFileIo(
        tester,
        () => find.byType(KeyboardSettingsPage).evaluate().isEmpty,
      );
      await _control(tester, LogicalKeyboardKey.keyK);
      await settleFileIo(
        tester,
        () =>
            find.byType(QuickSwitcher).evaluate().isNotEmpty &&
            find.byType(LinearProgressIndicator).evaluate().isEmpty,
      );
      expect(find.byType(QuickSwitcher), findsOneWidget);
      expect(find.text('Search titles, text and tasks'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await _control(tester, LogicalKeyboardKey.keyJ);
      await settleFileIo(
        tester,
        () => find.text('Search titles, text and tasks').evaluate().isNotEmpty,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
    timeout: const Timeout(Duration(seconds: 40)),
  );
}
