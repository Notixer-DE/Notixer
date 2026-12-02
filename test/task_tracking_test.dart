import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noter/data/document_task.dart';
import 'package:noter/data/knowledge.dart';
import 'package:noter/data/markdown_document.dart';
import 'package:noter/data/notebook.dart';
import 'package:noter/data/quick_todos.dart';
import 'package:noter/data/todo_items.dart';

void main() {
  final start = DateTime.utc(2026, 11, 20, 8);

  test('board moves track time separately from the due date and project', () {
    final old = QuickTodo(
      id: 'task',
      text: 'Write outline',
      created: start,
      modified: start,
      project: 'project',
      due: '2026-11-20',
    );
    final data = {...old.toJson(), 'workStage': 'future-value'};
    expect(QuickTodo.fromJson(old.id, data).stage, TodoStage.planned);
    QuickTodo change(
      QuickTodo current,
      int minutes, {
      TodoStage? stage,
      TodoTimerAction? timer,
    }) => current.update(
      start.add(Duration(minutes: minutes)),
      project: current.project,
      due: current.due,
      stage: stage,
      timer: timer,
    );

    final moved = change(old, 1, stage: TodoStage.doing);
    expect(moved.timerStartedAt, isNull);
    final running = change(moved, 2, timer: TodoTimerAction.start);
    final planned = change(running, 7, stage: TodoStage.planned);
    expect(planned.stage, TodoStage.planned);
    expect(planned.timerPaused, isTrue);
    expect(planned.workMilliseconds, const Duration(minutes: 5).inMilliseconds);
    final runningAgain = change(planned, 9, timer: TodoTimerAction.start);
    expect(runningAgain.stage, TodoStage.doing);
    final done = change(runningAgain, 11, stage: TodoStage.done);
    expect(done.completionTime, start.add(const Duration(minutes: 11)));
    expect(done.timerStartedAt, isNull);
    expect(done.workMilliseconds, const Duration(minutes: 7).inMilliseconds);
    final reopened = change(done, 12, stage: TodoStage.planned);
    final restored = QuickTodo.fromJson(reopened.id, reopened.toJson());
    expect(restored.stage, TodoStage.planned);
    expect(restored.completionTime, isNull);
    expect(restored.due, old.due);
    expect(restored.project, old.project);
    expect(restored.workMilliseconds, done.workMilliseconds);

    final stale = change(running, 14, stage: TodoStage.doing);
    expect(planned.supersedes(stale), isTrue);
    expect(stale.supersedes(planned), isFalse);
    expect(done.supersedes(stale), isTrue);
    expect(restored.supersedes(done), isTrue);
  });

  test(
    'a linked document move preserves another occurrence’s timer and locates the edited task',
    () {
      const raw = '- [ ] Check the draft\n- [ ] Check the draft\n';
      const link = 'check-draft';
      final offsets = markdownTaskOffsets(raw);
      var source = setDocumentTaskLinkId(raw, offsets.last, link);
      source = setDocumentTaskLinkId(source, offsets.first, link);
      final note = Notebook(
        id: 'n',
        title: 'Draft',
        created: start,
        modified: start,
        paper: 'markdown',
      );
      final offset = markdownTaskOffsets(source).last;
      final task = KnowledgeTask(
        note,
        offset,
        2,
        'Check the draft',
        markdownRevision(source),
        documentTodo: documentTask(
          source,
          offset,
          'Check the draft',
          fallback: start,
        ),
        linkId: link,
      );
      final change = task.withTimer(timer: TodoTimerAction.start);
      final edit = change.documentEdit(source, now: start);
      final nextOffsets = markdownTaskOffsets(edit.source);
      expect(edit.offset, nextOffsets.last);
      final first = documentTask(
        edit.source,
        nextOffsets.first,
        '',
        fallback: start,
      );
      final selected = change
          .afterDocumentTimerEdit(
            edit.source,
            start,
            updatedOffset: edit.offset,
          )
          .todo!;
      expect(first.stage, TodoStage.doing);
      expect(first.timerStartedAt, isNull);
      expect(selected.stage, TodoStage.doing);
      expect(selected.timerStartedAt, start);
      final clipboard = copyLinkedDocumentTask(
        edit.source,
        edit.offset,
        generateId: () => 'unused',
      ).clipboard;
      final pasted = documentTask(
        clipboard,
        markdownTaskOffsets(clipboard).single,
        '',
        fallback: start,
      );
      expect(pasted.stage, TodoStage.doing);
      expect(pasted.timerStartedAt, isNull);
    },
  );

  test('timer totals survive serialization, pause and additional sessions', () {
    DateTime minutes(int elapsed) => start.add(Duration(minutes: elapsed));
    final initial = QuickTodo(
      id: 'task',
      text: 'Check',
      created: start,
      modified: start,
    );
    var todo = initial.update(
      start,
      project: 'project',
      due: null,
      timer: TodoTimerAction.start,
    );
    todo = todo.update(
      minutes(5),
      project: todo.project,
      due: null,
      timer: TodoTimerAction.pause,
    );
    expect(todo.timerPaused, isTrue);
    expect(todo.workTimeAt(minutes(20)).inMinutes, 5);
    todo = QuickTodo.fromJson(
      todo.id,
      todo.toJson(),
    ).withProject('other-project');
    todo = todo.update(
      minutes(20),
      project: todo.project,
      due: null,
      timer: TodoTimerAction.start,
    );
    todo = todo.update(
      minutes(22),
      project: todo.project,
      due: null,
      timer: TodoTimerAction.stop,
    );
    expect(todo.workTimeAt(minutes(60)).inMinutes, 7);
    todo = todo.update(
      minutes(30),
      project: todo.project,
      due: null,
      done: true,
    );
    expect(todo.completionTime, minutes(30));
    todo = todo.update(
      minutes(40),
      project: todo.project,
      due: null,
      done: false,
    );
    expect(todo.completionTime, isNull);
    todo = todo.update(
      minutes(50),
      project: todo.project,
      due: null,
      done: true,
    );
    expect(todo.completionTime, minutes(50));
    expect(todo.workTimeAt(minutes(60)).inMinutes, 7);
  });

  test('document task metadata is portable across renames and list edits', () {
    const raw = '- [ ] First\r\n- [ ] Second\r\n';
    final first = todoListItems(raw).first;
    var source = updateDocumentTask(
      raw,
      first.offset,
      timer: TodoTimerAction.start,
      countdown: const Duration(minutes: 2),
      now: start,
    );
    source = todoListItems(source).first.rename(source, 'Renamed task');
    source = updateDocumentTask(
      source,
      first.offset,
      done: true,
      now: start.add(const Duration(minutes: 3)),
    );
    final items = todoListItems(source);
    expect(items.map((item) => item.text), ['Renamed task', 'Second']);
    final task = documentTask(
      source,
      first.offset,
      items.first.text,
      fallback: DateTime.utc(2027),
    );
    expect(task.completionTime, start.add(const Duration(minutes: 3)));
    expect(task.workTimeAt(DateTime.utc(2027)).inMinutes, 3);
    expect(task.countdownRemainingAt(DateTime.utc(2027)), Duration.zero);
    expect(source.split('\r\n').length, 3);
  });

  test(
    'completed view combines quick tasks and document tasks by last completion',
    () async {
      final directory = await Directory.systemTemp.createTemp();
      addTearDown(() => directory.delete(recursive: true));
      final repository = LocalNotebookRepository(directory);
      final store = KnowledgeStore(repository);
      const raw = '- [ ] Document task\n';
      final source = updateDocumentTask(
        raw,
        todoListItems(raw).single.offset,
        done: true,
        now: start,
      );
      await repository.create(
        'Checklist',
        MarkdownDocument(source).encode(),
        paper: 'markdown',
      );
      final quick = await store.addQuickTodo('Quick task');
      await store.changeTaskStatus(quick, true);
      final view = KnowledgeView('', openTasks: true);
      final first = await KnowledgeStore(
        repository,
      ).scan(view, completedTasks: true);
      expect(first.hits.map((hit) => hit.snippet), [
        'Quick task',
        'Document task',
      ]);
      await store.changeTask(
        first.tasks.singleWhere((task) => task.quickTodo == null),
      );
      final second = await store.scan(view, completedTasks: true);
      expect(second.hits.map((hit) => hit.snippet), ['Quick task']);
      final open = await store.scan(view);
      expect(open.hits.map((hit) => hit.snippet), ['Document task']);
    },
  );
}
