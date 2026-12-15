import 'dart:io';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noter/data/document_task.dart';
import 'package:noter/data/file_date_filter.dart';
import 'package:noter/data/knowledge.dart';
import 'package:noter/data/markdown_document.dart';
import 'package:noter/data/notebook.dart';
import 'package:noter/data/quick_todos.dart';
import 'package:noter/main.dart';
import 'package:noter/ui/document_workspace.dart';
import 'package:noter/ui/editor_pane.dart';
import 'package:noter/ui/journal_calendar.dart';
import 'package:noter/ui/markdown_editor.dart';
import 'package:noter/ui/noter_theme.dart';
import 'package:noter/ui/task_board.dart';

import 'widget_test.dart' show settleFileIo;

Finder _destination(String name) => find.byKey(ValueKey('workspace-$name'));

Future<void> _go(WidgetTester tester, String name) async {
  if (name == 'board') {
    if (find.text('Board').evaluate().isEmpty) {
      await tester.tap(_destination('tasks'));
      await settleFileIo(
        tester,
        () => find.text('Board').evaluate().isNotEmpty,
      );
    }
    await tester.tap(find.text('Board'));
    return;
  }
  final direct = _destination(name);
  if (direct.evaluate().isNotEmpty) {
    await tester.tap(direct);
    return;
  }
  await tester.tap(_destination('more'));
  await tester.pumpAndSettle();
  final target = name == 'journal'
      ? find.byKey(const ValueKey('more-journal'))
      : direct;
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
}

Future<void> _disposeWorkspace(
  WidgetTester tester,
  LocalNotebookRepository repository,
) async {
  await tester.pumpWidget(const SizedBox.shrink());
  var flushed = false;
  repository.flush().then((_) => flushed = true);
  await settleFileIo(tester, () => flushed);
}

