import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/foundation.dart' show compute, mapEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'dart:typed_data';

import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;

import '../data/markdown_document.dart';
import 'markdown_mermaid.dart';
import 'markdown_style.dart';

class _PreviewBlock {
  _PreviewBlock(
    this.node,
    this.key,
    this.offsets,
    this.headings,
    this.taskLabels,
  );
  final md.Node node;
  final String key;
  final List<int> offsets;
  final List<String> headings, taskLabels;
}

Object _nodeKey(md.Node node) => node is md.Element
    ? [
        node.tag,
        node.attributes,
        [for (final child in node.children ?? <md.Node>[]) _nodeKey(child)],
      ]
    : (node as md.Text).text;

List<String> _taskLabels(md.Node node) {
  final labels = <String>[];
  void visit(md.Node current) {
    if (current is! md.Element) return;
    final children = current.children ?? const <md.Node>[];
    // MarkdownBuilder constructs the leading checkbox after its descendants.
    // Keep labels in the same order as the checkbox callbacks and offsets.
    for (final child in children) {
      visit(child);
    }
    if (current.tag == 'li' &&
        current.attributes['class'] == 'task-list-item') {
      final label = children
          .where(
            (child) =>
                child is! md.Element ||
                (child.tag != 'ul' && child.tag != 'ol'),
          )
          .map((child) => child.textContent)
          .join()
          .trim();
      labels.add(label.isEmpty ? 'To-do item' : label);
    }
  }

  visit(node);
  return labels;
}

List<_PreviewBlock> _parsePreview(String source) {
  final nodes = <md.Node>[];
  for (final node in parseMarkdownForPreview(source)) {
    if (node is md.Element && (node.tag == 'ul' || node.tag == 'ol')) {
      var index = int.tryParse(node.attributes['start'] ?? '') ?? 1;
      for (final item in node.children!) {
        nodes.add(
          md.Element(node.tag, [item])
            ..attributes.addAll(node.attributes)
            ..attributes['start'] = '${index++}',
        );
      }
    } else {
      nodes.add(node);
    }
  }
  final offsets = markdownTaskOffsets(source, renderingOrder: true);
  final taskLabels = nodes.map(_taskLabels).toList();
  // A parser mismatch must never make a checkbox edit a different task.
  final mapped =
      taskLabels.fold(0, (sum, labels) => sum + labels.length) ==
          offsets.length &&
      offsets.toSet().length == offsets.length;
  var checkbox = 0, heading = 0;
  final headings = markdownHeadingsFromNodes(nodes);
  final occurrences = <String, int>{};
  return [
    for (var index = 0; index < nodes.length; index++)
      (() {
        final node = nodes[index];
        final count = taskLabels[index].length;
        final tasks = mapped
            ? offsets.sublist(checkbox, checkbox + count)
            : <int>[];
        checkbox += count;
        final fingerprint = jsonEncode(_nodeKey(node));
        final occurrence = occurrences.update(
          fingerprint,
          (value) => value + 1,
          ifAbsent: () => 0,
        );
        final headingCount = markdownHeadingsFromNodes([node]).length;
        final slugs = headings.sublist(heading, heading + headingCount);
        heading += headingCount;
        return _PreviewBlock(
          node,
          '$fingerprint:$occurrence',
          tasks,
          slugs,
          taskLabels[index],
        );
      })(),
  ];
}

List<int> _matchingBlocks((String, List<_PreviewBlock>) search) {
  final (query, blocks) = search;
  final pattern = RegExp(
    RegExp.escape(query),
    caseSensitive: false,
    unicode: true,
  );
  return [
    for (var index = 0; index < blocks.length; index++)
      if (pattern.hasMatch(blocks[index].node.textContent)) index,
  ];
}

Future<List<_PreviewBlock>> _parseOffThread(String source) =>
    compute(_parsePreview, source, debugLabel: 'noter:markdown-preview');

