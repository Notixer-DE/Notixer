import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:dart_pdf_editor/dart_pdf_editor.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:pdf_document/pdf_document.dart' as pdf;
import '../data/notebook.dart';
import '../data/markdown_document.dart';
import 'notebook_cover.dart';
import 'pdf_thumbnail.dart';

Future<Uint8List?> _extractFirstPage(Uint8List bytes) => Isolate.run(() {
  final document = pdf.PdfDocument.open(bytes);
  final page = document.extractPages([0]);
  return page.length <= 2 * 1024 * 1024 ? page : null;
});

class _PreviewRequest<T> {
  _PreviewRequest(bool Function() wanted) : waiters = [wanted];
  final List<bool Function()> waiters;
  late Future<T?> future;
  bool complete = false;
  bool get wanted => waiters.any((check) => check());
}

class _PreviewQueue<T> {
  _PreviewQueue(this.capacity);
  final int capacity;
  final entries = <String, _PreviewRequest<T>>{};
  Future<void> tail = Future.value();
}

/// Each preview type has bounded work and an independent cache by revision.
class NotebookPreviewCache {
  NotebookPreviewCache(this.repository);
  final NotebookRepository repository;
  final _pdf = _PreviewQueue<PdfDocument>(24);
  final _markdown = _PreviewQueue<(String, int, int)>(64);
  final _gridImages = <String, ui.Image>{};
  final _gridRequests = <String, _PreviewRequest<ui.Image>>{};
  Future<void> _gridTail = Future.value();
  static const _gridImageBudget = 12 * 1024 * 1024;
  static const _gridImageLimit = 64;
  int _gridImageBytes = 0;
  bool _disposed = false;

  String _key(Notebook note) =>
      '${note.id}:${note.modified.microsecondsSinceEpoch}';

  Future<Uint8List?> _firstPage(Notebook note, bool Function() wanted) async {
    final bytes = repository is LocalNotebookRepository
        ? await (repository as LocalNotebookRepository).loadPdf(note.id)
        : await repository.load(note.id);
    if (!wanted() || bytes.length > 32 * 1024 * 1024) return null;
    return _extractFirstPage(bytes);
  }

  Future<PdfDocument?> load(Notebook note, bool Function() wanted) {
    if (!note.isPdf) return Future.value(null);
    return _load(note, wanted, _pdf, (wanted) async {
      final page = await _firstPage(note, wanted);
      return page == null || !wanted() ? null : PdfDocument.open(page);
    });
  }

  /// The cache and each displayed card hold separate image handles.
  ui.Image? cachedGridImage(Notebook note) {
    final key = _key(note);
    final image = _gridImages.remove(key);
    if (image == null) return null;
    _gridImages[key] = image;
    return image.clone();
  }

  Future<ui.Image?> loadGridImage(Notebook note, bool Function() wanted) {
    if (_disposed || !note.isPdf || !wanted()) return Future.value(null);
    final key = _key(note);
    final cached = cachedGridImage(note);
    if (cached != null) return Future.value(cached);
    final existing = _gridRequests[key];
    final request = existing ?? _PreviewRequest<ui.Image>(wanted);
    if (existing != null) {
      request.waiters.add(wanted);
    } else {
      bool stillWanted() => !_disposed && request.wanted;
      request.future = _gridTail.then((_) async {
        try {
          if (!stillWanted()) return null;
          final bytes = await _firstPage(note, stillWanted);
          if (bytes == null || !stillWanted()) return null;
          final image = await _renderGridImage(bytes, stillWanted);
          if (image == null) return null;
          if (_disposed) {
            image.dispose();
            return null;
          }
          _gridImages[key] = image;
          _gridImageBytes += _imageBytes(image);
          while (_gridImages.length > _gridImageLimit ||
              _gridImageBytes > _gridImageBudget) {
            final oldest = _gridImages.remove(_gridImages.keys.first)!;
            _gridImageBytes -= _imageBytes(oldest);
            oldest.dispose();
          }
          return image;
        } catch (_) {
          // Unreadable PDFs keep their ordinary cover.
          return null;
        } finally {
          _gridRequests.remove(key);
          request.waiters.clear();
        }
      });
      _gridRequests[key] = request;
      _gridTail = request.future.then<void>((_) {});
    }
    return request.future.then(
      (image) => image != null && wanted() ? cachedGridImage(note) : null,
    );
  }

  static int _imageBytes(ui.Image image) => 4 * image.width * image.height;

  static Future<ui.Image?> _renderGridImage(
    Uint8List bytes,
    bool Function() wanted,
  ) async {
    final page = PdfDocument.open(bytes).page(0);
    final size = PdfPageRenderer.pageSize(page);
    if (!size.isFinite || size.isEmpty) return null;
    // At thumbnail scale, avoid the editor's progressive and detail renders.
    final ratio = 448 / size.longestSide;
    final worker = PdfRenderWorker.start(bytes);
    try {
      final commands = await worker.record(0, imagePixelRatio: ratio);
      if (!wanted()) return null;
      final picture = commands == null
          ? await PdfPageRenderer.renderPictureRecordedWithPlan(
              page,
              const PdfPageRenderPlan(),
              maxImagePixelRatio: ratio,
            )
          : await PdfPageRenderer.pictureFromCommands(
              page,
              commands,
              maxImagePixelRatio: ratio,
            );
      try {
        if (!wanted()) return null;
        return await PdfPageRenderer.rasterizeViaLayer(picture, size, ratio);
      } finally {
        picture.dispose();
      }
    } finally {
      worker.dispose();
    }
  }

