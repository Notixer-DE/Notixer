import 'package:flutter/material.dart';

import '../data/knowledge.dart';
import '../data/quick_todos.dart';
import 'todo_timer.dart';

extension TaskColumn on TodoStage {
  String get label => switch (this) {
    TodoStage.planned => 'Planned',
    TodoStage.doing => 'In progress',
    TodoStage.done => 'Done',
  };

  IconData get icon => switch (this) {
    TodoStage.planned => Icons.radio_button_unchecked,
    TodoStage.doing => Icons.timelapse_outlined,
    TodoStage.done => Icons.check_circle_outline,
  };
}

class TaskBoardCard {
  const TaskBoardCard(this.id, this.task, this.sources);

  final String id;
  final KnowledgeTask task;
  final List<KnowledgeTask> sources;

  TodoStage get stage => task.todo!.stage;
}

class TaskBoard extends StatelessWidget {
  const TaskBoard({
    super.key,
    required this.cards,
    required this.selected,
    required this.onSelect,
    required this.onMove,
    required this.onOpen,
    required this.onPlan,
    required this.timerFor,
    required this.projectFor,
    required this.enabled,
  });

  final List<TaskBoardCard> cards;
  final TodoStage selected;
  final ValueChanged<TodoStage> onSelect;
  final void Function(TaskBoardCard, TodoStage) onMove;
  final ValueChanged<KnowledgeTask> onOpen, onPlan;
  final Widget Function(KnowledgeTask) timerFor;
  final String? Function(KnowledgeTask) projectFor;
  final bool enabled;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final wide =
          constraints.maxWidth >= 770 &&
          MediaQuery.textScalerOf(context).scale(14) <= 21;
      final lanes = {
        for (final stage in TodoStage.values) stage: <TaskBoardCard>[],
      };
      for (final card in cards) {
        lanes[card.stage]!.add(card);
      }
      return ColoredBox(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: wide
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 12,
                  children: [
                    for (final stage in TodoStage.values)
                      Expanded(
                        child: _column(
                          context,
                          stage,
                          lanes[stage]!,
                          wide: true,
                        ),
                      ),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        for (final stage in TodoStage.values)
                          ChoiceChip(
                            label: Text(
                              '${stage.label} · ${lanes[stage]!.length}',
                            ),
                            selected: selected == stage,
                            onSelected: (_) => onSelect(stage),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: _column(
                        context,
                        selected,
                        lanes[selected]!,
                        wide: false,
                      ),
                    ),
                  ],
                ),
        ),
      );
    },
  );

  Widget _column(
    BuildContext context,
    TodoStage stage,
    List<TaskBoardCard> items, {
    required bool wide,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final column = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (wide)
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 12),
            child: Row(
              children: [
                Icon(
                  stage.icon,
                  color: stage == TodoStage.doing
                      ? colors.primary
                      : colors.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      stage.label,
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                ),
                Text(
                  '${items.length}',
                  semanticsLabel: '${items.length} tasks',
                ),
              ],
            ),
          ),
        Expanded(
          child: items.isEmpty
              ? const Padding(
                  padding: EdgeInsets.all(12),
                  child: Text('No tasks'),
                )
              : ListView.separated(
                  key: PageStorageKey('task-board-${stage.name}'),
                  primary: false,
                  itemCount: items.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, index) =>
                      _card(context, items[index], draggable: wide),
                ),
        ),
      ],
    );
    if (!wide) return column;
    return DragTarget<TaskBoardCard>(
      onWillAcceptWithDetails: (details) =>
          enabled && details.data.stage != stage,
      onAcceptWithDetails: (details) => onMove(details.data, stage),
      builder: (_, candidates, _) => DecoratedBox(
        decoration: BoxDecoration(
          color: candidates.isEmpty ? null : colors.primaryContainer,
          borderRadius: BorderRadius.circular(12),
        ),
        child: column,
      ),
    );
  }

  Widget _card(
    BuildContext context,
    TaskBoardCard card, {
    required bool draggable,
  }) {
    final task = card.task;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final title = Text(task.text, style: theme.textTheme.titleMedium);
    final project = projectFor(task);
    final due = DateTime.tryParse(task.due ?? '');
    final completed = task.todo!.completionTime;
    final overdue =
        completed == null &&
        due != null &&
        due.isBefore(DateUtils.dateOnly(DateTime.now()));
    return Card(
      key: ValueKey(card.id),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: colors.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: draggable && enabled
                      ? Draggable<TaskBoardCard>(
                          data: card,
                          feedback: Material(
                            color: colors.surface,
                            elevation: 3,
                            borderRadius: BorderRadius.circular(8),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 250),
                              child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: title,
                              ),
                            ),
                          ),
                          child: MouseRegion(
                            cursor: SystemMouseCursors.grab,
                            child: title,
                          ),
                        )
                      : title,
                ),
                PopupMenuButton<
                  ({TodoStage? stage, KnowledgeTask? source, bool plan})
                >(
                  tooltip: 'Task actions',
                  enabled: enabled,
                  onSelected: (action) {
                    if (action.stage case final stage?) {
                      onMove(card, stage);
                    } else if (action.source case final source?) {
                      onOpen(source);
                    } else if (action.plan) {
                      onPlan(task);
                    }
                  },
                  itemBuilder: (_) => [
                    for (final stage in TodoStage.values.where(
                      (stage) => stage != card.stage,
                    ))
                      PopupMenuItem(
                        value: (stage: stage, source: null, plan: false),
                        child: Text(switch ((card.stage, stage)) {
                          (_, TodoStage.done) => 'Mark done',
                          (TodoStage.done, TodoStage.planned) => 'Reopen',
                          _ => 'Move to ${stage.label.toLowerCase()}',
                        }),
                      ),
                    if (task.canPlan)
                      const PopupMenuItem(
                        value: (stage: null, source: null, plan: true),
                        child: Text('Plan to-do'),
                      ),
                    if (card.sources.isNotEmpty) const PopupMenuDivider(),
                    for (final source in card.sources)
                      PopupMenuItem(
                        value: (stage: null, source: source, plan: false),
                        child: Text(
                          'Open ${source.note.title} · Line ${source.line}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                ),
              ],
            ),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                if (project != null)
                  Text(project, style: theme.textTheme.bodySmall),
                if (completed != null)
                  Text(
                    completedTaskLabel(context, completed),
                    style: theme.textTheme.bodySmall,
                  )
                else if (due != null)
                  Text(
                    '${overdue ? 'Overdue' : 'Due'} · ${MaterialLocalizations.of(context).formatShortDate(due)}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: overdue ? colors.error : null,
                    ),
                  ),
              ],
            ),
            if (task.quickTodo == null)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  onPressed: enabled ? () => onOpen(task) : null,
                  icon: const Icon(Icons.description_outlined, size: 16),
                  label: Text(
                    task.note.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            const Divider(height: 14),
            timerFor(task),
          ],
        ),
      ),
    );
  }
}