enum MarkdownTaskAction { copy, trackTime, dueDate }

typedef MarkdownTaskActionCallback =
    void Function(MarkdownTaskAction action, int offset, String label);

/// Parse large documents off the UI isolate; build and retain only nearby
/// Markdown blocks. Scrolling and save-status updates never parse the source.
class MarkdownPreview extends StatefulWidget {
  const MarkdownPreview({
    super.key,
    required this.document,
    this.zoom = 1,
    required this.scrollController,
    required this.onToggle,
    this.onFollow,
    this.onTaskAction,
    this.showImages = true,
  });
  final MarkdownDocument document;
  final double zoom;
  final ScrollController scrollController;
  final void Function(int offset, bool checked) onToggle;
  final void Function(String href)? onFollow;
  final MarkdownTaskActionCallback? onTaskAction;
  final bool showImages;
  @override
  State<MarkdownPreview> createState() => MarkdownPreviewState();
}

class MarkdownPreviewState extends State<MarkdownPreview> {
  final _anchors = <String, GlobalKey>{};
  final _sourceLineKey = GlobalKey();
  String? _sourceLineBlock;
  String? _highlightedBlock;
  final _widgets = <String, Widget>{};
  List<_PreviewBlock>? _blocks;
  SliverChildBuilderDelegate? _delegate;
  Future<void> _ready = Future.value();
  Future<void> get ready => _ready;
  int _generation = 0, _navigation = 0;
  String? _pendingSource, _error;
  int debugParses = 0, debugBlockBuilds = 0;
  int get debugCachedBlocks => _widgets.length;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(MarkdownPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    final assetsChanged = !mapEquals(
      oldWidget.document.assets,
      widget.document.assets,
    );
    final zoomChanged = oldWidget.zoom != widget.zoom;
    final taskActionsChanged =
        (oldWidget.onTaskAction == null) != (widget.onTaskAction == null);
    final linkChanged =
        (oldWidget.onFollow == null) != (widget.onFollow == null);
    final styleChanged =
        assetsChanged ||
        zoomChanged ||
        taskActionsChanged ||
        linkChanged ||
        oldWidget.showImages != widget.showImages;
    if (styleChanged) _widgets.clear();
    if (oldWidget.document.source != widget.document.source) {
      _navigation++;
      _load();
    } else if (styleChanged) {
      _makeDelegate();
    }
  }

  void _load() {
    final source = widget.document.source;
    final generation = ++_generation;
    _pendingSource = source;
    _error = null;
    debugParses++;
    if (source.length < 16384) {
      _install(_parsePreview(source));
      _ready = Future.value();
    } else {
      _ready = _parseOffThread(source)
          .then((blocks) {
            if (mounted && generation == _generation) {
              setState(() => _install(blocks));
            }
          })
          .catchError((Object error) {
            if (mounted && generation == _generation) {
              setState(() {
                _pendingSource = null;
                _error = 'Could not load the preview: $error';
              });
            }
          });
    }
  }

  void _install(List<_PreviewBlock> blocks) {
    final used = {for (final block in blocks) ...block.headings};
    for (final slug in used) {
      _anchors.putIfAbsent(slug, GlobalKey.new);
    }
    _anchors.removeWhere((slug, _) => !used.contains(slug));
    _blocks = blocks;
    _pendingSource = null;
    _makeDelegate();
  }

