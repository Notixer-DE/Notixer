import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noter/data/flashcard_deck.dart';
import 'package:noter/data/markdown_document.dart';
import 'package:noter/data/notebook.dart';
import 'package:noter/ui/flashcard_capture_dialog.dart';

void main() {
  testWidgets(
    'capture writes independent card content and a stable source link',
    (tester) async {
      final fixture = (await tester.runAsync(() async {
        final directory = await Directory.systemTemp.createTemp(
          'noter-capture-card-',
        );
        addTearDown(() => directory.delete(recursive: true));
        final repository = LocalNotebookRepository(directory);
        final source = await repository.create(
          'Biology notes',
          MarkdownDocument('Photosynthesis').encode(),
          paper: 'markdown',
        );
        return (repository, source);
      }))!;
      final (repository, source) = fixture;
      Notebook? created;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                onPressed: () async {
                  created = await captureFlashcard(
                    context,
                    repository: repository,
                    source: source,
                    selectedText: 'Photosynthesis',
                    anchor: 'line=1',
                  );
                },
                child: const Text('Open capture'),
              ),
            ),
          ),
        ),
      );
      Future<void> waitFor(bool Function() ready) async {
        for (var attempt = 0; attempt < 120; attempt++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 20));
          if (ready()) return;
        }
        fail('Flashcard capture did not complete');
      }

      await tester.tap(find.text('Open capture'));
      await waitFor(() => find.text('Create flashcard').evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Question'),
        'What process stores light energy?',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Add card'));
      await waitFor(() => created != null);
      await tester.pumpAndSettle();
      final saved = (await tester.runAsync(
        () async => FlashcardDeck.fromDocument(
          MarkdownDocument.decode(await repository.load(created!.id)),
        ),
      ))!;
      final card = saved.notes.single;
      expect(card.prompt, 'What process stores light energy?');
      expect(card.answer, 'Photosynthesis');
      expect(card.source!.noteId, source.id);
      expect(card.source!.anchor, 'line=1');
    },
  );
}