void main() {
  late Directory root;
  late LocalNotebookRepository repository;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('notixer-workspace-');
    repository = LocalNotebookRepository(root);
  });
  tearDown(() => root.delete(recursive: true));

  Future<void> launch(WidgetTester tester, Size size) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      MaterialApp(
        theme: NoterTheme.light,
        home: DocumentWorkspace(repository: repository),
      ),
    );
    await settleFileIo(
      tester,
      () => find.text('Due to-dos').evaluate().isNotEmpty,
    );
  }

  testWidgets('Today keeps card order and visibility after a restart', (
    tester,
  ) async {
    await launch(tester, const Size(360, 800));
    await tester.tap(find.byTooltip('Customize Today'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is Checkbox && w.semanticLabel == 'Show Reading',
      ),
    );
    await tester.tap(find.byTooltip('Move Focus up'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await settleFileIo(
      tester,
      () => find.text('Continue reading').evaluate().isEmpty,
    );
    await _disposeWorkspace(tester, repository);
    repository = LocalNotebookRepository(root);
    await launch(tester, const Size(360, 800));
    expect(find.text('Continue reading'), findsNothing);
    expect(
      tester.getTopLeft(find.text('Focus time')).dy,
      lessThan(tester.getTopLeft(find.text('Due to-dos')).dy),
    );
    await _disposeWorkspace(tester, repository);
  });

  testWidgets('Create on a phone preselects Markdown in the file dialog', (
    tester,
  ) async {
    await launch(tester, const Size(320, 640));
    await tester.tap(find.byTooltip('Create'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Markdown'));
    await tester.pumpAndSettle();
    final type = find.byKey(const ValueKey('new-file-type'));
    expect(tester.state<FormFieldState<String>>(type).value, 'markdown');
    await tester.tap(find.text('Cancel'));
    await settleFileIo(tester, () => type.evaluate().isEmpty);
    await _disposeWorkspace(tester, repository);
  });

  testWidgets('Workspace search carries a query into Settings and clears it', (
    tester,
  ) async {
    await launch(tester, const Size(1440, 900));
    expect(find.text('Notixer'), findsOneWidget);
    await tester.tap(find.byTooltip('Search (Ctrl + Shift + K)'));
    final query = find.widgetWithText(
      TextField,
      'Search titles, text and tasks',
    );
    await settleFileIo(tester, () => query.evaluate().isNotEmpty);
    await tester.enterText(query, 'toolbar');
    await tester.pump();
    await tester.tap(find.text('Search in settings'));
    await tester.pumpAndSettle();
    expect(find.text('PDF toolbar size'), findsOneWidget);
    expect(find.text('Input profile'), findsNothing);
    await tester.tap(find.byTooltip('Clear settings search'));
    await tester.pumpAndSettle();
    expect(find.text('Input profile'), findsOneWidget);
    await _disposeWorkspace(tester, repository);
  });

  testWidgets('Board navigation moves and tracks tasks on a phone', (
    tester,
  ) async {
    final store = KnowledgeStore(repository);
    final task = (await tester.runAsync(() async {
      final project = await repository.catalog.ensureFolder('Editorial');
      return store.addQuickTodo(
        'Review the Kanban draft',
        projectId: project.id,
        due: DateTime.now(),
      );
    }))!;
    await launch(tester, const Size(390, 844));
    await _go(tester, 'board');
    final title = find.text(task.text);
    await settleFileIo(tester, () => title.evaluate().isNotEmpty);
    final card = find.byKey(ValueKey('quick:${task.id}:task'));
    final action = find.descendant(
      of: card,
      matching: find.byTooltip('Task actions'),
    );
    Future<void> select(String label) async {
      await tester.tap(action);
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await settleFileIo(tester, () => title.evaluate().isNotEmpty);
    }

    await select('Move to in progress');
    final moved = (await tester.runAsync(
      () => store.quickTodos.read(),
    ))![task.id]!;
    expect(moved.stage, TodoStage.doing);
    expect(moved.timerStartedAt, isNull);
    expect(moved.project, task.project);
    expect(moved.due, task.due);

    await tester.tap(find.descendant(of: card, matching: find.text('Start')));
    await settleFileIo(
      tester,
      () => find.text('Time tracked · Running').evaluate().isNotEmpty,
    );
    expect(find.text('Focus timer'), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await settleFileIo(tester, () => title.evaluate().isNotEmpty);
    await tester.tap(find.byTooltip('Active timer options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pause timer'));
    await settleFileIo(
      tester,
      () => find
          .descendant(of: card, matching: find.text('Resume'))
          .evaluate()
          .isNotEmpty,
    );
    await select('Mark done');
    final completed = (await tester.runAsync(
      () => store.quickTodos.read(),
    ))![task.id]!;
    expect(completed.stage, TodoStage.done);
    expect(completed.timerStartedAt, isNull);
    expect(completed.completionTime, isNotNull);
    await select('Reopen');

    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('No project').last);
    await tester.pumpAndSettle();
    expect(title, findsNothing);
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Editorial').last);
    await tester.pumpAndSettle();
    expect(title, findsOneWidget);
    await tester.tap(find.text('List'));
    await settleFileIo(
      tester,
      () =>
          find.byType(TaskBoard).evaluate().isEmpty &&
          title.evaluate().isNotEmpty,
    );
    tester.view.physicalSize = const Size(320, 720);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pump();
    await _go(tester, 'board');
    await settleFileIo(tester, () => title.evaluate().isNotEmpty);
    expect(
      tester.getSize(_destination('tasks')).width,
      greaterThanOrEqualTo(48),
    );
    expect(find.text('Planned · 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _disposeWorkspace(tester, repository);
  });

  testWidgets('Board updates linked Markdown tasks with an open source tab', (
    tester,
  ) async {
    final notes = (await tester.runAsync(() async {
      final store = KnowledgeStore(repository);
      const source = '- [ ] Outline the research\n';
      final copy = copyLinkedDocumentTask(
        source,
        3,
        generateId: () => 'research',
      );
      return (
        await store.capture('Research notes', copy.source),
        await store.capture('Workshop notes', copy.clipboard),
      );
    }))!;
    await launch(tester, const Size(1440, 900));
    final workspace = tester.state<DocumentWorkspaceState>(
      find.byType(DocumentWorkspace),
    );
    await tester.runAsync(() => workspace.openNotebook(notes.$1));
    await settleFileIo(
      tester,
      () => find.byType(MarkdownEditorPage).evaluate().isNotEmpty,
    );
    await tester.tap(find.byTooltip('Open library and another note'));
    await settleFileIo(
      tester,
      () => _destination('tasks').evaluate().isNotEmpty,
    );
    await _go(tester, 'board');
    final card = find.byKey(const ValueKey('linked:research'));
    await settleFileIo(tester, () => card.evaluate().isNotEmpty);
    expect(find.text('Outline the research'), findsOneWidget);
    final inProgress = find.ancestor(
      of: find.text('In progress'),
      matching: find.byType(DragTarget<TaskBoardCard>),
    );
    expect(inProgress, findsOneWidget);
    final cardBody = find.descendant(of: card, matching: find.byType(Divider));
    final start = tester.getCenter(cardBody);
    await tester.dragFrom(
      start,
      tester.getCenter(inProgress) - start,
      kind: PointerDeviceKind.mouse,
    );
    await settleFileIo(
      tester,
      () =>
          find.descendant(of: inProgress, matching: card).evaluate().isNotEmpty,
    );
    Future<TodoStage> stage(Notebook note) async {
      final source = MarkdownDocument.decode(
        await repository.load(note.id),
      ).source;
      return documentTask(source, 3, '', fallback: note.modified).stage;
    }

    expect(await tester.runAsync(() => stage(notes.$1)), TodoStage.doing);
    expect(await tester.runAsync(() => stage(notes.$2)), TodoStage.doing);
    await tester.tap(
      find.descendant(of: card, matching: find.byTooltip('Task actions')),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(find.text('Move to planned'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: card, matching: find.text('Research notes')),
    );
    await settleFileIo(
      tester,
      () => find.byType(MarkdownEditorPage).evaluate().isNotEmpty,
    );
    await tester.tap(find.byType(Checkbox).first);
    await tester.tap(find.byTooltip('Open library and another note'));
    await settleFileIo(
      tester,
      () => _destination('tasks').evaluate().isNotEmpty,
    );
    await _go(tester, 'board');
    final done = find.ancestor(
      of: find.text('Done'),
      matching: find.byType(DragTarget<TaskBoardCard>),
    );
    await settleFileIo(
      tester,
      () => find.descendant(of: done, matching: card).evaluate().isNotEmpty,
    );
    expect(await tester.runAsync(() => stage(notes.$1)), TodoStage.done);
    expect(await tester.runAsync(() => stage(notes.$2)), TodoStage.done);
    await _disposeWorkspace(tester, repository);
  });

  testWidgets(
    'filter files by date and switch between saved views in the navigation',
    (tester) async {
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day, 12);
      final yesterday = DateTime(now.year, now.month, now.day - 1, 12);
      final older = DateTime(now.year, now.month, now.day - 3, 12);
      var changed = today;
      repository = LocalNotebookRepository(root, clock: () => changed);
      await tester.runAsync(() async {
        for (final (id, title, created, modified) in [
          ('one', 'Created today note', today, today),
          ('two', 'Edited yesterday note', older, yesterday),
          ('three', 'Older note', older, older),
        ]) {
          changed = modified;
          await repository.save(
            Notebook(
              id: id,
              title: title,
              paper: 'markdown',
              created: created,
              modified: modified,
            ),
            MarkdownDocument('# $title').encode(),
          );
        }
        final store = KnowledgeStore(repository);
        await store.updateSettings((settings) {
          settings.views = [
            KnowledgeView(
              'New files',
              dateFilter: FileDateFilter(FileDateField.created, today, today),
            ),
            KnowledgeView(
              'Recent changes',
              dateFilter: FileDateFilter(
                FileDateField.modified,
                yesterday,
                today,
              ),
            ),
          ];
        });
      });

      await launch(tester, const Size(390, 844));
      final current = find.text('Created today note');
      final edited = find.text('Edited yesterday note');
      await tester.tap(_destination('files'));
      await settleFileIo(tester, () => current.evaluate().isNotEmpty);
      expect(edited, findsOneWidget);
      await tester.tap(find.byTooltip('Filter by date'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Created on a date'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await settleFileIo(
        tester,
        () => find.byTooltip('Clear date filter').evaluate().isNotEmpty,
      );
      expect(current, findsOneWidget);
      expect(edited, findsNothing);
      await tester.tap(find.byTooltip('Clear date filter'));
      await settleFileIo(tester, () => edited.evaluate().isNotEmpty);

      await _go(tester, 'views');
      final newFiles = find.text('New files');
      await settleFileIo(tester, () => newFiles.evaluate().isNotEmpty);
      await tester.tap(newFiles);
      final currentResult = find.text('# Created today note');
      final editedResult = find.text('# Edited yesterday note');
      await settleFileIo(tester, () => currentResult.evaluate().isNotEmpty);
      expect(editedResult, findsNothing);

      final recent = find.widgetWithText(ChoiceChip, 'Recent changes');
      await tester.tap(recent);
      await settleFileIo(tester, () => editedResult.evaluate().isNotEmpty);
      expect(tester.widget<ChoiceChip>(recent).selected, isTrue);
      expect(find.text('# Older note'), findsNothing);

      await tester.tap(find.widgetWithText(ChoiceChip, 'New files'));
      await settleFileIo(tester, () => currentResult.evaluate().isNotEmpty);
      expect(editedResult, findsNothing);
      expect(tester.takeException(), isNull);
      await _disposeWorkspace(tester, repository);
    },
  );

  testWidgets(
    'appearance follows the system and persists an explicit override',
    (tester) async {
      final dispatcher = tester.binding.platformDispatcher;
      dispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(dispatcher.clearPlatformBrightnessTestValue);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(850, 900);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(NoterApp(repository: repository));
      await settleFileIo(
        tester,
        () => find.text('Due to-dos').evaluate().isNotEmpty,
      );
      Brightness appearance() =>
          Theme.of(tester.element(find.byType(DocumentWorkspace))).brightness;
      expect(appearance(), Brightness.dark);
      await tester.tap(_destination('more'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      final field = find.byType(DropdownButton<ThemeMode>);
      expect(
        tester.widget<DropdownButton<ThemeMode>>(field).value,
        ThemeMode.system,
      );
      await tester.tap(field);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Light').last);
      await settleFileIo(tester, () => appearance() == Brightness.light);
      final saved = await tester.runAsync(() async {
        final display = LocalNotebookRepository(
          root,
        ).catalog.displayPreferences;
        await display.load();
        return display.appearance;
      });
      expect(saved, 'light');
      expect(
        repository.catalog.displayPreferences.toJson()['values'],
        isNot(contains('appearance')),
      );
      await _disposeWorkspace(tester, repository);
    },
  );

  testWidgets('Ctrl+F finds Markdown in its tab and replaces only in Edit', (
    tester,
  ) async {
    const source = '## Searchable\n\n**Needle**\n\nAnother needle here.\n';
    final note = await tester.runAsync(
      () => KnowledgeStore(repository).capture('Searchable note', source),
    );
    await launch(tester, const Size(1024, 900));
    final workspace = tester.state<DocumentWorkspaceState>(
      find.byType(DocumentWorkspace),
    );
    await tester.runAsync(() => workspace.openNotebook(note!));
    await settleFileIo(
      tester,
      () => find.text('Searchable').evaluate().isNotEmpty,
    );
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    final query = find.widgetWithText(TextField, 'Find in note');
    expect(query, findsOneWidget);
    await tester.enterText(query, 'NEEDLE');
    await tester.pump(const Duration(milliseconds: 180));
    await tester.pumpAndSettle();
    expect(find.text('1 of 2'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Replace with'), findsNothing);
    await tester.tap(find.byTooltip('Next match'));
    await tester.pumpAndSettle();
    expect(find.text('2 of 2'), findsOneWidget);
    await tester.tap(find.text('Edit').last);
    await tester.pump(const Duration(milliseconds: 180));
    await tester.pumpAndSettle();
    final sourceField = find.byKey(const ValueKey('markdown-source'));
    final replacement = find.widgetWithText(TextField, 'Replace with');
    expect(replacement, findsOneWidget);
    final controller = tester.widget<TextField>(sourceField).controller!;
    expect(controller.selection.textInside(controller.text), 'Needle');
    await tester.enterText(replacement, 'thread');
    await tester.tap(find.text('Replace all'));
    await tester.pump(const Duration(milliseconds: 180));
    await tester.pumpAndSettle();
    expect(
      controller.text,
      source.replaceAll(RegExp('needle', caseSensitive: false), 'thread'),
    );
    expect(find.text('No matches'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(query, findsNothing);
    await _disposeWorkspace(tester, repository);
  });

  testWidgets('new notebooks open for drawing and Markdown opens for typing', (
    tester,
  ) async {
    await launch(tester, const Size(1200, 900));
    Future<void> create(String title, {bool markdown = false}) async {
      await tester.tap(find.byTooltip('Create'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('New file'));
      await tester.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      await tester.enterText(
        find.descendant(of: dialog, matching: find.byType(TextField)),
        title,
      );
      if (markdown) {
        await tester.tap(find.byKey(const ValueKey('new-file-type')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Markdown').last);
        await tester.pumpAndSettle();
      }
      await tester.tap(find.widgetWithText(FilledButton, 'Create'));
    }

    await create('Draw here');
    final pane = find.byType(EditorPane);
    await settleFileIo(tester, () => pane.evaluate().isNotEmpty);
    expect(tester.widget<EditorPane>(pane).readOnlyMode, isFalse);
    expect(find.byKey(const ValueKey('pdf-mode-draw')), findsOneWidget);
    await tester.tap(find.byTooltip('Open documents'));
    await tester.pumpAndSettle();
    await create('Type here', markdown: true);
    final source = find.byKey(const ValueKey('markdown-source'));
    await settleFileIo(tester, () => source.evaluate().isNotEmpty);
    expect(source, findsOneWidget);
    await _disposeWorkspace(tester, repository);
  });

  testWidgets(
    'a restored countdown can be opened and paused from a document header',
    (tester) async {
      final store = KnowledgeStore(repository);
      final fixture = (await tester.runAsync(() async {
        final todo = await store.addQuickTodo('Read the next page');
        await store.changeQuickTodoTimer(
          todo.id,
          timer: TodoTimerAction.start,
          countdown: const Duration(minutes: 20),
        );
        final note = await store.capture('Study notes', 'Study the next page.');
        return (todo, note);
      }))!;
      final (todo, note) = fixture;
      await launch(tester, const Size(390, 844));
      final workspace = tester.state<DocumentWorkspaceState>(
        find.byType(DocumentWorkspace),
      );
      await tester.runAsync(() => workspace.openNotebook(note));
      final header = find.byKey(const ValueKey('active-focus-timer'));
      await settleFileIo(
        tester,
        () =>
            find.byType(MarkdownEditorPage).evaluate().isNotEmpty &&
            header.evaluate().isNotEmpty,
      );
      final active = find.descendant(
        of: header,
        matching: find.byType(ActionChip),
      );
      expect(tester.widget<ActionChip>(active).tooltip, contains('Remaining'));
      await tester.tap(active);
      await tester.pumpAndSettle();
      expect(find.text('Focus timer'), findsOneWidget);
      expect(find.text('Read the next page'), findsOneWidget);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Active timer options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Pause timer'));
      await settleFileIo(tester, () => header.evaluate().isEmpty);
      final paused = (await tester.runAsync(store.quickTodos.read))![todo.id]!;
      expect(paused.timerStartedAt, isNull);
      expect(paused.timerPaused, isTrue);
      await _disposeWorkspace(tester, repository);
    },
  );

  testWidgets('Today opens the timer and keeps it running in Tasks', (
    tester,
  ) async {
    final store = KnowledgeStore(repository);
    final now = DateUtils.dateOnly(DateTime.now());
    final due = await tester.runAsync(
      () => store.addQuickTodo('Read chapter four', due: now),
    );
    await launch(tester, const Size(390, 844));
    expect(find.text('Read chapter four'), findsOneWidget);
    await tester.tap(find.byTooltip('Open focus timer'));
    await settleFileIo(
      tester,
      () => find.text('Time tracked · Running').evaluate().isNotEmpty,
    );
    final started = (await tester.runAsync(store.quickTodos.read))![due!.id]!;
    expect(started.timerStartedAt, isNotNull);
    await tester.tap(find.byTooltip('Close'));
    await tester.pump(const Duration(milliseconds: 400));
    await settleFileIo(
      tester,
      () => find.text('All to-dos due today').evaluate().isNotEmpty,
    );
    await tester.tap(find.text('All to-dos due today'));
    final today = find.widgetWithText(ChoiceChip, 'Today');
    await settleFileIo(
      tester,
      () =>
          today.evaluate().isNotEmpty &&
          find.text('Read chapter four').evaluate().isNotEmpty,
    );
    expect(tester.widget<ChoiceChip>(today).selected, isTrue);
    expect(find.byTooltip('Open focus timer'), findsOneWidget);
    final reopened = (await tester.runAsync(store.quickTodos.read))![due.id]!;
    expect(reopened.timerStartedAt, started.timerStartedAt);
    await tester.tap(find.byTooltip('Open focus timer'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Complete task'));
    await settleFileIo(
      tester,
      () => find
          .text('No open to-dos due today or overdue.')
          .evaluate()
          .isNotEmpty,
    );
    final completed = (await tester.runAsync(store.quickTodos.read))![due.id]!;
    expect(completed.done, isTrue);
    expect(completed.timerStartedAt, isNull);
    await _disposeWorkspace(tester, repository);
  });

  testWidgets('Markdown task due dates preserve the active workspace timer', (
    tester,
  ) async {
    const source = '- [ ] Review the draft\n';
    final note = (await tester.runAsync(() async {
      final project = await repository.catalog.ensureFolder('Editorial');
      return KnowledgeStore(repository).capture(
        'Reading notes',
        planDocumentTask(
          setDocumentTaskLinkId(source, 3, 'review-draft'),
          3,
          project: project.name,
          projectId: project.id,
        ),
      );
    }))!;
    await launch(tester, const Size(390, 844));
    final workspace = tester.state<DocumentWorkspaceState>(
      find.byType(DocumentWorkspace),
    );
    await tester.runAsync(() => workspace.openNotebook(note));
    final menu = find.byTooltip('Task actions');
    await settleFileIo(tester, () => menu.evaluate().isNotEmpty);

    Future<void> choose(String action) async {
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
    }

    await choose('Track time');
    expect(find.text('Focus timer'), findsOneWidget);
    await tester.tap(find.text('Start'));
    await settleFileIo(
      tester,
      () => find.text('Time tracked · Running').evaluate().isNotEmpty,
    );
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();

    await choose('Set due date');
    await tester.tap(find.text('OK'));
    await settleFileIo(
      tester,
      () => find.byType(DatePickerDialog).evaluate().isEmpty,
    );
    final header = find.byKey(const ValueKey('active-focus-timer'));
    expect(header, findsOneWidget);
    await tester.tap(find.byTooltip('Active timer options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pause timer'));
    await settleFileIo(tester, () => header.evaluate().isEmpty);

    Future<String> storedSource() async => (await tester.runAsync(
      () async =>
          MarkdownDocument.decode(await repository.load(note.id)).source,
    ))!;

    final saved = await storedSource();
    final task = documentTask(
      saved,
      3,
      'Review the draft',
      fallback: note.modified,
    );
    expect(task.due, journalDate(DateTime.now()));
    expect(task.timerPaused, isTrue);
    expect(task.project, 'Editorial');
    expect(documentTaskLinkId(saved, 3), 'review-draft');

    await choose('Set due date');
    await tester.tap(find.byTooltip('Clear due date'));
    await tester.pump();
    await tester.tap(find.text('Save'));
    await settleFileIo(
      tester,
      () => find.byType(AlertDialog).evaluate().isEmpty,
    );
    final cleared = await storedSource();
    final remaining = documentTask(
      cleared,
      3,
      'Review the draft',
      fallback: note.modified,
    );
    expect(remaining.due, isNull);
    expect(remaining.timerPaused, isTrue);
    expect(remaining.project, 'Editorial');
    expect(documentTaskLinkId(cleared, 3), 'review-draft');
    await _disposeWorkspace(tester, repository);
  });

  testWidgets('search file contents keeps the Unfiled filter from Files', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final store = KnowledgeStore(repository);
      await store.capture('Loose draft', 'Unfiled orbital draft');
      final filed = await store.capture('Filed draft', 'Filed orbital draft');
      final folder = await repository.catalog.ensureFolder('Drafts');
      await repository.save(
        filed.copy(folderId: folder.id, folderName: folder.name),
        MarkdownDocument('Filed orbital draft').encode(),
      );
    });
    await launch(tester, const Size(390, 844));
    await tester.tap(_destination('files'));
    await settleFileIo(
      tester,
      () => find.text('Filed draft').evaluate().isNotEmpty,
    );
    await tester.tap(find.byTooltip('Show folders'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Unfiled').first);
    await settleFileIo(
      tester,
      () => find.text('Filed draft').evaluate().isEmpty,
    );
    await tester.tap(find.byTooltip('Search file contents'));
    await settleFileIo(
      tester,
      () => find.text('Unfiled orbital draft').evaluate().isNotEmpty,
    );
    expect(find.text('Filed orbital draft'), findsNothing);
    await _disposeWorkspace(tester, repository);
  });

  testWidgets('Today shows due document tasks and checks them off', (
    tester,
  ) async {
    const source = '- [ ] Pay the bill\n';
    final note = (await tester.runAsync(
      () => KnowledgeStore(repository).capture(
        'Monthly checklist',
        planDocumentTask(
          source,
          markdownTaskOffsets(source).single,
          due: journalDate(DateTime.now()),
        ),
      ),
    ))!;
    await launch(tester, const Size(390, 844));
    final title = find.text('Pay the bill');
    await settleFileIo(tester, () => title.evaluate().isNotEmpty);
    final row = find.ancestor(of: title, matching: find.byType(ListTile));
    await tester.tap(find.descendant(of: row, matching: find.byType(Checkbox)));
    await settleFileIo(tester, () => title.evaluate().isEmpty);
    final saved = (await tester.runAsync(() => repository.load(note.id)))!;
    expect(
      MarkdownDocument.decode(saved).source,
      startsWith('- [x] Pay the bill'),
    );
    expect(find.text('Start studying'), findsNothing);
    await _disposeWorkspace(tester, repository);
  });

  testWidgets(
    'search and the Markdown sidebar preserve workspace state',
    (tester) async {
      await tester.runAsync(() async {
        await repository.create(
          'Workspace source',
          MarkdownDocument('# Source\n\nAn indexed handoff passage.').encode(),
          paper: 'markdown',
        );
      });
      await launch(tester, const Size(1024, 768));
      await tester.tap(find.byTooltip('Search (Ctrl + Shift + K)'));
      final search = find.widgetWithText(
        TextField,
        'Search titles, text and tasks',
      );
      await settleFileIo(tester, () => search.evaluate().isNotEmpty);
      await tester.enterText(search, 'handoff');
      await tester.tap(find.byTooltip('Search'));
      final hit = find.text('An indexed handoff passage.');
      await settleFileIo(tester, () => hit.evaluate().isNotEmpty);
      await tester.tap(hit);
      await settleFileIo(
        tester,
        () => find.byType(MarkdownEditorPage).evaluate().isNotEmpty,
      );
      expect(find.byKey(const ValueKey('markdown-source')), findsNothing);
      expect(find.text('An indexed handoff passage.'), findsOneWidget);
      expect(find.text('Backlinks'), findsOneWidget);
      await tester.tap(find.byTooltip('Hide sidebar'));
      await tester.pump();
      expect(find.text('Backlinks'), findsNothing);
      await tester.tap(find.byTooltip('Show sidebar'));
      await tester.pump();
      expect(find.text('Backlinks'), findsOneWidget);
      await tester.tap(find.byTooltip('Back to library'));
      await settleFileIo(
        tester,
        () => search.evaluate().isNotEmpty && hit.evaluate().isNotEmpty,
      );
      expect(tester.widget<TextField>(search).controller!.text, 'handoff');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(search, findsNothing);

      await _go(tester, 'journal');
      final calendar = find.byType(JournalCalendar);
      await settleFileIo(tester, () => calendar.evaluate().isNotEmpty);
      await tester.tap(find.byTooltip('Previous month'));
      await tester.pump();
      final month = tester.widget<JournalCalendar>(calendar).month;
      final selected = DateTime(month.year, month.month, 12);
      tester.widget<JournalCalendar>(calendar).onDay!(selected);
      await tester.pump();
      tester.view.physicalSize = const Size(390, 844);
      await tester.pump();
      expect(tester.widget<JournalCalendar>(calendar).selected, selected);
      expect(tester.widget<JournalCalendar>(calendar).month, month);
      expect(tester.takeException(), isNull);
      await _disposeWorkspace(tester, repository);
    },
    variant: const TargetPlatformVariant({TargetPlatform.linux}),
  );

  testWidgets('search updates on filter changes and after editing a result', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final store = KnowledgeStore(repository);
      await store.capture('Editable note', 'Old orbital phrase.');
      final done = await store.addQuickTodo('Completed orbital task');
      await store.changeTaskStatus(done, true);
    });
    await launch(tester, const Size(1100, 900));
    await tester.tap(find.byTooltip('Search (Ctrl + Shift + K)'));
    final search = find.widgetWithText(
      TextField,
      'Search titles, text and tasks',
    );
    await settleFileIo(tester, () => search.evaluate().isNotEmpty);
    await tester.enterText(search, 'orbital');
    await tester.tap(find.byTooltip('Search'));
    final old = find.text('Old orbital phrase.');
    final completed = find.text('Completed orbital task');
    await settleFileIo(tester, () => old.evaluate().isNotEmpty);
    await tester.tap(completed);
    await tester.pumpAndSettle();
    expect(find.text('Plan to-do'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    final filters = find.byTooltip('Show search filters');
    if (filters.evaluate().isNotEmpty) {
      await tester.tap(filters);
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('All files'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('PDFs').last);
    await settleFileIo(
      tester,
      () => find.text('No matches.').evaluate().isNotEmpty,
    );
    expect(old, findsNothing);
    await tester.tap(find.text('PDFs').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('All files').last);
    await settleFileIo(tester, () => old.evaluate().isNotEmpty);

    await tester.tap(old);
    await settleFileIo(
      tester,
      () => find.byType(MarkdownEditorPage).evaluate().isNotEmpty,
    );
    await tester.tap(find.text('Edit').last);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('markdown-source')),
      'An unrelated phrase.',
    );
    await tester.tap(find.byTooltip('Back to library'));
    await settleFileIo(
      tester,
      () => search.evaluate().isNotEmpty && completed.evaluate().isNotEmpty,
    );
    expect(old, findsNothing);
    expect(tester.widget<TextField>(search).controller!.text, 'orbital');
    await _disposeWorkspace(tester, repository);
  });

  testWidgets('journal overview toggles linked tasks on desktop and phone', (
    tester,
  ) async {
    final today = DateTime.now();
    final day = DateTime(today.year, today.month, 10);
    final (journal, linked) = (await tester.runAsync(() async {
      final store = KnowledgeStore(repository);
      final journal = await store.journal(day);
      const source = '- [ ] Parent\n  - [ ] Child\n\n```\n- [ ] Example\n```\n';
      const copy = '- [ ] Linked child\n';
      final linked = await store.capture(
        'Linked journal task',
        setDocumentTaskLinkId(
          copy,
          markdownTaskOffsets(copy).single,
          'journal-child',
        ),
      );
      await repository.save(
        journal,
        MarkdownDocument(
          setDocumentTaskLinkId(
            source,
            markdownTaskOffsets(source).last,
            'journal-child',
          ),
        ).encode(),
      );
      return (journal, linked);
    }))!;

    await launch(tester, const Size(1200, 900));
    await _go(tester, 'journal');
    final date = find.byKey(ValueKey('journal-day-${journalDate(day)}'));
    await settleFileIo(tester, () => date.evaluate().isNotEmpty);
    await tester.tap(date);
    final boxes = find.byType(Checkbox);
    await settleFileIo(tester, () => boxes.evaluate().length == 2);

    Future<void> toggleChild(bool checked) async {
      final child = boxes.last;
      await tester.ensureVisible(child);
      await tester.tap(child);
      await settleFileIo(
        tester,
        () =>
            boxes.evaluate().length == 2 &&
            tester.widget<Checkbox>(child).value == checked,
      );
      expect(tester.widget<Checkbox>(boxes.first).value, isFalse);
      expect(find.byType(MarkdownEditorPage), findsNothing);
      final (entry, other) = (await tester.runAsync(() async {
        final entry = MarkdownDocument.decode(
          await repository.load(journal.id),
        );
        final other = MarkdownDocument.decode(await repository.load(linked.id));
        return (entry.source, other.source);
      }))!;
      final mark = checked ? 'x' : ' ';
      expect(entry, contains('- [$mark] Child'));
      expect(other, contains('- [$mark] Linked child'));
      expect(entry, contains('- [ ] Example'));
    }

    await toggleChild(true);
    tester.view.physicalSize = const Size(390, 844);
    await tester.pump();
    await settleFileIo(tester, () => boxes.evaluate().length == 2);
    await tester.drag(find.byType(JournalCalendar), const Offset(0, -420));
    await tester.pumpAndSettle();
    await toggleChild(false);
    await _disposeWorkspace(tester, repository);
  });

  testWidgets('Today opens its journal and the overview follows wiki links', (
    tester,
  ) async {
    final today = DateTime.now();
    final journal = (await tester.runAsync(() async {
      final store = KnowledgeStore(repository);
      final note = await store.journal(today);
      await store.capture('Linked notebook', 'Target content');
      await repository.save(
        note,
        MarkdownDocument('[[Linked notebook]]').encode(),
      );
      return note;
    }))!;
    await launch(tester, const Size(1200, 900));
    final openToday = find.text('Open today’s journal');
    await settleFileIo(tester, () => openToday.evaluate().isNotEmpty);
    await tester.ensureVisible(openToday);
    await tester.tap(openToday);
    final editor = find.byType(MarkdownEditorPage);
    await settleFileIo(tester, () => editor.evaluate().isNotEmpty);
    expect(tester.widget<MarkdownEditorPage>(editor).note.id, journal.id);
    await tester.tap(find.byTooltip('Back to library'));
    await settleFileIo(
      tester,
      () => _destination('journal').evaluate().isNotEmpty,
    );
    await _go(tester, 'journal');
    final link = find.text('Linked notebook', findRichText: true);
    await settleFileIo(tester, () => link.evaluate().isNotEmpty);
    await tester.tap(link);
    await settleFileIo(tester, () => editor.evaluate().isNotEmpty);
    expect(
      tester.widget<MarkdownEditorPage>(editor).note.title,
      'Linked notebook',
    );
    await _disposeWorkspace(tester, repository);
  });

  testWidgets('workspace navigation adapts to every issue viewport', (
    tester,
  ) async {
    await launch(tester, const Size(320, 568));
    for (final (size, rail) in [
      (const Size(320, 568), false),
      (const Size(390, 844), false),
      (const Size(600, 960), false),
      (const Size(768, 1024), false),
      (const Size(1024, 768), true),
      (const Size(1280, 720), true),
      (const Size(1440, 900), true),
      (const Size(844, 390), false),
    ]) {
      tester.view.physicalSize = size;
      await tester.pump();
      expect(_destination('rail'), rail ? findsOneWidget : findsNothing);
      for (final name in [
        'today',
        'files',
        'tasks',
        if (rail) ...['study', 'journal'],
        'more',
      ]) {
        final destination = _destination(name);
        expect(destination, findsOneWidget);
        if (!rail) {
          expect(tester.getSize(destination).width, greaterThanOrEqualTo(48));
          expect(tester.getSize(destination).height, greaterThanOrEqualTo(48));
        }
      }
      expect(find.byTooltip('Create'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
    tester.view.physicalSize = const Size(320, 568);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pump();
    expect(_destination('journal'), findsNothing);
    expect(_destination('board'), findsNothing);
    expect(
      tester.getCenter(_destination('more')).dy,
      tester.getCenter(_destination('today')).dy,
    );
    await _go(tester, 'journal');
    final date = find.byKey(
      ValueKey('journal-day-${journalDate(DateTime.now())}'),
    );
    await settleFileIo(tester, () => date.evaluate().isNotEmpty);
    expect(tester.getSize(date).width, greaterThanOrEqualTo(44));
    expect(tester.getSize(date).height, greaterThanOrEqualTo(44));
    expect(tester.takeException(), isNull);
    await _disposeWorkspace(tester, repository);
  });
}
