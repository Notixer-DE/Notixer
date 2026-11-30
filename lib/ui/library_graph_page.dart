import 'dart:math' as math;
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import '../data/library_graph.dart';
import '../data/notebook.dart';
import 'noter_theme.dart';

class LibraryGraphPage extends StatefulWidget {
  const LibraryGraphPage({
    super.key,
    required this.repository,
    this.sourceOverrides = const {},
    this.focusNoteId,
  });
  final NotebookRepository repository;
  final String? focusNoteId;
  final Map<String, String> sourceOverrides;
  @override
  State<LibraryGraphPage> createState() => _LibraryGraphPageState();
}

class _LibraryGraphPageState extends State<LibraryGraphPage> {
  static const _minScale = .01;

  late Future<LibraryGraph> _graph = LibraryGraph.load(
    widget.repository,
    sourceOverrides: widget.sourceOverrides,
  );
  final _transform = TransformationController();
  final _search = TextEditingController();
  bool _showTags = true, _showSearch = false, _fitPending = true;
  late bool _local = widget.focusNoteId != null;
  late String? _focusId = widget.focusNoteId == null
      ? null
      : 'note:${widget.focusNoteId}';
  String _query = '';
  _LayoutRequest? _layoutRequest;
  Future<_GraphLayout>? _layout;
  String? _tag;
  Size? _viewport;
  @override
  void dispose() {
    _transform.dispose();
    _search.dispose();
    super.dispose();
  }

  void _fit(Size viewport, double extent) {
    if (viewport.isEmpty || extent <= 0) return;
    final scale = (math.min(viewport.width, viewport.height) / extent * .92)
        .clamp(_minScale, 1.25);
    _transform.value = Matrix4.identity()
      ..translateByDouble(
        (viewport.width - extent * scale) / 2,
        (viewport.height - extent * scale) / 2,
        0,
        1,
      )
      ..scaleByDouble(scale, scale, scale, 1);
  }

