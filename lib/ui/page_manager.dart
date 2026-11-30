import 'dart:async';
import 'package:flutter/material.dart';
import 'package:pdf_document/pdf_document.dart';
import '../data/document_session.dart';
import '../data/notebook.dart';
import '../data/ink.dart';
import '../data/keyboard_shortcuts.dart';
import '../data/ink_pdf_controller.dart';
import '../editor/operations.dart';
import 'template_library.dart';
import 'ink_layer.dart';
import 'busy_progress.dart';

class PageManager extends StatefulWidget {
  const PageManager({
    super.key,
    required this.session,
    required this.currentPage,
    required this.onPage,
    required this.onCopyTo,
    this.shortcuts,
    this.onSavePageTemplate,
    this.onSaveNotebookTemplate,
    this.canToggleThumbnails = false,
  });
  final DocumentSession session;
  final int currentPage;
  final ValueChanged<int> onPage;
  final Future<void> Function(Notebook, List<int>) onCopyTo;
  final KeyboardShortcuts? shortcuts;
  final Future<void> Function(int)? onSavePageTemplate;
  final Future<void> Function()? onSaveNotebookTemplate;
  final bool canToggleThumbnails;
  @override
  State<PageManager> createState() => _PageManagerState();
}

class _PageManagerState extends State<PageManager> {
  InkPdfController get editing => widget.session.editing;
  final Set<int> selected = {};
  final _inkCache = InkPathCache();
  int? _pageRevision;
  Map<String, int> _pageIndices = {};
  bool busy = false;
  @override
  void initState() {
    super.initState();
    selected.add(widget.currentPage);
    _indexPages();
    editing.addListener(_changed);
  }

  void _indexPages() {
    if (_pageRevision == editing.revisionId) return;
    _pageRevision = editing.revisionId;
    final document = editing.document;
    _pageIndices = {
      for (var i = 0; i < document.pageCount; i++) inkPageId(document, i): i,
    };
  }

  void _changed() {
    if (mounted) {
      setState(() {
        _indexPages();
        selected.removeWhere((i) => i >= editing.document.pageCount);
      });
    }
  }

  @override
  void dispose() {
    _inkCache.clear();
    editing.removeListener(_changed);
    super.dispose();
  }