  Future<(String, int, int)?> loadMarkdown(
    Notebook note,
    bool Function() wanted,
  ) => _load(note, wanted, _markdown, (wanted) async {
    final bytes = await repository.load(note.id);
    if (!wanted()) return null;
    return _summarizeMarkdown(bytes);
  });

  Future<T?> _load<T>(
    Notebook note,
    bool Function() wanted,
    _PreviewQueue<T> queue,
    Future<T?> Function(bool Function()) read,
  ) {
    if (_disposed) return Future.value(null);
    final entries = queue.entries;
    final key = _key(note);
    final existing = entries.remove(key);
    if (existing != null) {
      entries[key] = existing;
      if (!existing.complete) existing.waiters.add(wanted);
      return existing.future;
    }
    final request = _PreviewRequest<T>(wanted);
    bool stillWanted() => !_disposed && request.wanted;
    final result = queue.tail.then((_) async {
      var failed = false;
      try {
        if (!stillWanted()) return null;
        return await read(stillWanted);
      } catch (_) {
        // A failed read can be retried when the preview is next requested.
        failed = true;
        return null;
      } finally {
        request.complete = true;
        if ((failed || !stillWanted()) && identical(entries[key], request)) {
          entries.remove(key);
        }
        request.waiters.clear();
      }
    });
    request.future = result;
    queue.tail = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    entries[key] = request;
    while (entries.length > queue.capacity) {
      entries.remove(entries.keys.first);
    }
    return result;
  }

  void dispose() {
    _disposed = true;
    _pdf.entries.clear();
    _markdown.entries.clear();
    for (final image in _gridImages.values) {
      image.dispose();
    }
    _gridImages.clear();
    _gridImageBytes = 0;
  }
}

class NotebookPreview extends StatefulWidget {
  const NotebookPreview({
    super.key,
    required this.note,
    required this.cache,
    this.height = 136,
  });
  final Notebook note;
  final NotebookPreviewCache cache;
  final double height;
  @override
  State<NotebookPreview> createState() => _NotebookPreviewState();
}

class _NotebookPreviewState extends State<NotebookPreview> {
  late Future<PdfDocument?> _page = _load();
  Future<PdfDocument?> _load() => widget.cache.load(widget.note, () => mounted);

  @override
  void didUpdateWidget(covariant NotebookPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.note.id != widget.note.id ||
        oldWidget.note.modified != widget.note.modified ||
        oldWidget.cache != widget.cache) {
      _page = _load();
    }
  }

  @override
  Widget build(BuildContext context) => widget.note.isMedia
      ? NotebookCover(paper: widget.note.paper, height: widget.height)
      : widget.note.isMarkdown
      ? _MarkdownPreview(
          key: ValueKey('${widget.note.id}:${widget.note.modified}'),
          note: widget.note,
          cache: widget.cache,
          height: widget.height,
        )
      : FutureBuilder(
          future: _page,
          builder: (context, snapshot) {
            if (snapshot.data == null) {
              return NotebookCover(
                paper: widget.note.paper,
                height: widget.height,
              );
            }
            final page = snapshot.data!.page(0);
            final box = page.cropBox;
            if (!box.width.isFinite ||
                !box.height.isFinite ||
                box.width <= 0 ||
                box.height <= 0) {
              return NotebookCover(
                paper: widget.note.paper,
                height: widget.height,
              );
            }
            return _PdfPreviewFrame(
              paper: widget.note.paper,
              height: widget.height,
              child: AspectRatio(
                aspectRatio: page.rotation % 180 == 0
                    ? box.width / box.height
                    : box.height / box.width,
                child: IgnorePointer(child: PdfThumbnail(page: page)),
              ),
            );
          },
        );
}

/// A library tile only needs a static first page. Uncached tiles keep their
/// cover during scrolling and request a bitmap once visible at rest.
class NotebookGridPdfPreview extends StatefulWidget {
  const NotebookGridPdfPreview({
    super.key,
    required this.note,
    required this.cache,
    required this.height,
    required this.active,
    required this.ready,
  });

  final Notebook note;
  final NotebookPreviewCache cache;
  final double height;
  final bool active;
  final ValueListenable<bool> ready;

  @override
  State<NotebookGridPdfPreview> createState() => _NotebookGridPdfPreviewState();
}

