import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noter/data/notebook.dart';
import 'package:noter/data/pdf_search.dart';
import 'package:noter/ui/editor.dart';
import 'package:noter/ui/editor_pane.dart';
import 'package:noter/data/knowledge.dart';
import 'package:noter/main.dart';
import 'package:noter/ui/document_workspace.dart';
import 'package:noter/ui/knowledge_page.dart';
import 'package:pdf/widgets.dart' as pw;

import 'widget_test.dart' show settleFileIo;

Future<Uint8List> textPdf(List<String> pages) async {
  final document = pw.Document();
  for (final text in pages) {
    document.addPage(pw.Page(build: (_) => pw.Text(text)));
  }
  return document.save();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'searches actual PDF text across pages, case-insensitively and literally',
    () async {
      final bytes = await textPdf([
        'Algebra und ALGEBRA',
        'Andere Inhalte',
        'Noch Algebra und a.b',
      ]);
      final result = await searchPdf(bytes, ' algebra ');
      expect(result.hits.map((h) => h.pageIndex), [0, 0, 2]);
      expect(result.hits.first.snippet, contains('Algebra'));
      expect(result.truncated, isFalse);
      expect((await searchPdf(bytes, 'a.b')).hits.length, 1);
      expect((await searchPdf(bytes, 'fehlend')).hits, isEmpty);
      expect((await searchPdf(bytes, '  ')).hits, isEmpty);
    },
  );

  test(
    'bounds results and distinguishes exact limit from truncation',
    () async {
      final bytes = await textPdf(['Wort Wort Wort']);
      final capped = await searchPdf(bytes, 'Wort', limit: 2);
      expect(capped.hits.length, 2);
      expect(capped.truncated, isTrue);
      expect((await searchPdf(bytes, 'Wort', limit: 3)).truncated, isFalse);
    },
  );

  test('rejects unreadable documents', () async {
    await expectLater(
      searchPdf(Uint8List.fromList([1, 2, 3]), 'Wort'),
      throwsA(anything),
    );
  });

  testWidgets(
    'PDF search opens and highlights the matched page in a workspace tab',
    (tester) async {
      final directory = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('noter-search-'),
      ))!;
      addTearDown(() => directory.delete(recursive: true));
      late LocalNotebookRepository repository;
      final first = await tester.runAsync(() async {
        repository = LocalNotebookRepository(directory);
        final pdf = await repository.create(
          'First PDF',
          await textPdf(['Other content', 'Algebra']),
        );
        await repository.create('Second PDF', await textPdf(['Algebra']));
        await KnowledgeStore(repository).capture('Markdown file', 'Algebra');
        return pdf;
      });
      await tester.pumpWidget(NoterApp(repository: repository));
      final more = find.byKey(const ValueKey('workspace-more'));
      await settleFileIo(tester, () => more.evaluate().isNotEmpty);
      await tester.tap(more);
      await tester.pumpAndSettle();
      final pdfSearch = find.text('Search PDFs');
      await tester.ensureVisible(pdfSearch);
      await tester.pumpAndSettle();
      await tester.tap(pdfSearch.hitTestable());
      await settleFileIo(
        tester,
        () => find.byType(KnowledgePage).evaluate().isNotEmpty,
      );
      final query = find
          .descendant(
            of: find.byType(KnowledgePage),
            matching: find.byType(TextField),
          )
          .first;
      await settleFileIo(
        tester,
        () =>
            query.evaluate().isNotEmpty &&
            find.textContaining('First PDF').evaluate().isNotEmpty,
      );
      await tester.enterText(query, 'algebra');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      final match = find.textContaining('First PDF · Page 2');
      await settleFileIo(tester, () => match.evaluate().isNotEmpty);
      expect(find.textContaining('Second PDF · Page 1'), findsOneWidget);
      expect(find.textContaining('Markdown file'), findsNothing);
      await tester.ensureVisible(match);
      await tester.tap(match);
      await settleFileIo(
        tester,
        () => find.byType(EditorPage).evaluate().isNotEmpty,
      );
      final editor = tester.widget<EditorPage>(find.byType(EditorPage));
      final workspace = tester.state<DocumentWorkspaceState>(
        find.byType(DocumentWorkspace),
      );
      expect(workspace.activeNotebookId, first!.id);
      expect(editor.initialPage, 1);
      expect(editor.initialQuery, 'algebra');
      final pane = tester.state<EditorPaneState>(find.byType(EditorPane));
      await settleFileIo(
        tester,
        () => pane.viewer.matchCount == 1 && pane.viewer.currentPage == 1,
      );
      expect(find.byTooltip('Close search'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'search keeps valid results when another file cannot be indexed',
    (tester) async {
      tester.view.physicalSize = const Size(750, 1334);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      late Directory directory;
      late LocalNotebookRepository repository;
      await tester.runAsync(() async {
        directory = await Directory.systemTemp.createTemp(
          'noter-search-errors-',
        );
        repository = LocalNotebookRepository(directory);
        await repository.create('Readable', await textPdf(['Algebra']));
        await File(
          '${directory.path}/broken.noter',
        ).writeAsString('not an archive');
      });
      addTearDown(() => directory.delete(recursive: true));
      await tester.pumpWidget(
        MaterialApp(
          home: KnowledgePage(
            repository: repository,
            savedView: const KnowledgeView(
              'PDFs',
              query: 'algebra',
              kind: 'pdf',
            ),
          ),
        ),
      );
      await settleFileIo(
        tester,
        () => find.textContaining('Readable · Page 1').evaluate().isNotEmpty,
      );
      final warnings = find.text('1 indexing warnings');
      expect(warnings, findsOneWidget);
      await tester.tap(warnings);
      await tester.pumpAndSettle();
      expect(find.text('Search warnings'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
