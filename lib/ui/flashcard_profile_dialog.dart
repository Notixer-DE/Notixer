import 'package:flutter/material.dart';
import 'package:fsrs/fsrs.dart' as fsrs;

import '../data/flashcard_profile.dart';

Future<FlashcardProfile?> showFlashcardProfile(
  BuildContext context,
  FlashcardProfile profile, {
  String? suggestedName,
}) => showDialog<FlashcardProfile>(
  context: context,
  builder: (_) =>
      _ProfileDialog(profile: profile, suggestedName: suggestedName),
);

class _ProfileDialog extends StatefulWidget {
  const _ProfileDialog({required this.profile, this.suggestedName});

  final FlashcardProfile profile;
  final String? suggestedName;

  @override
  State<_ProfileDialog> createState() => _ProfileDialogState();
}

enum _IntervalUnit {
  minutes('Minutes', 1),
  hours('Hours', 60),
  days('Days', 1440);

  const _IntervalUnit(this.label, this.minutesPerUnit);
  final String label;
  final int minutesPerUnit;

  static _IntervalUnit forMinutes(int? minutes) => switch (minutes) {
    final int value when value % 1440 == 0 => days,
    final int value when value % 60 == 0 => hours,
    _ => _IntervalUnit.minutes,
  };
}

class _ProfileDialogState extends State<_ProfileDialog> {
  late final _name = TextEditingController(
    text: widget.suggestedName ?? widget.profile.name,
  );
  late final _retention = TextEditingController(
    text: (widget.profile.retention * 100).round().toString(),
  );
  late final _maximum = TextEditingController(
    text: widget.profile.maximumDays.toString(),
  );
  late final _new = TextEditingController(
    text: widget.profile.newPerDay.toString(),
  );
  late final _reviews = TextEditingController(
    text: widget.profile.reviewsPerDay.toString(),
  );
  late final _dayStart = TextEditingController(
    text: widget.profile.dayStartHour.toString(),
  );
  late final _learning = TextEditingController(
    text: widget.profile.learningMinutes.join(', '),
  );
  late final _relearning = TextEditingController(
    text: widget.profile.relearningMinutes.join(', '),
  );
  late final _units = {
    for (final rating in fsrs.Rating.values)
      rating: _IntervalUnit.forMinutes(widget.profile.ratingMinutes[rating]),
  };
  late final _intervals = {
    for (final rating in fsrs.Rating.values)
      rating: TextEditingController(
        text: switch (widget.profile.ratingMinutes[rating]) {
          final int minutes =>
            (minutes ~/ _units[rating]!.minutesPerUnit).toString(),
          null => '',
        },
      ),
  };
  late bool _bury = widget.profile.burySiblings;
  String? _error;

  void _save() {
    List<int> minutes(TextEditingController field) => field.text.trim().isEmpty
        ? []
        : field.text
              .split(',')
              .map((value) => int.parse(value.trim()))
              .toList();
    try {
      final intervals = <fsrs.Rating, int>{};
      for (final MapEntry(key: rating, value: field) in _intervals.entries) {
        final value = field.text.trim();
        if (value.isEmpty) continue;
        final amount = int.tryParse(value);
        final multiplier = _units[rating]!.minutesPerUnit;
        if (amount == null ||
            amount < 1 ||
            amount > FlashcardProfile.maxRatingMinutes ~/ multiplier) {
          throw const FormatException(
            'Use a whole number between one minute and 36500 days for each rating.',
          );
        }
        intervals[rating] = amount * multiplier;
      }
      final profile = FlashcardProfile(
        name: _name.text,
        retention: int.parse(_retention.text.trim()) / 100,
        maximumDays: int.parse(_maximum.text.trim()),
        learningMinutes: minutes(_learning),
        relearningMinutes: minutes(_relearning),
        newPerDay: int.parse(_new.text.trim()),
        reviewsPerDay: int.parse(_reviews.text.trim()),
        burySiblings: _bury,
        dayStartHour: int.parse(_dayStart.text.trim()),
        ratingMinutes: intervals,
      );
      Navigator.pop(context, profile);
    } on FormatException catch (error) {
      setState(
        () => _error = error.source == null
            ? error.message
            : 'Use whole numbers and comma-separated minute values.',
      );
    }
  }

  @override
  void dispose() {
    for (final controller in [
      _name,
      _retention,
      _maximum,
      _new,
      _reviews,
      _dayStart,
      _learning,
      _relearning,
      ..._intervals.values,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('Learning profile'),
    content: SizedBox(
      width: 440,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _name,
            decoration: const InputDecoration(labelText: 'Profile name'),
            maxLength: 80,
          ),
          for (final (label, controller) in [
            ('Desired retention (%)', _retention),
            ('Maximum FSRS interval (days)', _maximum),
            ('New cards per day', _new),
            ('Reviews per day', _reviews),
            ('Study day start (local hour, 0–23)', _dayStart),
          ])
            TextField(
              controller: controller,
              decoration: InputDecoration(labelText: label),
              keyboardType: TextInputType.number,
            ),
          TextField(
            controller: _learning,
            decoration: const InputDecoration(
              labelText: 'Learning steps (minutes)',
              helperText: 'Separate steps with commas.',
            ),
          ),
          TextField(
            controller: _relearning,
            decoration: const InputDecoration(
              labelText: 'Relearning steps (minutes)',
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Rating intervals',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const Text('Leave an interval empty to use FSRS for that rating.'),
          for (final rating in fsrs.Rating.values)
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _intervals[rating],
                    decoration: InputDecoration(
                      labelText:
                          '${rating.name[0].toUpperCase()}${rating.name.substring(1)}',
                      hintText: 'Automatic',
                    ),
                    keyboardType: TextInputType.number,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: DropdownButtonFormField<_IntervalUnit>(
                    initialValue: _units[rating],
                    isExpanded: true,
                    items: [
                      for (final unit in _IntervalUnit.values)
                        DropdownMenuItem(value: unit, child: Text(unit.label)),
                    ],
                    onChanged: (unit) => _units[rating] = unit!,
                  ),
                ),
              ],
            ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Delay related cards until tomorrow'),
            value: _bury,
            onChanged: (value) => setState(() => _bury = value!),
          ),
          if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _save, child: const Text('Save profile')),
    ],
  );
}