  Future<void> run(FutureOr<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      editing.finishInk();
      await action();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$e')));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  List<int> get pages => selected.toList()..sort();
  void _move(bool up) {
    final order = List<int>.generate(editing.document.pageCount, (i) => i);
    if (up) {
      for (var i = 1; i < order.length; i++) {
        if (selected.contains(order[i]) && !selected.contains(order[i - 1])) {
          final t = order[i];
          order[i] = order[i - 1];
          order[i - 1] = t;
        }
      }
    } else {
      for (var i = order.length - 2; i >= 0; i--) {
        if (selected.contains(order[i]) && !selected.contains(order[i + 1])) {
          final t = order[i];
          order[i] = order[i + 1];
          order[i + 1] = t;
        }
      }
    }
    if (order.indexed.every((item) => item.$1 == item.$2)) return;
    final updated = [
      for (var i = 0; i < order.length; i++)
        if (selected.contains(order[i])) i,
    ];
    editing.apply((e) => e.reorderPages(order));
    setState(
      () => selected
        ..clear()
        ..addAll(updated),
    );
  }

  Future<void> _delete() async {
    final answer = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Delete pages?'),
        content: Text(
          '${selected.length} selected ${selected.length == 1 ? 'page' : 'pages'} will be removed. You can undo this in the editor.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (answer == true && mounted) {
      editing.removePages(pages);
      setState(selected.clear);
    }
  }

  Future<void> _copyTo() async {
    final targets = (await widget.session.repository.list())
        .where((n) => n.isPdf)
        .toList();
    if (!mounted) return;
    final note = await showDialog<Notebook>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Copy to another note'),
        children: [
          for (final n in targets.where((n) => n.id != widget.session.note.id))
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, n),
              child: Text(n.title),
            ),
          if (targets.length < 2)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Text('Create another note first.'),
            ),
        ],
      ),
    );
    if (note != null && mounted) {
      await widget.onCopyTo(note, pages);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Pages copied.')));
      }
    }
  }

  Future<void> _insertTemplate() async {
    final entry = await pickTemplate(
      context,
      widget.session.repository.templates,
    );
    if (entry == null || !mounted) return;
    final template = await widget.session.repository.templates
        .instantiateEditable(entry.id);
    if (!mounted) return;
    final at = selected.isEmpty ? editing.document.pageCount : pages.last + 1;
    editing.insertEditablePages(template, at: at);
    setState(
      () => selected
        ..clear()
        ..addAll(List.generate(entry.pageCount, (i) => at + i)),
    );
  }

  @override
  Widget build(BuildContext context) => Dialog(
    child: SizedBox(
      width: 720,
      height: MediaQuery.sizeOf(context).height * .85,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 16),
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    'Manage pages',
                    style: TextStyle(fontWeight: FontWeight.w500, fontSize: 16),
                  ),
                ),
                if (widget.canToggleThumbnails)
                  IconButton(
                    tooltip: 'Toggle page thumbnails',
                    icon: const Icon(Icons.view_sidebar_outlined),
                    onPressed: busy ? null : () => Navigator.pop(context, true),
                  ),
                IconButton(
                  tooltip: 'Close',
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Wrap(
              spacing: 4,
              children: [
                TextButton(
                  onPressed: () => setState(() {
                    if (selected.length == editing.document.pageCount) {
                      selected.clear();
                    } else {
                      selected.addAll(
                        List.generate(editing.document.pageCount, (i) => i),
                      );
                    }
                  }),
                  child: const Text('Select all'),
                ),
                IconButton(
                  tooltip:
                      widget.shortcuts?.tooltip('Undo', AppShortcut.undo) ??
                      'Undo',
                  icon: const Icon(Icons.undo),
                  onPressed: busy || !editing.canUndo ? null : editing.undo,
                ),
                IconButton(
                  tooltip:
                      widget.shortcuts?.tooltip('Redo', AppShortcut.redo) ??
                      'Redo',
                  icon: const Icon(Icons.redo),
                  onPressed: busy || !editing.canRedo ? null : editing.redo,
                ),
                IconButton(
                  tooltip: 'Add blank page',
                  icon: const Icon(Icons.note_add_outlined),
                  onPressed: busy
                      ? null
                      : () => run(() {
                          final at = selected.isEmpty
                              ? editing.document.pageCount
                              : pages.last + 1;
                          editing.addBlankPage(at: at);
                          setState(
                            () => selected
                              ..clear()
                              ..add(at),
                          );
                        }),
                ),
                if (widget.onSavePageTemplate != null ||
                    widget.onSaveNotebookTemplate != null)
                  PopupMenuButton<bool>(
                    tooltip: 'Save template',
                    enabled: !busy,
                    onSelected: (onePage) => run(() async {
                      if (onePage && selected.length == 1) {
                        await widget.onSavePageTemplate?.call(selected.single);
                      } else if (!onePage) {
                        await widget.onSaveNotebookTemplate?.call();
                      }
                    }),
                    itemBuilder: (_) => [
                      if (widget.onSavePageTemplate != null)
                        PopupMenuItem(
                          value: true,
                          enabled: selected.length == 1,
                          child: const Text('Save selected page as template'),
                        ),
                      if (widget.onSaveNotebookTemplate != null)
                        const PopupMenuItem(
                          value: false,
                          child: Text('Save note as template'),
                        ),
                    ],
                  ),
                IconButton(
                  tooltip: 'Move selection up',
                  onPressed: busy || selected.isEmpty
                      ? null
                      : () => run(() => _move(true)),
                  icon: const Icon(Icons.arrow_upward),
                ),
                IconButton(
                  tooltip: 'Move selection down',
                  onPressed: busy || selected.isEmpty
                      ? null
                      : () => run(() => _move(false)),
                  icon: const Icon(Icons.arrow_downward),
                ),
                IconButton(
                  tooltip: 'Duplicate pages',
                  onPressed: busy || selected.isEmpty
                      ? null
                      : () => run(() async {
                          final count = selected.length;
                          final at = pages.last + 1;
                          await duplicateNotebookPages(editing, pages);
                          selected
                            ..clear()
                            ..addAll(List.generate(count, (i) => at + i));
                        }),
                  icon: const Icon(Icons.copy_all),
                ),
                IconButton(
                  tooltip: 'Copy pages',
                  onPressed: busy || selected.isEmpty
                      ? null
                      : () => run(() async {
                          await editing.copyEditablePages(pages);
                        }),
                  icon: const Icon(Icons.copy),
                ),
                IconButton(
                  tooltip: 'Paste pages',
                  onPressed: busy || !editing.hasPageClipboard
                      ? null
                      : () => run(() {
                          pasteNotebookPages(
                            editing,
                            at: selected.isEmpty ? null : pages.last + 1,
                          );
                          selected
                            ..clear()
                            ..addAll(editing.selectedPages);
                        }),
                  icon: const Icon(Icons.paste),
                ),
                IconButton(
                  tooltip: 'Copy to another note',
                  onPressed: busy || selected.isEmpty
                      ? null
                      : () => run(_copyTo),
                  icon: const Icon(Icons.drive_file_move_outline),
                ),
                IconButton(
                  tooltip: 'Insert from template',
                  onPressed: busy ? null : () => run(_insertTemplate),
                  icon: const Icon(Icons.dashboard_customize_outlined),
                ),
                IconButton(
                  tooltip: 'Delete pages',
                  onPressed:
                      busy ||
                          selected.isEmpty ||
                          selected.length >= editing.document.pageCount
                      ? null
                      : () => run(_delete),
                  icon: const Icon(Icons.delete_outline),
                ),
              ],
            ),
          ),
          BusyProgress(busy: busy),
          Expanded(
            child: GridView.builder(
              padding: const EdgeInsets.all(12),
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 170,
                mainAxisExtent: 176,
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
              ),
              itemCount: editing.document.pageCount,
              findChildIndexCallback: (key) =>
                  key is ValueKey<String> ? _pageIndices[key.value] : null,
              itemBuilder: (context, index) {
                final page = editing.document.page(index);
                final rotated = page.rotation % 180 != 0;
                final width = rotated
                    ? page.cropBox.height
                    : page.cropBox.width;
                final height = rotated
                    ? page.cropBox.width
                    : page.cropBox.height;
                final ratio = width > 0 && height > 0 ? width / height : .75;
                final key = inkPageId(editing.document, index);
                final label = 'Page ${index + 1}';
                return DragTarget<int>(
                  key: ValueKey(key),
                  onWillAcceptWithDetails: (details) =>
                      !busy && details.data != index,
                  onAcceptWithDetails: (details) => run(() {
                    editing.clearPageSelection();
                    editing.movePage(details.data, index);
                    setState(
                      () => selected
                        ..clear()
                        ..add(index),
                    );
                  }),
                  builder: (context, hovering, _) => Material(
                    color: hovering.isNotEmpty || selected.contains(index)
                        ? Theme.of(context).colorScheme.primaryContainer
                        : Theme.of(context).colorScheme.surfaceContainer,
                    borderRadius: BorderRadius.circular(8),
                    child: Column(
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Checkbox(
                              semanticLabel: 'Select $label',
                              value: selected.contains(index),
                              onChanged: busy
                                  ? null
                                  : (value) => setState(() {
                                      if (value == true) {
                                        selected.add(index);
                                      } else {
                                        selected.remove(index);
                                      }
                                    }),
                            ),
                            Draggable<int>(
                              data: index,
                              maxSimultaneousDrags: busy ? 0 : 1,
                              feedback: Material(
                                elevation: 4,
                                child: Padding(
                                  padding: const EdgeInsets.all(12),
                                  child: Text(label),
                                ),
                              ),
                              child: Tooltip(
                                message: 'Move $label',
                                child: const Padding(
                                  padding: EdgeInsets.all(10),
                                  child: Icon(Icons.drag_handle),
                                ),
                              ),
                            ),
                          ],
                        ),
                        Expanded(
                          child: InkWell(
                            onTap: busy
                                ? null
                                : () {
                                    widget.onPage(index);
                                    Navigator.pop(context);
                                  },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                              ),
                              child: Center(
                                child: AspectRatio(
                                  aspectRatio: ratio,
                                  child: InkPagePreview(
                                    page: page,
                                    pageId: key,
                                    controller: widget.session.ink,
                                    cache: _inkCache,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: busy
                              ? null
                              : () {
                                  widget.onPage(index);
                                  Navigator.pop(context);
                                },
                          child: Text(label),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    ),
  );
}