class _NotebookGridPdfPreviewState extends State<NotebookGridPdfPreview> {
  ScrollableState? _scrollable;
  late ui.Image? _image = widget.cache.cachedGridImage(widget.note);
  bool _scheduled = false, _loading = false, _checkAgain = false;
  bool _attached = true, _routeCurrent = true;
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    widget.ready.addListener(_schedule);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scrollable = Scrollable.maybeOf(context);
    _routeCurrent = ModalRoute.isCurrentOf(context) ?? true;
    MediaQuery.sizeOf(context);
    _schedule();
  }

  @override
  void didUpdateWidget(NotebookGridPdfPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ready != widget.ready) {
      oldWidget.ready.removeListener(_schedule);
      widget.ready.addListener(_schedule);
    }
    if (oldWidget.note.id != widget.note.id ||
        oldWidget.note.modified != widget.note.modified ||
        oldWidget.cache != widget.cache) {
      _revision++;
      _image?.dispose();
      _image = widget.cache.cachedGridImage(widget.note);
      _loading = false;
      _checkAgain = false;
    }
    _schedule();
  }

  @override
  void activate() {
    super.activate();
    _attached = true;
    _schedule();
  }

  @override
  void deactivate() {
    _attached = false;
    super.deactivate();
  }

  bool get _idle =>
      mounted &&
      _attached &&
      widget.active &&
      _routeCurrent &&
      widget.ready.value &&
      !(_scrollable?.position.isScrollingNotifier.value ?? false);

  void _schedule() {
    if (!_idle || _image != null || _scheduled) return;
    if (_loading) {
      _checkAgain = true;
      return;
    }
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (_idle &&
          _image == null &&
          pdfThumbnailOnScreen(context, _scrollable)) {
        unawaited(_load());
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _load() async {
    final revision = _revision;
    _loading = true;
    final image = await widget.cache.loadGridImage(
      widget.note,
      () =>
          _idle &&
          revision == _revision &&
          pdfThumbnailOnScreen(context, _scrollable),
    );
    if (!mounted || revision != _revision) {
      image?.dispose();
      return;
    }
    _loading = false;
    if (image != null) {
      setState(() => _image = image);
    }
    if (_checkAgain) {
      _checkAgain = false;
      _schedule();
    }
  }

  @override
  void dispose() {
    widget.ready.removeListener(_schedule);
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _image == null
      ? NotebookCover(paper: widget.note.paper, height: widget.height)
      : _PdfPreviewFrame(
          paper: widget.note.paper,
          height: widget.height,
          child: RawImage(
            image: _image,
            fit: BoxFit.contain,
            filterQuality: FilterQuality.low,
          ),
        );
}

class _PdfPreviewFrame extends StatelessWidget {
  const _PdfPreviewFrame({
    required this.paper,
    required this.height,
    required this.child,
  });

  final String paper;
  final double height;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      label: 'First-page preview',
      child: ExcludeSemantics(
        child: Container(
          height: height,
          color: theme.colorScheme.surfaceContainerHighest,
          padding: const EdgeInsets.fromLTRB(28, 12, 28, 0),
          child: Stack(
            children: [
              Center(child: child),
              Align(
                alignment: Alignment.topLeft,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surface,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    child: Text(
                      NotebookCover(paper: paper).label,
                      style: theme.textTheme.labelSmall,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Future<(String, int, int)> _summarizeMarkdown(Uint8List bytes) =>
    Isolate.run(() {
      final source = MarkdownDocument.decode(bytes).source;
      final offsets = markdownTaskOffsets(source);
      final text = parseMarkdown(source).map((n) => n.textContent).join('\n');
      return (
        text.length > 280 ? '${text.substring(0, 280)}…' : text,
        offsets.where((i) => source[i].toLowerCase() == 'x').length,
        offsets.length,
      );
    });

class _MarkdownPreview extends StatefulWidget {
  const _MarkdownPreview({
    super.key,
    required this.note,
    required this.cache,
    required this.height,
  });
  final Notebook note;
  final NotebookPreviewCache cache;
  final double height;
  @override
  State<_MarkdownPreview> createState() => _MarkdownPreviewState();
}

class _MarkdownPreviewState extends State<_MarkdownPreview> {
  late var _preview = _load();
  Future<(String, int, int)?> _load() =>
      widget.cache.loadMarkdown(widget.note, () => mounted);

  @override
  void didUpdateWidget(covariant _MarkdownPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cache != widget.cache) _preview = _load();
  }

  @override
  Widget build(BuildContext context) => Container(
    height: widget.height,
    color: Theme.of(context).colorScheme.surfaceContainerHighest,
    padding: const EdgeInsets.fromLTRB(16, 14, 42, 12),
    child: FutureBuilder(
      future: _preview,
      builder: (context, snapshot) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.note.isTodoList ? 'TO-DO LIST' : 'MARKDOWN',
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 6),
          Expanded(
            child: Text(
              snapshot.data?.$1 ??
                  (widget.note.isTodoList ? 'To-do list' : 'Markdown'),
              overflow: TextOverflow.fade,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          if (snapshot.data != null && snapshot.data!.$3 > 0)
            Text(
              '${snapshot.data!.$2} / ${snapshot.data!.$3} completed',
              style: Theme.of(context).textTheme.labelSmall,
            ),
        ],
      ),
    ),
  );
}
