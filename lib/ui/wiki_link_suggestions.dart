import 'dart:async';
import 'dart:isolate';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../data/markdown_document.dart';
import '../data/markdown_library.dart';
import '../data/notebook.dart';

Future<List<MarkdownHeading>> _headings(String source) =>
    Isolate.run(() => markdownHeadingTargets(source));

Future<bool> _allowsCompletion(String source, int start, int end) =>
    Isolate.run(() {
      var marker = 'noter-completion:target';
      while (source.contains(marker)) {
        marker += 'x';
      }
      final marked = source.replaceRange(start, end, '[candidate](<$marker>)');
      return markdownLinks(marked).any((link) => link.href == marker);
    });

class WikiLinkSuggestions extends StatefulWidget {
  const WikiLinkSuggestions({
    super.key,
    required this.controller,
    required this.note,
    required this.notes,
    required this.repository,
    this.focusNode,
    this.onCreateNote,
    this.child,
  });
  final TextEditingController controller;
  final Notebook note;
  final List<Notebook> notes;
  final NotebookRepository repository;
  final FocusNode? focusNode;
  final Future<Notebook> Function(String title)? onCreateNote;
  final Widget? child;
  @override
  State<WikiLinkSuggestions> createState() => WikiLinkSuggestionsState();
}

class WikiLinkSuggestionsState extends State<WikiLinkSuggestions> {
  Timer? _debounce;
  final _field = GlobalKey();
  final _surface = GlobalKey();
  final _scroll = ScrollController();
  Rect? _caret;
  bool _anchorScheduled = false;
  double _rowHeight = 56;
  int _generation = 0, _selected = 0, _start = 0, _end = 0, _caretOffset = 0;
  bool _creating = false;
  String? _active, _error;
  List<({String label, String? href, String detail})> _options = [];
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
    widget.focusNode?.addListener(_changed);
    _changed();
  }

  @override
  void didUpdateWidget(WikiLinkSuggestions oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      oldWidget.focusNode?.removeListener(_changed);
      widget.focusNode?.addListener(_changed);
    }
    if (oldWidget.note.id != widget.note.id ||
        oldWidget.notes != widget.notes) {
      _active = null;
      _changed();
    }
  }

  @override
  void dispose() {
    _generation++;
    _debounce?.cancel();
    widget.controller.removeListener(_changed);
    widget.focusNode?.removeListener(_changed);
    _scroll.dispose();
    super.dispose();
  }

  void _changed() {
    final value = widget.controller.value;
    if (widget.focusNode?.hasFocus == false ||
        !value.selection.isValid ||
        !value.selection.isCollapsed) {
      _hide();
      return;
    }
    final caret = value.selection.extentOffset;
    if (caret > value.text.length) {
      _hide();
      return;
    }
    final end = caret >= 2 && value.text.substring(caret - 2, caret) == ']]'
        ? caret - 2
        : caret;
    final start = value.text.lastIndexOf('[[', end);
    if (start < 0 ||
        start + 2 > end ||
        value.text.substring(start + 2, end).contains(RegExp(r'[\]\n]'))) {
      _hide();
      return;
    }
    final query = value.text.substring(start + 2, end);
    final unchanged = _active == query && _start == start && _end == end;
    _start = start;
    _end = end;
    _caretOffset = caret;
    if (unchanged) {
      _updateCaret();
      return;
    }
    if (mounted) {
      setState(() {
        _options = [];
        _error = null;
        _selected = 0;
      });
    }
    _active = query;
    _debounce?.cancel();
    final generation = ++_generation;
    _debounce = Timer(
      const Duration(milliseconds: 160),
      () => _find(query, generation),
    );
  }

  void _hide() {
    _debounce?.cancel();
    _active = null;
    _generation++;
    if ((_options.isNotEmpty || _error != null) && mounted) {
      setState(() {
        _options = [];
        _error = null;
      });
    }
  }

  Future<void> _find(String query, int generation) async {
    final options = <({String label, String? href, String detail})>[];
    try {
      final source = widget.controller.text;
      final end = source.startsWith(']]', _end) ? _end + 2 : _end;
      final allowed = await _allowsCompletion(source, _start, end);
      if (!mounted || generation != _generation) return;
      if (!allowed) {
        setState(() {
          _options = [];
          _error = null;
        });
        return;
      }
      final normalized = query.trim().toLowerCase();
      final fileMatches = widget.notes
          .where((note) => note.title.toLowerCase().contains(normalized))
          .toList();
      final separator = query.lastIndexOf('#');
      if (separator == 0 || (separator > 0 && fileMatches.isEmpty)) {
        final title = query.substring(0, separator).trim().toLowerCase();
        final needle = query.substring(separator + 1).toLowerCase();
        final matches =
            widget.notes
                .where(
                  (note) =>
                      note.isMarkdown &&
                      note.title.toLowerCase().contains(title),
                )
                .toList()
              ..sort((a, b) {
                final exactA = a.title.toLowerCase() == title;
                final exactB = b.title.toLowerCase() == title;
                return exactA == exactB ? 0 : (exactA ? -1 : 1);
              });
        final notes = title.isEmpty ? [widget.note] : matches.take(8);
        for (final note in notes) {
          if (!mounted || generation != _generation) return;
          final source = note.id == widget.note.id
              ? widget.controller.text
              : (await decodeMarkdownAsync(
                  await widget.repository.load(note.id),
                )).source;
          for (final heading in await _headings(source)) {
            if (!heading.title.toLowerCase().contains(needle)) continue;
            options.add((
              label: heading.title,
              href: Uri.parse(
                note.id == widget.note.id
                    ? ''
                    : MarkdownLibrary.linkTo(widget.note, note),
              ).replace(fragment: heading.slug).toString(),
              detail: '${note.title} · H${heading.level} · #${heading.slug}',
            ));
            if (options.length >= 8) break;
          }
          if (options.length >= 8) break;
        }
      } else {
        for (final note in fileMatches.take(8)) {
          options.add((
            label: note.title,
            href: MarkdownLibrary.linkTo(widget.note, note),
            detail: note.documentPath,
          ));
        }
        final title = query.trim();
        if (widget.onCreateNote != null &&
            title.isNotEmpty &&
            title.characters.length <= 120 &&
            separator < 0 &&
            !RegExp(r'[\x00-\x1f\x7f]').hasMatch(title) &&
            !fileMatches.any(
              (note) => note.title.toLowerCase() == normalized,
            )) {
          options.add((label: title, href: null, detail: 'New Markdown note'));
        }
      }
      if (mounted && generation == _generation) {
        setState(() {
          _options = options;
          _selected = 0;
          _error = null;
        });
        _updateCaret();
      }
    } catch (error) {
      if (mounted && generation == _generation) {
        setState(() {
          _options = [];
          _error = 'Could not load link suggestions: $error';
        });
        _updateCaret();
      }
    }
  }

  bool handleKey(KeyEvent event) {
    if (_options.isEmpty ||
        (event is! KeyDownEvent && event is! KeyRepeatEvent)) {
      return false;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      _hide();
      return true;
    }
    if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowUp) {
      setState(
        () => _selected =
            (_selected + (key == LogicalKeyboardKey.arrowDown ? 1 : -1)) %
            _options.length,
      );
      _revealSelection();
      return true;
    }
    if (event is KeyDownEvent &&
        (key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter ||
            key == LogicalKeyboardKey.tab)) {
      unawaited(_insert(_selected));
      return true;
    }
    return false;
  }

  Future<void> _insert(int index, {int? generation}) async {
    if (!mounted ||
        _creating ||
        (generation != null && generation != _generation) ||
        index < 0 ||
        index >= _options.length) {
      return;
    }
    final value = widget.controller.value;
    final text = value.text;
    if (_active == null ||
        !value.selection.isCollapsed ||
        value.selection.extentOffset != _caretOffset ||
        _start < 0 ||
        _end > text.length ||
        text.substring(_start, _end) != '[[$_active') {
      _hide();
      return;
    }
    final option = _options[index];
    final from = _start;
    final end = text.substring(_end).startsWith(']]') ? _end + 2 : _end;
    var href = option.href;
    if (href == null) {
      final source = widget.note;
      _creating = true;
      try {
        final note = await widget.onCreateNote!(option.label);
        if (!mounted ||
            widget.note.id != source.id ||
            widget.controller.text != text) {
          return;
        }
        href = MarkdownLibrary.linkTo(source, note);
      } catch (error) {
        if (mounted && widget.note.id == source.id) {
          setState(() => _error = 'Could not create the note: $error');
          _updateCaret();
        }
        return;
      } finally {
        _creating = false;
      }
    }
    final replacement = '[${markdownLabel(option.label)}](<$href>)';
    _active = null;
    widget.controller.value = TextEditingValue(
      text: text.replaceRange(from, end, replacement),
      selection: TextSelection.collapsed(offset: from + replacement.length),
    );
    _hide();
  }

  void _revealSelection() {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    final top = _selected * _rowHeight;
    final bottom = top + _rowHeight;
    if (top < position.pixels) {
      _scroll.jumpTo(top);
    } else if (bottom > position.pixels + position.viewportDimension) {
      _scroll.jumpTo(
        (bottom - position.viewportDimension).clamp(
          0,
          position.maxScrollExtent,
        ),
      );
    }
  }

  void _updateCaret() {
    if (widget.child == null ||
        _anchorScheduled ||
        (_options.isEmpty && _error == null)) {
      return;
    }
    _anchorScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _anchorScheduled = false;
      if (!mounted) return;
      final surface = _surface.currentContext?.findRenderObject();
      final root = _field.currentContext;
      if (root == null || surface is! RenderBox || !surface.hasSize) return;
      EditableTextState? editable;
      void findField(Element element) {
        if (element is StatefulElement && element.state is EditableTextState) {
          editable = element.state as EditableTextState;
        } else if (editable == null) {
          element.visitChildElements(findField);
        }
      }

      root.visitChildElements(findField);
      final renderer = editable?.renderEditable;
      if (renderer == null || !renderer.hasSize) return;
      final selection = widget.controller.selection;
      if (!selection.isValid) return;
      final local = renderer.getLocalRectForCaret(selection.extent);
      final topLeft = surface.globalToLocal(
        renderer.localToGlobal(local.topLeft),
      );
      final rect = topLeft & local.size;
      final visible = rect.bottom >= 0 && rect.top <= surface.size.height;
      final next = visible ? rect : null;
      if (next != _caret) setState(() => _caret = next);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) {
    final field = widget.child;
    if (field == null) return _suggestions(context);
    _updateCaret();
    return LayoutBuilder(
      builder: (context, constraints) {
        final caret = _caret;
        const popupHeight = 190.0;
        final width = constraints.maxWidth.clamp(0.0, 360.0);
        final below = caret == null
            ? 0.0
            : constraints.maxHeight - caret.bottom;
        final above = caret != null && below < popupHeight && caret.top > below;
        return Stack(
          key: _surface,
          fit: StackFit.expand,
          children: [
            NotificationListener<ScrollNotification>(
              onNotification: (_) {
                _updateCaret();
                return false;
              },
              child: KeyedSubtree(key: _field, child: field),
            ),
            if (caret != null && (_options.isNotEmpty || _error != null))
              Positioned(
                left: caret.left.clamp(0, constraints.maxWidth - width),
                top: above ? null : caret.bottom,
                bottom: above ? constraints.maxHeight - caret.top : null,
                width: width,
                child: Focus(
                  canRequestFocus: false,
                  descendantsAreFocusable: false,
                  child: _suggestions(
                    context,
                    maxHeight: (above ? caret.top : below).clamp(
                      0.0,
                      popupHeight,
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _suggestions(BuildContext context, {double maxHeight = 190}) {
    if (_error != null) {
      return Material(elevation: 2, child: Text(_error!, maxLines: 2));
    }
    if (_options.isEmpty) return const SizedBox.shrink();
    _rowHeight = (MediaQuery.textScalerOf(context).scale(14) * 2 + 24).clamp(
      56.0,
      120.0,
    );
    final generation = _generation;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: Material(
        elevation: 2,
        child: ListView.builder(
          controller: _scroll,
          primary: false,
          itemExtent: _rowHeight,
          shrinkWrap: true,
          itemCount: _options.length,
          itemBuilder: (context, index) => ListTile(
            dense: true,
            selected: index == _selected,
            title: Text(
              _options[index].href == null
                  ? 'Create note: ${_options[index].label}'
                  : _options[index].label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              _options[index].detail,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            onTap: () => unawaited(_insert(index, generation: generation)),
          ),
        ),
      ),
    );
  }
}
