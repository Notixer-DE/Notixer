import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show compute;
import 'package:mermaid_core/mermaid_core.dart' as core;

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
    if (source.trim().isEmpty) return const Text('Empty Mermaid diagram');
    final theme = MaterialMermaidTheme.fromTheme(Theme.of(context));
    if (source.length > 2000 || '\n'.allMatches(source).length >= 40) {
      return _BackgroundDiagram(this, theme);
    }
    return _viewer(
      context,
      MermaidDiagram(
        source: source,
        theme: theme,
        keepLastGoodSceneOnError: false,
        errorBuilder: _error,
      ),
      MermaidView(
        source: source,
        theme: theme,
        allowFullscreen: false,
        errorBuilder: _error,
      ),
    );
  }

  Widget _viewer(BuildContext context, Widget inline, Widget fullscreen) {
    return Semantics(
      button: true,
      label: 'Open Mermaid diagram',
      child: InkWell(
        onTap: () => Navigator.of(context).push<void>(
          MaterialPageRoute(
            fullscreenDialog: true,
            builder: (context) => Scaffold(
              appBar: AppBar(title: const Text('Mermaid')),
              body: SafeArea(child: fullscreen),
            ),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 420),
            child: FittedBox(fit: BoxFit.scaleDown, child: inline),
          ),
        ),
      ),
    );
  }
}

// Layout of large graphs is CPU-bound. Only send pure Dart data across
// isolates. TextPainter needs the UI isolate, so use the package's portable
// font metrics here and keep Flutter's exact metrics for small diagrams.
void _layout((SendPort, String, MermaidTheme) input) {
  final (reply, source, theme) = input;
  try {
    final scene = core.Mermaid(
      measurer: const core.ApproximateTextMeasurer(),
      theme: theme,
    ).render(source);
    Isolate.exit(reply, scene);
  } catch (error) {
    Isolate.exit(reply, error.toString());
  }
}

class _BackgroundDiagram extends StatefulWidget {
  const _BackgroundDiagram(this.diagram, this.theme);
  final DiagramPreview diagram;
  final MermaidTheme theme;

  @override
  State<_BackgroundDiagram> createState() => _BackgroundDiagramState();
}

class _BackgroundDiagramState extends State<_BackgroundDiagram> {
  ReceivePort? _port;
  Isolate? _worker;
  RenderScene? _scene;
  String? _error;
  bool _cancelled = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void didUpdateWidget(_BackgroundDiagram oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.diagram.source != oldWidget.diagram.source ||
        widget.theme != oldWidget.theme) {
      _start();
    }
  }

  void _stop() {
    _port?.close();
    _port = null;
    _worker?.kill(priority: Isolate.immediate);
    _worker = null;
  }

  Future<void> _start() async {
    _stop();
    _cancelled = false;
    _scene = null;
    _error = null;
    final port = _port = ReceivePort();
    port.listen((result) {
      if (_port != port) return;
      _stop();
      setState(() {
        if (result is RenderScene) {
          _scene = result;
        } else {
          _error = result is List ? result.first.toString() : result.toString();
        }
      });
    });
    try {
      final worker = await Isolate.spawn(
        _layout,
        (port.sendPort, widget.diagram.source, widget.theme),
        onError: port.sendPort,
        debugName: 'notixer:mermaid',
      );
      if (_port != port) {
        worker.kill(priority: Isolate.immediate);
      } else {
        _worker = worker;
      }
    } catch (error) {
      if (_port != port) return;
      _stop();
      setState(() => _error = error.toString());
    }
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) return widget.diagram._error(context, _error!);
    final scene = _scene;
    if (scene == null) {
      return Center(
        child: TextButton.icon(
          icon: Icon(_cancelled ? Icons.refresh : Icons.stop_circle_outlined),
          label: Text(
            _cancelled ? 'Render diagram' : 'Rendering diagram… Cancel',
          ),
          onPressed: () {
            if (_cancelled) {
              _start();
            } else {
              _stop();
              _cancelled = true;
            }
            setState(() {});
          },
        ),
      );
    }
    final painting = RepaintBoundary(
      child: CustomPaint(
        size: Size(scene.size.width, scene.size.height),
        painter: ScenePainter(scene),
      ),
    );
    return widget.diagram._viewer(
      context,
      painting,
      LayoutBuilder(
        builder: (context, box) => InteractiveViewer(
          minScale: 1,
          maxScale:
              8 *
              math.max(
                1.0,
                math.max(
                  scene.size.width / box.maxWidth,
                  scene.size.height / box.maxHeight,
                ),
              ),
          child: FittedBox(fit: BoxFit.scaleDown, child: painting),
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

String _selectedSource(String selection) {
  final nodes = parseMarkdownForPreview(selection);
  final existing =
      nodes.length == 1 &&
      nodes.first is md.Element &&
      (nodes.first as md.Element).tag == MermaidFence.tag;
  return existing ? nodes.first.textContent.trimRight() : selection;
}

Future<String?> editMermaid(BuildContext context, String selection) async {
  final source = selection.length > 2000
      ? await compute(_selectedSource, selection)
      : _selectedSource(selection);
  if (!context.mounted) return null;
  return Navigator.of(context).push<String>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => _DiagramEditor(source),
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