  Future<void> _chooseFocus() async {
    final graph = await _graph;
    if (!mounted) return;
    final notes = graph.nodes.where((node) => !node.isTag).toList();
    final chosen = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Choose graph focus'),
        content: SizedBox(
          width: 400,
          height: MediaQuery.sizeOf(context).height * .5,
          child: ListView.builder(
            itemCount: notes.length,
            itemBuilder: (context, index) => ListTile(
              title: Text(notes[index].label),
              selected: notes[index].id == _focusId,
              onTap: () => Navigator.pop(context, notes[index].id),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
    if (chosen != null && mounted) {
      setState(() {
        _focusId = chosen;
        _local = true;
        _tag = null;
        _fitPending = true;
      });
    }
  }

  Future<void> _options(String value) async {
    try {
      if (value == 'focus' ||
          (value == 'local' && !_local && _focusId == null)) {
        await _chooseFocus();
        return;
      }
      if (value == 'warnings') {
        final graph = await _graph;
        if (!mounted) return;
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Graph indexing'),
            content: SizedBox(
              width: 400,
              height: 260,
              child: graph.warnings.isEmpty
                  ? const Center(child: Text('All files indexed.'))
                  : ListView(
                      children: [
                        for (final warning in graph.warnings)
                          ListTile(title: Text(warning)),
                      ],
                    ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Close'),
              ),
            ],
          ),
        );
        return;
      }
      if (!mounted) return;
      setState(() {
        if (value == 'tags') {
          _showTags = !_showTags;
          _tag = null;
        }
        if (value == 'local') {
          _local = !_local;
          _tag = null;
        }
        if (value == 'reload') {
          _graph = LibraryGraph.load(
            widget.repository,
            sourceOverrides: widget.sourceOverrides,
          );
        }
        _fitPending = true;
      });
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not update graph: $error')),
        );
      }
    }
  }

  void _toggleSearch() {
    FocusScope.of(context).unfocus();
    setState(() {
      _showSearch = !_showSearch;
      if (!_showSearch) {
        _search.clear();
        _query = '';
      }
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text(
        'Graph view',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      actions: [
        IconButton(
          tooltip: _showSearch ? 'Close graph search' : 'Search graph',
          onPressed: _toggleSearch,
          icon: Icon(_showSearch ? Icons.search_off : Icons.search),
        ),
        PopupMenuButton<String>(
          tooltip: 'Graph options',
          onSelected: _options,
          itemBuilder: (_) => [
            CheckedPopupMenuItem(
              value: 'tags',
              checked: _showTags,
              child: const Text('Show tags'),
            ),
            CheckedPopupMenuItem(
              value: 'local',
              checked: _local,
              child: const Text('Local graph'),
            ),
            const PopupMenuItem(
              value: 'focus',
              child: Text('Choose focus file'),
            ),
            const PopupMenuItem(value: 'reload', child: Text('Reload graph')),
            const PopupMenuItem(
              value: 'warnings',
              child: Text('Indexing status'),
            ),
          ],
        ),
      ],
    ),
    body: SafeArea(
      child: FutureBuilder<LibraryGraph>(
        future: _graph,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(
              child: Text(
                'Could not load graph: ${snapshot.error}',
                maxLines: 4,
              ),
            );
          }
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final graph = snapshot.data!;
          if (graph.nodes.isEmpty) {
            return const Center(
              child: Text('Create notes and link them to see their graph.'),
            );
          }
          final labelSize = MediaQuery.textScalerOf(context).scale(12);
          final nodeWidth = math.max(130.0, labelSize * 6 + 40);
          final nodeHeight = math.max(64.0, labelSize * 3 + 16);
          final request = (
            graph: graph,
            nodeScale: math.max(nodeWidth / 130, nodeHeight / 64),
            focusId: _local ? _focusId : null,
            tag: _tag,
            showTags: _showTags,
          );
          if (_layoutRequest != request) {
            _layoutRequest = request;
            _layout = compute(
              _layoutGraph,
              request,
              debugLabel: 'noter:graph-layout',
            );
            _fitPending = true;
          }
          return FutureBuilder<_GraphLayout>(
            future: _layout,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return Center(
                  child: Text('Could not arrange graph: ${snapshot.error}'),
                );
              }
              if (snapshot.connectionState != ConnectionState.done ||
                  snapshot.data == null) {
                return const Center(child: CircularProgressIndicator());
              }
              return _scene(snapshot.data!, graph, nodeWidth, nodeHeight);
            },
          );
        },
      ),
    ),
  );

  Widget _scene(
    _GraphLayout layout,
    LibraryGraph graph,
    double nodeWidth,
    double nodeHeight,
  ) {
    final (nodes: nodes, edges: edges, positions: positions, extent: extent) =
        layout;
    final focus = graph.nodes.where((node) => node.id == _focusId).firstOrNull;
    return Semantics(
      key: const ValueKey('graph-counts'),
      label:
          '${nodes.where((node) => !node.isTag).length} files · ${edges.length} connections',
      explicitChildNodes: true,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final viewport = Size(constraints.maxWidth, constraints.maxHeight);
          final previousViewport = _viewport;
          _viewport = viewport;
          if (_fitPending) {
            _fitPending = false;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _fit(viewport, extent);
            });
          } else if (previousViewport != null && previousViewport != viewport) {
            final shift =
                viewport.center(Offset.zero) -
                previousViewport.center(Offset.zero);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              // Preserve the scene point at the center when resizing.
              _transform.value = Matrix4.translationValues(
                shift.dx,
                shift.dy,
                0,
              )..multiply(_transform.value);
            });
          }
          return Stack(
            children: [
              Positioned.fill(
                child: ColoredBox(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  child: InteractiveViewer(
                    transformationController: _transform,
                    constrained: false,
                    minScale: _minScale,
                    maxScale: 5,
                    boundaryMargin: const EdgeInsets.all(double.infinity),
                    child: SizedBox(
                      width: extent,
                      height: extent,
                      child: Stack(
                        children: [
                          Positioned.fill(
                            child: RepaintBoundary(
                              child: CustomPaint(
                                painter: _EdgesPainter(positions, edges),
                              ),
                            ),
                          ),
                          for (final node in nodes)
                            Positioned(
                              left: positions[node.id]!.dx - nodeWidth / 2,
                              top: positions[node.id]!.dy - nodeHeight / 2,
                              width: nodeWidth,
                              height: nodeHeight,
                              child: _nodeTile(node),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              if (_showSearch ||
                  (MediaQuery.viewInsetsOf(context).bottom == 0 &&
                      (_tag != null || _local)))
                Positioned(
                  top: 8,
                  left: 8,
                  right: 8,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (_showSearch)
                        Material(
                          elevation: 2,
                          borderRadius: BorderRadius.circular(8),
                          child: TextField(
                            controller: _search,
                            autofocus: true,
                            textInputAction: TextInputAction.search,
                            onSubmitted: (_) =>
                                FocusScope.of(context).unfocus(),
                            onChanged: (value) => setState(
                              () => _query = value.trim().toLowerCase(),
                            ),
                            decoration: const InputDecoration(
                              labelText: 'Find a file or tag',
                              prefixIcon: Icon(Icons.search),
                            ),
                          ),
                        ),
                      if (MediaQuery.viewInsetsOf(context).bottom == 0)
                        Wrap(
                          spacing: 8,
                          children: [
                            if (_tag != null)
                              InputChip(
                                label: Text(
                                  '#${_tag!.substring(4)}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                onDeleted: () => setState(() {
                                  _tag = null;
                                  _fitPending = true;
                                }),
                              ),
                            if (_local && focus != null)
                              InputChip(
                                label: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 200,
                                  ),
                                  child: Text(
                                    focus.label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                onPressed: _chooseFocus,
                                onDeleted: () => setState(() {
                                  _local = false;
                                  _fitPending = true;
                                }),
                              ),
                          ],
                        ),
                    ],
                  ),
                ),
              Positioned(
                right: 12,
                bottom: 12,
                child: IconButton.filledTonal(
                  tooltip: 'Fit graph',
                  onPressed: () => _fit(viewport, extent),
                  icon: const Icon(Icons.fit_screen),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _nodeTile(LibraryGraphNode node) {
    final scheme = Theme.of(context).colorScheme;
    final tagSurface = scheme.brightness == Brightness.dark
        ? scheme.tertiaryContainer
        : const Color(0xFFFFE8C2);
    final faded =
        _query.isNotEmpty && !node.label.toLowerCase().contains(_query);
    Color tint(Color foreground) => faded
        ? Color.lerp(
            Theme.of(context).colorScheme.surfaceContainerHighest,
            foreground,
            .25,
          )!
        : foreground;
    final radius = BorderRadius.circular(node.isTag ? 28 : 8);
    return Tooltip(
      message: node.label,
      child: Material(
        color: tint(node.isTag ? tagSurface : scheme.surface),
        elevation: faded ? 0 : 1,
        borderRadius: radius,
        child: InkWell(
          key: ValueKey('graph-node-${node.id}'),
          borderRadius: radius,
          onTap: () {
            if (node.isTag) {
              setState(() {
                _tag = node.id;
                _fitPending = true;
              });
            } else {
              Navigator.pop(context, node.note);
            }
          },
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Row(
              children: [
                Icon(
                  node.isTag
                      ? Icons.tag
                      : node.note!.isMedia
                      ? Icons.perm_media_outlined
                      : node.note!.isMarkdown
                      ? Icons.description_outlined
                      : Icons.picture_as_pdf_outlined,
                  size: 18,
                  color: tint(Theme.of(context).colorScheme.onPrimaryContainer),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    node.label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: tint(Theme.of(context).colorScheme.onSurface),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

typedef _LayoutRequest = ({
  LibraryGraph graph,
  double nodeScale,
  String? focusId,
  String? tag,
  bool showTags,
});

typedef _GraphLayout = ({
  List<LibraryGraphNode> nodes,
  List<LibraryGraphEdge> edges,
  Map<String, Offset> positions,
  double extent,
});

_GraphLayout _layoutGraph(_LayoutRequest request) {
  final (
    graph: graph,
    nodeScale: nodeScale,
    focusId: focusId,
    tag: tag,
    showTags: showTags,
  ) = request;
  final localIds = <String>{?focusId};
  final tagged = <String>{?tag};
  for (final edge in graph.edges) {
    if (edge.from == focusId) localIds.add(edge.to);
    if (edge.to == focusId) localIds.add(edge.from);
    if (edge.to == tag) tagged.add(edge.from);
  }
  final nodes = graph.nodes
      .where(
        (node) =>
            (focusId == null || localIds.contains(node.id)) &&
            (showTags || !node.isTag) &&
            (tag == null || tagged.contains(node.id)),
      )
      .toList();
  final ids = {for (final node in nodes) node.id};
  final edges = graph.edges
      .where((edge) => ids.contains(edge.from) && ids.contains(edge.to))
      .toList();
  final extent = math.max(400.0, math.sqrt(nodes.length) * 150) * nodeScale;
  final positions = _layOutNodes(nodes, edges, extent, nodeScale);
  return (nodes: nodes, edges: edges, positions: positions, extent: extent);
}

/// A deterministic force layout for small libraries; bounded grid placement for
/// large libraries avoids quadratic work when opening a sizeable collection.
Map<String, Offset> _layOutNodes(
  List<LibraryGraphNode> nodes,
  List<LibraryGraphEdge> edges,
  double extent,
  double nodeScale,
) {
  final positions = <String, Offset>{};
  final count = nodes.length;
  if (count == 0) return positions;
  if (count == 1) return {nodes.single.id: Offset(extent / 2, extent / 2)};
  if (count > 180) {
    final columns = math.sqrt(count).ceil();
    for (var i = 0; i < count; i++) {
      positions[nodes[i].id] = Offset(
        90 * nodeScale +
            (i % columns) *
                (extent - 180 * nodeScale) /
                math.max(1, columns - 1),
        90 * nodeScale +
            (i ~/ columns) *
                (extent - 180 * nodeScale) /
                math.max(1, columns - 1),
      );
    }
    return positions;
  }
  for (var i = 0; i < count; i++) {
    final angle = i * math.pi * 2 / count;
    positions[nodes[i].id] = Offset(
      extent / 2 + math.cos(angle) * extent * .32,
      extent / 2 + math.sin(angle) * extent * .32,
    );
  }
  for (var step = 0; step < 70; step++) {
    final forces = {for (final node in nodes) node.id: Offset.zero};
    for (var i = 0; i < count; i++) {
      for (var j = i + 1; j < count; j++) {
        final a = nodes[i].id, b = nodes[j].id;
        final delta = positions[a]! - positions[b]!;
        final distance = math.max(1.0, delta.distance);
        final push =
            delta /
            distance *
            math.min(
              20 * nodeScale,
              9000 * nodeScale * nodeScale / (distance * distance),
            );
        forces[a] = forces[a]! + push;
        forces[b] = forces[b]! - push;
      }
    }
    for (final edge in edges) {
      if (!positions.containsKey(edge.from) ||
          !positions.containsKey(edge.to)) {
        continue;
      }
      final delta = positions[edge.to]! - positions[edge.from]!;
      final distance = math.max(1.0, delta.distance);
      final pull = delta / distance * (distance - 170 * nodeScale) * .025;
      forces[edge.from] = forces[edge.from]! + pull;
      forces[edge.to] = forces[edge.to]! - pull;
    }
    for (final node in nodes) {
      final next = positions[node.id]! + forces[node.id]!;
      positions[node.id] = Offset(
        next.dx.clamp(80 * nodeScale, extent - 80 * nodeScale),
        next.dy.clamp(48 * nodeScale, extent - 48 * nodeScale),
      );
    }
  }
  return positions;
}

class _EdgesPainter extends CustomPainter {
  _EdgesPainter(this.positions, this.edges);
  final Map<String, Offset> positions;
  final List<LibraryGraphEdge> edges;
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = NoterTheme.secondary.withValues(alpha: .6)
      ..strokeWidth = 1.5;
    for (final edge in edges) {
      final from = positions[edge.from]!, to = positions[edge.to]!;
      canvas.drawLine(from, to, paint);
    }
  }

  @override
  bool shouldRepaint(_EdgesPainter oldDelegate) =>
      oldDelegate.positions != positions || oldDelegate.edges != edges;
}
