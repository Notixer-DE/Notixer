import 'package:flutter/material.dart';

import '../data/notebook.dart';
import 'quick_switcher.dart';

Future<Notebook?> showNotePicker(
  BuildContext context, {
  required String title,
  required List<Notebook> notes,
}) async {
  Notebook? chosen;
  final matches = [
    for (final note in notes)
      QuickSwitchEntry(
        note.title,
        note.isPdf ? Icons.picture_as_pdf_outlined : Icons.description_outlined,
        () {
          chosen = note;
        },
      ),
  ];
  final result = await showDialog<QuickSwitchEntry>(
    context: context,
    builder: (_) => QuickSwitcher(
      label: title,
      hint: 'Find a note by title',
      emptyMessage: 'No matching notes',
      commands: const [],
      loadFiles: () async =>
          (recent: matches.take(40).toList(), files: matches),
    ),
  );
  await result?.run();
  return chosen;
}
