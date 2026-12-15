import 'package:flutter/material.dart';

import '../data/catalog.dart';
import '../data/knowledge.dart';

typedef TodoPlan = ({
  String? projectId,
  String? newProject,
  DateTime? due,
  String? text,
});

Future<({DateTime? due})?> showTodoDueDateDialog(
  BuildContext context, {
  required String task,
  required DateTime? initialDate,
}) async {
  if (initialDate == null) {
    final selected = await _pickDueDate(context);
    return selected == null ? null : (due: selected);
  }
  DateTime? due = initialDate;
  return showDialog<({DateTime? due})>(
    context: context,
    builder: (_) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        scrollable: true,
        title: const Text('Due date'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(task, maxLines: 3, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 12),
            _TodoDueDateField(
              date: due,
              onChanged: (date) => setState(() => due = date),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: due == initialDate
                ? null
                : () => Navigator.pop(context, (due: due)),
            child: const Text('Save'),
          ),
        ],
      ),
    ),
  );
}

Future<DateTime?> _pickDueDate(BuildContext context, [DateTime? date]) =>
    showDatePicker(
      context: context,
      initialDate: date ?? DateTime.now(),
      firstDate: DateTime(1),
      lastDate: DateTime(9999, 12, 31),
      helpText: 'Due date',
    );

class _TodoDueDateField extends StatelessWidget {
  const _TodoDueDateField({required this.date, required this.onChanged});

  final DateTime? date;
  final ValueChanged<DateTime?> onChanged;

  Future<void> _chooseDate(BuildContext context) async {
    final selected = await _pickDueDate(context, date);
    if (context.mounted && selected != null) onChanged(selected);
  }

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      OutlinedButton.icon(
        onPressed: () => _chooseDate(context),
        icon: const Icon(Icons.calendar_today_outlined),
        label: Text(
          date == null
              ? 'Set due date'
              : MaterialLocalizations.of(context).formatMediumDate(date!),
        ),
      ),
      if (date != null)
        IconButton(
          tooltip: 'Clear due date',
          onPressed: () => onChanged(null),
          icon: const Icon(Icons.close),
        ),
    ],
  );
}

class PlanTodoDialog extends StatefulWidget {
  const PlanTodoDialog({super.key, required this.task, required this.catalog});

  final KnowledgeTask task;
  final LibraryCatalog catalog;

  @override
  State<PlanTodoDialog> createState() => _PlanTodoDialogState();
}

class _PlanTodoDialogState extends State<PlanTodoDialog> {
  static const _newProject = ':new-project:';
  late String _project = widget.task.projectFolder(widget.catalog)?.id ?? '';
  String _projectName = '';
  late String _text = widget.task.text;
  late DateTime? _due = DateTime.tryParse(widget.task.due ?? '');

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    alignment: MediaQuery.sizeOf(context).width >= 960
        ? Alignment.centerRight
        : Alignment.center,
    title: const Text('Plan to-do'),
    content: SizedBox(
      width: 380,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.task.quickTodo == null)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.link),
              title: Text(
                widget.task.note.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          if (widget.task.quickTodo != null)
            TextFormField(
              initialValue: _text,
              decoration: const InputDecoration(labelText: 'To-do'),
              onChanged: (value) => setState(() => _text = value),
            )
          else
            Text(
              widget.task.text,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
          const SizedBox(height: 16),
          DropdownButtonFormField<String>(
            isExpanded: true,
            initialValue: _project,
            decoration: const InputDecoration(
              labelText: 'Project',
              helperText: 'Projects are library folders.',
            ),
            items: [
              const DropdownMenuItem(value: '', child: Text('Unsorted')),
              for (final folder in widget.catalog.folders)
                DropdownMenuItem(
                  value: folder.id,
                  child: Text(folder.name, overflow: TextOverflow.ellipsis),
                ),
              const DropdownMenuItem(
                value: _newProject,
                child: Text('New project…'),
              ),
            ],
            onChanged: (value) => setState(() => _project = value!),
          ),
          if (_project == _newProject) ...[
            const SizedBox(height: 12),
            TextFormField(
              initialValue: _projectName,
              onChanged: (value) => setState(() => _projectName = value),
              decoration: const InputDecoration(
                labelText: 'Project name',
                helperText: 'Creates a folder in Files.',
              ),
            ),
          ],
          const SizedBox(height: 12),
          _TodoDueDateField(
            date: _due,
            onChanged: (date) => setState(() => _due = date),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed:
            (_project == _newProject && _projectName.trim().isEmpty) ||
                (widget.task.quickTodo != null && _text.trim().isEmpty)
            ? null
            : () => Navigator.pop<TodoPlan>(context, (
                projectId: _project.isEmpty || _project == _newProject
                    ? null
                    : _project,
                newProject: _project == _newProject ? _projectName : null,
                due: _due,
                text: widget.task.quickTodo == null ? null : _text,
              )),
        child: const Text('Save'),
      ),
    ],
  );
}
