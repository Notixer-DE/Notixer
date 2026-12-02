import 'journal_template.dart';
import 'notebook.dart';

enum FileDateField { created, modified }

/// Inclusive calendar dates in the user's local time zone.
class FileDateFilter {
  const FileDateFilter._(this.field, this.start, this.end);

  factory FileDateFilter(FileDateField field, DateTime start, DateTime end) =>
      FileDateFilter.fromJson({
        'field': field.name,
        'start': journalDate(start),
        'end': journalDate(end),
      });

  factory FileDateFilter.fromJson(Object? value) {
    if (value case {
      'field': String name,
      'start': String start,
      'end': String end,
    } when _validDay(start) && _validDay(end) && start.compareTo(end) <= 0) {
      final field = FileDateField.values
          .where((item) => item.name == name)
          .firstOrNull;
      if (field != null) return FileDateFilter._(field, start, end);
    }
    throw const FormatException('Invalid file date filter.');
  }

  static bool _validDay(String value) {
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) return false;
    final date = DateTime.tryParse('${value}T00:00:00Z');
    return date != null && date.year > 0 && journalDate(date) == value;
  }

  final FileDateField field;
  final String start, end;

  bool matches(Notebook note) {
    final timestamp = field == FileDateField.created
        ? note.created
        : note.modified;
    final day = journalDate(timestamp.toLocal());
    return start.compareTo(day) <= 0 && end.compareTo(day) >= 0;
  }

  Map<String, String> toJson() => {
    'field': field.name,
    'start': start,
    'end': end,
  };

  @override
  bool operator ==(Object other) =>
      other is FileDateFilter &&
      other.field == field &&
      other.start == start &&
      other.end == end;

  @override
  int get hashCode => Object.hash(field, start, end);
}