  void _makeDelegate() {
    final blocks = _blocks;
    if (blocks == null) return;
    final indices = {for (var i = 0; i < blocks.length; i++) blocks[i].key: i};
    _delegate = SliverChildBuilderDelegate(
      (context, index) {
        final block = blocks[index];
        final compactTaskSpacing =
            block.offsets.isNotEmpty &&
            index + 1 < blocks.length &&
            blocks[index + 1].offsets.isNotEmpty;
        final cacheKey =
            '${block.key}:${block.offsets}:${block.headings}:$compactTaskSpacing:${[for (final slug in block.headings) identityHashCode(_anchors[slug])]}';
        final cached = _widgets.remove(cacheKey);
        final child =
            cached ??
            _MarkdownBlock(
              key: ValueKey(block.key),
              node: block.node,
              zoom: widget.zoom,
              offsets: block.offsets,
              taskLabels: block.taskLabels,
              compactTaskSpacing: compactTaskSpacing,
              headingKeys: [for (final slug in block.headings) _anchors[slug]!],
              assets: widget.document.assets,
              showImages: widget.showImages,
              onToggle: (offset, checked) {
                if (_pendingSource == null) {
                  widget.onToggle(offset, checked);
                }
              },
              onFollow: widget.onFollow == null
                  ? null
                  : (href) => widget.onFollow?.call(href),
              onTaskAction: widget.onTaskAction == null
                  ? null
                  : (action, offset, label) {
                      if (_pendingSource == null) {
                        widget.onTaskAction?.call(action, offset, label);
                      }
                    },
            );
        if (cached == null) debugBlockBuilds++;
        _widgets[cacheKey] = child;
        while (_widgets.length > 256) {
          _widgets.remove(_widgets.keys.first);
        }
        final content = block.key == _highlightedBlock
            ? ColoredBox(
                color: Theme.of(context).colorScheme.tertiaryContainer,
                child: child,
              )
            : child;
        return block.key == _sourceLineBlock
            ? KeyedSubtree(
                key: ValueKey(block.key),
                child: KeyedSubtree(key: _sourceLineKey, child: content),
              )
            : content;
      },
      childCount: blocks.length,
      addAutomaticKeepAlives: false,
      findChildIndexCallback: (key) =>
          key is ValueKey<String> ? indices[key.value] : null,
    );
  }

  Future<bool> scrollToHeading(String slug) async {
    await ready;
    if (!mounted) return false;
    final key = _anchors[slug];
    if (key == null) return false;
    return _scrollToTarget(key);
  }

  Future<List<int>> findText(String query) async {
    await ready;
    final blocks = _blocks;
    if (!mounted || blocks == null) return [];
    final search = (query, blocks);
    return widget.document.source.length < 16384
        ? _matchingBlocks(search)
        : compute(_matchingBlocks, search, debugLabel: 'noter:find-preview');
  }

  Future<void> revealSearchMatch(int index) async {
    final blocks = _blocks;
    if (blocks == null || index < 0 || index >= blocks.length) return;
    await _revealBlock(blocks[index], highlight: true);
  }

  void clearSearchHighlight() {
    if (_highlightedBlock == null) return;
    _navigation++;
    setState(() {
      _highlightedBlock = null;
      _makeDelegate();
    });
  }

  Future<bool> scrollToSourceLine(int line) async {
    await ready;
    final blocks = _blocks;
    if (!mounted || blocks == null) return false;
    final source = widget.document.source;
    var start = 0;
    for (var i = 1; i < line; i++) {
      final next = source.indexOf('\n', start);
      if (next < 0) return false;
      start = next + 1;
    }
    final end = source.indexOf('\n', start);
    final stop = end == -1 ? source.length : end;
    var target = blocks
        .where(
          (block) =>
              block.offsets.any((offset) => offset >= start && offset < stop),
        )
        .firstOrNull;
    if (target == null) {
      String normalize(String value) =>
          value.replaceAll(RegExp(r'\s+'), ' ').trim();
      final sourceLine = source.substring(start, stop);
      final plain = normalize(
        parseMarkdownForPreview(
          sourceLine,
        ).map((node) => node.textContent).join(' '),
      );
      if (plain.isEmpty) return false;
      final prefix = const LineSplitter().convert(source.substring(0, start));
      final occurrence = prefix
          .where((line) => line.trim() == sourceLine.trim())
          .length;
      target = blocks
          .where((block) => normalize(block.node.textContent).contains(plain))
          .skip(occurrence)
          .firstOrNull;
    }
    if (target == null) return false;
    return _revealBlock(target);
  }

