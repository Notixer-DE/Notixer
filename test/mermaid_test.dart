import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mermaid_flutter/mermaid_flutter.dart';
import 'package:noter/data/markdown_document.dart';
import 'package:noter/ui/markdown_mermaid.dart';
import 'package:noter/ui/markdown_preview.dart';

void main() {
  testWidgets(
    'large diagrams render beyond both old limits and support cancellation and retry',
    (tester) async {
      final source = [
        'sequenceDiagram',
        for (var i = 0; i < 350; i++)
          'Alice->>Bob: Message $i for the background layout regression test',
      ].join('\n');
      expect(source.length, greaterThan(16000));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(child: DiagramPreview(source: source)),
          ),
        ),
      );
      await tester.tap(find.text('Rendering diagram… Cancel'));
      await tester.pump();
      expect(find.text('Render diagram'), findsOneWidget);
      await tester.tap(find.text('Render diagram'));
      await tester.pump();
      final painted = find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is ScenePainter,
      );
      for (var i = 0; i < 250 && painted.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        if (find.textContaining('Cannot display').evaluate().isNotEmpty) break;
      }
      expect(find.textContaining('Cannot display'), findsNothing);
      expect(painted, findsOneWidget);
      await tester.tap(painted);
      await tester.pumpAndSettle();
      expect(find.byType(InteractiveViewer), findsOneWidget);
      expect(painted, findsOneWidget);
      await tester.tap(find.byType(CloseButton));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'Mermaid fences render in Markdown and open an interactive viewer',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Scaffold(
            body: CustomScrollView(
              controller: scroll,
              slivers: [
                MarkdownPreview(
                  document: MarkdownDocument(
                    '~~~Mermaid\nflowchart LR\n A --> B\n~~~\n\n```dart\nprint(42);\n```\n\n> ```mermaid\n> pie\n>   "A" : 10\n> ```',
                  ),
                  scrollController: scroll,
                  onToggle: (_, _) {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(MermaidDiagram), findsNWidgets(2));
      expect(find.textContaining('print(42);'), findsWidgets);
      expect(find.textContaining('Cannot display'), findsNothing);
      await tester.tap(find.byType(MermaidDiagram).first);
      await tester.pumpAndSettle();
      expect(find.byType(MermaidView), findsOneWidget);
      await tester.tap(find.byTooltip('Zoom in'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(CloseButton));
      await tester.pumpAndSettle();
      expect(find.byType(MermaidView), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'diagram editor previews templates and recovers from syntax errors',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      String? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await editMermaid(context, '');
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      for (final template in [
        'Flowchart',
        'Sequence',
        'Class',
        'Mind map',
        'Pie chart',
      ]) {
        await tester.tap(find.byTooltip('Diagram templates'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(template));
        await tester.pumpAndSettle();
        expect(find.byType(MermaidDiagram), findsOneWidget);
        expect(
          find.textContaining('Cannot display'),
          findsNothing,
          reason: template,
        );
      }
      await tester.enterText(find.byType(TextField), 'invalid syntax');
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.textContaining('Cannot display'), findsOneWidget);
      const valid = 'flowchart TD\n A --> B';
      await tester.enterText(find.byType(TextField), valid);
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.textContaining('Cannot display'), findsNothing);
      await tester.tap(find.byTooltip('Insert diagram'));
      await tester.pumpAndSettle();
      expect(result, valid);
    },
  );
}
