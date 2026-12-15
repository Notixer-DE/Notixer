import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:mermaid_flutter/mermaid_flutter.dart';

import '../data/markdown_document.dart';

class MermaidBuilder extends MarkdownElementBuilder {
  @override
  bool isBlockElement() => true;

  @override
  Widget visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) => DiagramPreview(source: element.textContent.trimRight());
}

class DiagramPreview extends StatelessWidget {
  const DiagramPreview({super.key, required this.source});
  final String source;

  Widget _error(BuildContext context, Object error) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 320),
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Text(
        'Cannot display Mermaid diagram. Check the syntax.\n$error\n\n$source',
        style: TextStyle(color: Theme.of(context).colorScheme.error),
        maxLines: 10,
        overflow: TextOverflow.ellipsis,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    // Layout runs synchronously. Avoid processing unbounded imported fences.
    if (source.length > 16000 || '\n'.allMatches(source).length >= 300) {
      return const Text(
        'Mermaid diagram too large. Open Edit to view the source.',
      );
    }
    if (source.trim().isEmpty) return const Text('Empty Mermaid diagram');
    final theme = MaterialMermaidTheme.fromTheme(Theme.of(context));
    return Semantics(
      button: true,
      label: 'Open Mermaid diagram',
      child: InkWell(
        onTap: () => Navigator.of(context).push<void>(
          MaterialPageRoute(
            fullscreenDialog: true,
            builder: (context) => Scaffold(
              appBar: AppBar(title: const Text('Mermaid')),
              body: SafeArea(
                child: MermaidView(
                  source: source,
                  theme: theme,
                  allowFullscreen: false,
                  errorBuilder: _error,
                ),
              ),
            ),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 420),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: MermaidDiagram(
                source: source,
                theme: theme,
                keepLastGoodSceneOnError: false,
                errorBuilder: _error,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

const _samples = {
  'Flowchart':
      'flowchart TD\n  A[Start] --> B{Ready?}\n  B -->|Yes| C[Finish]\n  B -->|No| A',
  'Sequence': 'sequenceDiagram\n  Alice->>Bob: Hello!\n  Bob-->>Alice: Hi!',
  'Class': 'classDiagram\n  Animal <|-- Cat\n  Cat : +meow()',
  'Mind map': 'mindmap\n  root((Project))\n    Ideas\n    Tasks',
  'Pie chart': 'pie title Progress\n  "Done" : 60\n  "Open" : 40',
};

Future<String?> editMermaid(BuildContext context, String selection) {
  final nodes = selection.length <= 16500
      ? parseMarkdownForPreview(selection)
      : const <md.Node>[];
  final existing =
      nodes.length == 1 &&
      nodes.first is md.Element &&
      (nodes.first as md.Element).tag == MermaidFence.tag;
  return Navigator.of(context).push<String>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => _DiagramEditor(
        existing ? nodes.first.textContent.trimRight() : selection,
      ),
    ),
  );
}

class _DiagramEditor extends StatefulWidget {
  const _DiagramEditor(this.initial);
  final String initial;
  @override
  State<_DiagramEditor> createState() => _DiagramEditorState();
}

class _DiagramEditorState extends State<_DiagramEditor> {
  late final _code = TextEditingController(
    text: widget.initial.isEmpty ? _samples.values.first : widget.initial,
  );
  late String _preview = _code.text;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    _code.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Mermaid'),
      actions: [
        PopupMenuButton<String>(
          tooltip: 'Diagram templates',
          icon: const Icon(Icons.dashboard_customize_outlined),
          itemBuilder: (_) => [
            for (final entry in _samples.entries)
              PopupMenuItem(value: entry.value, child: Text(entry.key)),
          ],
          onSelected: (source) {
            _timer?.cancel();
            setState(() => _code.text = _preview = source);
          },
        ),
        IconButton(
          tooltip: 'Insert diagram',
          icon: const Icon(Icons.check),
          onPressed: () => Navigator.of(context).pop(_code.text),
        ),
      ],
    ),
    body: SafeArea(
      child: LayoutBuilder(
        builder: (context, constraints) => Flex(
          direction: constraints.maxWidth > 640 || constraints.maxHeight < 260
              ? Axis.horizontal
              : Axis.vertical,
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: TextField(
                  controller: _code,
                  expands: true,
                  minLines: null,
                  maxLines: null,
                  textAlignVertical: TextAlignVertical.top,
                  autocorrect: false,
                  enableSuggestions: false,
                  smartDashesType: SmartDashesType.disabled,
                  smartQuotesType: SmartQuotesType.disabled,
                  style: const TextStyle(fontFamily: 'monospace'),
                  decoration: const InputDecoration(hintText: 'Mermaid source'),
                  onChanged: (value) {
                    _timer?.cancel();
                    _timer = Timer(
                      const Duration(milliseconds: 300),
                      () => setState(() => _preview = value),
                    );
                  },
                ),
              ),
            ),
            Expanded(
              child: Center(child: DiagramPreview(source: _preview)),
            ),
          ],
        ),
      ),
    ),
  );
}