  Future<bool> _revealBlock(
    _PreviewBlock block, {
    bool highlight = false,
  }) async {
    final navigation = ++_navigation;
    setState(() {
      _sourceLineBlock = block.key;
      _highlightedBlock = highlight ? block.key : null;
      _makeDelegate();
    });
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || navigation != _navigation) return false;
    return _scrollToTarget(_sourceLineKey);
  }

  Future<bool> _scrollToTarget(GlobalKey key) async {
    final navigation = ++_navigation;
    final scroll = widget.scrollController;
    if (!scroll.hasClients) return false;
    if (key.currentContext == null) {
      scroll.jumpTo(0);
      await WidgetsBinding.instance.endOfFrame;
    }
    while (mounted && navigation == _navigation && scroll.hasClients) {
      final target = key.currentContext;
      if (target != null && target.mounted) {
        await Scrollable.ensureVisible(
          target,
          duration: const Duration(milliseconds: 200),
        );
        return true;
      }
      final position = scroll.position;
      final next = (position.pixels + position.viewportDimension * .8).clamp(
        0.0,
        position.maxScrollExtent,
      );
      if (next <= position.pixels) return false;
      scroll.jumpTo(next);
      await WidgetsBinding.instance.endOfFrame;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) => _error != null
      ? SliverToBoxAdapter(child: Text(_error!))
      : _delegate == null
      ? const SliverToBoxAdapter(child: LinearProgressIndicator())
      : widget.document.source.trim().isEmpty
      ? const SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Text('This note is empty.'),
          ),
        )
      : SliverList(delegate: _delegate!);

  @override
  void dispose() {
    _generation++;
    _navigation++;
    _widgets.clear();
    super.dispose();
  }
}

class _MarkdownBlock extends StatefulWidget {
  const _MarkdownBlock({
    super.key,
    required this.node,
    required this.zoom,
    required this.offsets,
    required this.taskLabels,
    required this.compactTaskSpacing,
    required this.headingKeys,
    required this.assets,
    required this.showImages,
    required this.onToggle,
    required this.onFollow,
    this.onTaskAction,
  });
  final md.Node node;
  final double zoom;
  final List<int> offsets;
  final List<String> taskLabels;
  final bool compactTaskSpacing;
  final List<GlobalKey> headingKeys;
  final Map<String, Uint8List> assets;
  final bool showImages;
  final void Function(int, bool) onToggle;
  final void Function(String)? onFollow;
  final MarkdownTaskActionCallback? onTaskAction;
  @override
  State<_MarkdownBlock> createState() => _MarkdownBlockState();
}

