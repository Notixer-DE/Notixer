import 'package:flutter/material.dart';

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
            ('Maximum interval (days)', _maximum),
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
