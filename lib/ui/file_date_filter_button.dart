import 'package:flutter/material.dart';

import '../data/file_date_filter.dart';

String describeFileDateFilter(BuildContext context, FileDateFilter filter) {
  final dates = MaterialLocalizations.of(context);
  final field = filter.field == FileDateField.created ? 'Created' : 'Modified';
  final start = dates.formatShortDate(DateTime.parse(filter.start));
  if (filter.start == filter.end) return '$field $start';
  final end = dates.formatShortDate(DateTime.parse(filter.end));
  return '$field $start–$end';
}

class FileDateFilterButton extends StatelessWidget {
  const FileDateFilterButton({
    super.key,
    required this.value,
    required this.onChanged,
    this.compact = false,
  });

  final FileDateFilter? value;
  final ValueChanged<FileDateFilter?>? onChanged;
  final bool compact;

  Future<void> _pick(BuildContext context, (FileDateField, bool) choice) async {
    final (field, range) = choice;
    final previous = value?.field == field ? value : null;
    final start = previous == null ? null : DateTime.parse(previous.start);
    final first = DateTime(1);
    final last = DateTime(9999, 12, 31);
    if (range) {
      final selected = await showDateRangePicker(
        context: context,
        firstDate: first,
        lastDate: last,
        initialDateRange: start == null
            ? null
            : DateTimeRange(start: start, end: DateTime.parse(previous!.end)),
      );
      if (context.mounted && selected != null) {
        onChanged?.call(FileDateFilter(field, selected.start, selected.end));
      }
    } else {
      final selected = await showDatePicker(
        context: context,
        firstDate: first,
        lastDate: last,
        initialDate: start ?? DateTime.now(),
      );
      if (context.mounted && selected != null) {
        onChanged?.call(FileDateFilter(field, selected, selected));
      }
    }
  }

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Flexible(
        child: PopupMenuButton<(FileDateField, bool)>(
          enabled: onChanged != null,
          tooltip: 'Filter by date',
          onSelected: (choice) => _pick(context, choice),
          itemBuilder: (_) => const [
            PopupMenuItem(
              value: (FileDateField.created, false),
              child: Text('Created on a date'),
            ),
            PopupMenuItem(
              value: (FileDateField.created, true),
              child: Text('Created in a date range'),
            ),
            PopupMenuItem(
              value: (FileDateField.modified, false),
              child: Text('Modified on a date'),
            ),
            PopupMenuItem(
              value: (FileDateField.modified, true),
              child: Text('Modified in a date range'),
            ),
          ],
          icon: compact && value == null
              ? const Icon(Icons.calendar_today_outlined)
              : null,
          child: compact && value == null
              ? null
              : Chip(
                  avatar: const Icon(Icons.calendar_today_outlined, size: 16),
                  label: Text(
                    value == null
                        ? 'Date'
                        : describeFileDateFilter(context, value!),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
        ),
      ),
      if (value != null)
        IconButton(
          tooltip: 'Clear date filter',
          onPressed: onChanged == null ? null : () => onChanged!(null),
          icon: const Icon(Icons.close),
        ),
    ],
  );
}