class _MarkdownBlockState extends State<_MarkdownBlock>
    implements MarkdownBuilderDelegate {
  final _recognizers = <GestureRecognizer>[];
  List<Widget> _children = [];
  void _release() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    _recognizers.clear();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _build();
  }

  @override
  void didUpdateWidget(_MarkdownBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    _build();
  }

  void _build() {
    _release();
    var checkbox = 0, heading = 0;
    final menus = <Widget, Widget>{};
    final style = noterMarkdownStyle(
      context,
      zoom: widget.zoom,
    ).copyWith(listIndent: widget.taskLabels.isEmpty ? null : 44);
    MarkdownBuilder makeBuilder(
      Map<String, MarkdownElementBuilder> builders,
    ) => MarkdownBuilder(
      delegate: this,
      selectable: true,
      styleSheet: style,
      imageDirectory: null,
      imageBuilder: (uri, title, alt) {
        if (!widget.showImages) return Text(alt ?? 'Attachment');
        final bytes = widget.assets[markdownAssetPath(uri)];
        if (bytes == null) {
          return Text(
            'Image unavailable: ${alt ?? uri}. External images are not loaded automatically.',
          );
        }
        final image = Image.memory(
          bytes,
          cacheWidth: 1400,
          errorBuilder: (_, _, _) => const Text('Could not display the image.'),
        );
        if (widget.onFollow == null) return image;
        return Tooltip(
          message: 'Open image viewer',
          child: InkWell(
            onTap: () => widget.onFollow?.call(uri.toString()),
            child: image,
          ),
        );
      },
      checkboxBuilder: (checked) {
        final index = checkbox++;
        // A Checkbox has no text baseline: the Row otherwise uses the bottom
        // of its touch target. Align its centre with the first text line.
        final metrics = TextPainter(
          text: TextSpan(
            text: 'x',
            style: DefaultTextStyle.of(context).style.merge(style.p),
          ),
          textDirection: Directionality.of(context),
          textScaler: style.textScaler ?? MediaQuery.textScalerOf(context),
          strutStyle: StrutStyle(
            fontFamily: style.p?.fontFamily,
            fontSize: style.p?.fontSize,
            height: style.p?.height,
            leading: 0,
            forceStrutHeight: true,
          ),
        )..layout();
        final baseline =
            22 +
            metrics.computeDistanceToActualBaseline(TextBaseline.alphabetic) -
            metrics.height / 2;
        metrics.dispose();
        final bullet = _CheckboxBaseline(
          baseline: baseline,
          child: SizedBox.square(
            dimension: 44,
            child: Checkbox(
              semanticLabel: index < widget.taskLabels.length
                  ? widget.taskLabels[index]
                  : 'To-do item',
              value: checked,
              onChanged: index >= widget.offsets.length
                  ? null
                  : (value) => widget.onToggle(widget.offsets[index], value!),
            ),
          ),
        );
        if (widget.onTaskAction != null && index < widget.offsets.length) {
          menus[bullet] = _CheckboxBaseline(
            baseline: baseline,
            child: _taskMenu(index),
          );
        }
        return bullet;
      },
      bulletBuilder: null,
      builders: {...builders, MermaidFence.tag: MermaidBuilder()},
      paddingBuilders: const {},
      listItemCrossAxisAlignment: MarkdownListItemCrossAxisAlignment.baseline,
    );
    final node = widget.node;
    final rootHeading =
        widget.headingKeys.length == 1 &&
        node is md.Element &&
        node.tag.length == 2 &&
        node.tag.startsWith('h');
    if (rootHeading || widget.headingKeys.isEmpty) {
      final children = makeBuilder(const {}).build([node]);
      _children = rootHeading
          ? [_anchoredHeading(widget.headingKeys.single, children.single)]
          : children;
    } else {
      final builder = makeBuilder({
        for (var level = 1; level <= 6; level++)
          'h$level': _HeadingBuilder(
            () => widget.headingKeys[heading++],
            (element) => makeBuilder(const {}).build([element]).single,
          ),
      });
      _children = builder.build([node]);
    }
    if (menus.isNotEmpty) {
      _children = [for (final child in _children) _withTaskMenus(child, menus)];
    }
  }

  // MarkdownBuilder places the bullet in a SizedBox beside a Flexible body.
  // Attach the menu to the body's first block so nested rows keep their width.
  Widget _withTaskMenus(Widget child, Map<Widget, Widget> menus) =>
      switch (child) {
        Row(children: [final SizedBox bullet, final Flexible body]) => Row(
          mainAxisSize: child.mainAxisSize,
          crossAxisAlignment: child.crossAxisAlignment,
          textBaseline: child.textBaseline,
          children: [
            bullet,
            Flexible(
              fit: body.fit,
              child: _taskBody(
                _withTaskMenus(body.child, menus),
                menus[bullet.child],
              ),
            ),
          ],
        ),
        Column() => Column(
          mainAxisSize: child.mainAxisSize,
          crossAxisAlignment: child.crossAxisAlignment,
          children: [
            for (final block in child.children) _withTaskMenus(block, menus),
          ],
        ),
        DecoratedBox(child: final body?) => DecoratedBox(
          decoration: child.decoration,
          position: child.position,
          child: _withTaskMenus(body, menus),
        ),
        Padding(child: final body?) => Padding(
          key: child.key,
          padding: child.padding,
          child: _withTaskMenus(body, menus),
        ),
        _ => child,
      };

  Widget _taskBody(Widget body, Widget? menu) {
    if (menu == null) return body;
    Widget row(Widget label) => Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Expanded(child: label),
        menu,
      ],
    );
    if (body is! Column || body.children.isEmpty) return row(body);
    return Column(
      mainAxisSize: body.mainAxisSize,
      crossAxisAlignment: body.crossAxisAlignment,
      children: [row(body.children.first), ...body.children.skip(1)],
    );
  }

  @override
  GestureRecognizer createLink(String text, String? href, String title) {
    final recognizer = TapGestureRecognizer();
    if (href != null && widget.onFollow != null) {
      recognizer.onTap = () => widget.onFollow?.call(href);
    }
    _recognizers.add(recognizer);
    return recognizer;
  }

  @override
  TextSpan formatText(MarkdownStyleSheet styleSheet, String code) => TextSpan(
    style: styleSheet.code,
    text: code.replaceAll(RegExp(r'\n$'), ''),
  );

  Widget _taskMenu(int index) => SizedBox.square(
    dimension: 44,
    child: PopupMenuButton<MarkdownTaskAction>(
      tooltip: 'Task actions',
      icon: const Icon(Icons.more_vert, size: 20),
      iconColor: Theme.of(context).colorScheme.onSurfaceVariant,
      padding: EdgeInsets.zero,
      onSelected: (action) => widget.onTaskAction?.call(
        action,
        widget.offsets[index],
        widget.taskLabels[index],
      ),
      itemBuilder: (_) => const [
        PopupMenuItem(
          value: MarkdownTaskAction.copy,
          child: Text('Copy linked to-do'),
        ),
        PopupMenuItem(
          value: MarkdownTaskAction.trackTime,
          child: Text('Track time'),
        ),
        PopupMenuItem(
          value: MarkdownTaskAction.dueDate,
          child: Text('Set due date'),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final column = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: _children,
    );
    return Padding(
      padding: EdgeInsets.only(
        bottom: widget.compactTaskSpacing
            ? 2
            : noterMarkdownStyle(context).blockSpacing!,
      ),
      child: column,
    );
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }
}

class _HeadingBuilder extends MarkdownElementBuilder {
  _HeadingBuilder(this.keyFor, this.buildHeading);
  final GlobalKey Function() keyFor;
  final Widget Function(md.Element) buildHeading;
  @override
  bool isBlockElement() => true;
  @override
  Widget visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) => _anchoredHeading(keyFor(), buildHeading(element));
}

Widget _anchoredHeading(GlobalKey key, Widget child) => Padding(
  key: key,
  padding: const EdgeInsets.only(top: 12, bottom: 8),
  child: Semantics(header: true, child: child),
);

// Advertise a text baseline without moving or shrinking the 44px hit target.
class _CheckboxBaseline extends SingleChildRenderObjectWidget {
  const _CheckboxBaseline({required this.baseline, required super.child});
  final double baseline;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderCheckboxBaseline(baseline);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderCheckboxBaseline renderObject,
  ) {
    renderObject.baseline = baseline;
  }
}

class _RenderCheckboxBaseline extends RenderProxyBox {
  _RenderCheckboxBaseline(this._baseline);
  double _baseline;
  set baseline(double value) {
    if (_baseline == value) return;
    _baseline = value;
    markNeedsLayout();
  }

  @override
  double computeDistanceToActualBaseline(TextBaseline baseline) => _baseline;

  @override
  double computeDryBaseline(
    BoxConstraints constraints,
    TextBaseline baseline,
  ) => _baseline;
}
