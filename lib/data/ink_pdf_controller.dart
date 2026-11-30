import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';
import 'package:dart_pdf_editor/dart_pdf_editor.dart';
import 'package:pdf_document/pdf_document.dart' as pdf;
import 'ink.dart';
import 'ink_pages.dart';
import 'tapes.dart';

/// Keeps the library's shortcuts/toolbars on one chronological undo stack.
/// The library still owns PDF edits; ink edits never become PDF revisions.
class InkPdfController extends PdfEditingController {
  InkPdfController(super.bytes, {required super.preferences});
  void Function()? notebookUndo, notebookRedo;
  void Function(VoidCallback)? notebookTransaction;
  bool Function()? notebookCanUndo, notebookCanRedo;
  InkDocument Function()? inkSnapshot;
  InkController Function()? inkController;
  List<InkStroke> _copiedInk = [];
  List<pdf.PdfAnnotationSnapshot>? _copiedWith;
  List<InkStroke> get _clipboard =>
      hasSnapshotClipboard ||
          (_copiedWith != null &&
              !identical(_copiedWith, annotationClipboard.snapshots))
      ? const []
      : _copiedInk;
  bool _pdfHistory = false;
  // Match the PDF library's process-wide page clipboard by exact buffer
  // identity. Unrelated clipboard replacements cannot inherit stale ink.
  static final _pageInks = Expando<InkPages>();

  Future<InkPages> editablePages(List<int> indices) => extractInkPagesAsync(
    bytes,
    inkSnapshot?.call() ?? InkDocument(generation: newInkId()),
    indices,
  );

  void insertEditablePages(InkPages pages, {int? at}) => _transaction(() {
    final position = (at ?? document.pageCount).clamp(0, document.pageCount);
    final source = pdf.PdfDocument.open(pages.bytes);
    final ink = inkController?.call();
    if (ink == null && pages.ink.strokes.isNotEmpty) {
      throw StateError('The ink layer is not available yet.');
    }
    if (ink != null &&
        (ink.index.strokes.length + pages.ink.strokes.length >
                InkDocument.maxStrokes ||
            ink.index.strokes.fold<int>(0, (n, s) => n + s.pointCount) +
                    pages.ink.strokes.fold<int>(0, (n, s) => n + s.pointCount) >
                InkDocument.maxPoints)) {
      throw StateError('The ink layer is full. Please create a new note.');
    }
    super.insertPagesFromBytes(freshPageTapeIds(pages.bytes), at: position);
    if (ink == null) return;
    final strokes = copiedPageInk(
      pages.ink,
      source,
      List.generate(source.pageCount, (i) => i),
      document,
      at: position,
      order: ink.nextOrder,
    );
    if (strokes.isNotEmpty) ink.apply(InkEdit(add: strokes));
  });

  Future<bool> copyEditablePages(List<int> indices) async {
    finishInk();
    final pages = await editablePages(indices);
    _setPageClipboard(pages);
    return true;
  }

  void _setPageClipboard(InkPages pages) {
    final count = pdf.PdfDocument.open(pages.bytes).pageCount;
    _pageInks[pages.bytes] = pages;
    pageClipboard.setPages(pages.bytes, count);
  }

  @override
  bool copyPages(Iterable<int> indices) {
    final targets =
        indices.where((i) => i >= 0 && i < document.pageCount).toSet().toList()
          ..sort();
    if (targets.isEmpty) return false;
    _setPageClipboard(
      extractInkPages(
        bytes,
        inkSnapshot?.call() ?? InkDocument(generation: newInkId()),
        targets,
      ),
    );
    return true;
  }

  @override
  bool cutPages(Iterable<int> indices) => _transaction(() {
    final targets =
        indices.where((i) => i >= 0 && i < document.pageCount).toSet().toList()
          ..sort();
    if (targets.isEmpty || targets.length >= document.pageCount) return false;
    copyPages(targets);
    return removePages(targets);
  });

  @override
  bool pastePages({int? at}) =>
      pasteEditablePages(at: at) || super.pastePages(at: at);

  @override
  bool duplicatePages(Iterable<int> indices) {
    final targets =
        indices.where((i) => i >= 0 && i < document.pageCount).toSet().toList()
          ..sort();
    if (targets.isEmpty) return false;
    final pages = extractInkPages(
      bytes,
      inkSnapshot?.call() ?? InkDocument(generation: newInkId()),
      targets,
    );
    insertEditablePages(pages, at: targets.last + 1);
    return true;
  }

  bool pasteEditablePages({int? at}) {
    final token = pageClipboard.bytes;
    final pages = token == null ? null : _pageInks[token];
    if (pages == null) return false;
    insertEditablePages(pages, at: at);
    return true;
  }

  T _transaction<T>(T Function() action) {
    final run = notebookTransaction;
    if (run == null) return action();
    late T result;
    run(() => result = action());
    return result;
  }

  VoidCallback? _pendingEraser;

  /// The viewer commits the PDF part while it dispatches the same pointer up.
  /// If no PDF annotation was hit, commit the vector part on its own.
  void finishEraserWithPdf(VoidCallback finish) {
    _commitPendingEraser();
    _pendingEraser = finish;
    scheduleMicrotask(() {
      if (identical(_pendingEraser, finish)) _commitPendingEraser();
    });
  }

  void _commitPendingEraser() {
    final finish = _pendingEraser;
    _pendingEraser = null;
    finish?.call();
  }

  @override
  bool sliceErase(int pageIndex, List<(double, double)> path) =>
      _transaction(() {
        try {
          return super.sliceErase(pageIndex, path);
        } finally {
          _commitPendingEraser();
        }
      });

  @override
  void dispose() {
    _pendingEraser = null;
    super.dispose();
  }

  @override
  bool get canUndo =>
      _pdfHistory ? super.canUndo : (notebookCanUndo?.call() ?? super.canUndo);
  @override
  bool get canRedo =>
      _pdfHistory ? super.canRedo : (notebookCanRedo?.call() ?? super.canRedo);
  @override
  void undo() => notebookUndo == null ? super.undo() : notebookUndo!();
  @override
  void redo() => notebookRedo == null ? super.redo() : notebookRedo!();

  void undoPdf() {
    _pdfHistory = true;
    try {
      super.undo();
    } finally {
      _pdfHistory = false;
    }
  }

  void redoPdf() {
    _pdfHistory = true;
    try {
      super.redo();
    } finally {
      _pdfHistory = false;
    }
  }

  void inkChanged() => notifyListeners();

  @override
  bool get hasAnnotationClipboard =>
      _clipboard.isNotEmpty || super.hasAnnotationClipboard;

  @override
  int copySelectedAnnotations() {
    final ink = inkController?.call();
    final strokes = [
      if (ink != null)
        for (final id in ink.selected) ?ink.index[id],
    ];
    final copied = super.copySelectedAnnotations();
    _copiedInk = strokes;
    _copiedWith = copied == 0 ? null : annotationClipboard.snapshots;
    if (strokes.isNotEmpty) snapshotClipboard.clear();
    notifyListeners();
    return copied + strokes.length;
  }

  @override
  bool pasteAnnotations(
    int pageIndex, {
    (double, double)? at,
    bool selectPasted = true,
  }) => _transaction(
    () => _pasteAnnotations(pageIndex, at: at, selectPasted: selectPasted),
  );

  bool _pasteAnnotations(
    int pageIndex, {
    (double, double)? at,
    bool selectPasted = true,
  }) {
    if (pageIndex < 0 || pageIndex >= document.pageCount) return false;
    final ink = inkController?.call();
    final strokes = _clipboard;
    if (ink == null || strokes.isEmpty) {
      return super.pasteAnnotations(
        pageIndex,
        at: at,
        selectPasted: selectPasted,
      );
    }
    final annotations = _copiedWith ?? const <pdf.PdfAnnotationSnapshot>[];
    final bounds = [
      for (final stroke in strokes) stroke.bounds,
      for (final annotation in annotations)
        Rect.fromLTRB(
          annotation.rect.left,
          annotation.rect.bottom,
          annotation.rect.right,
          annotation.rect.top,
        ),
    ].reduce((a, b) => a.expandToInclude(b));
    final box = document.page(pageIndex).cropBox;
    final center = bounds.center;
    const margin = .02;
    final scale = math.min(
      1.0,
      math.min(
        (box.width - 2 * margin) / bounds.width,
        (box.height - 2 * margin) / bounds.height,
      ),
    );
    if (!scale.isFinite || scale <= 0) return false;
    final cascade = annotations.isEmpty
        ? 12.0
        : 12.0 *
              (annotationClipboard.pasteCount +
                  (annotationClipboard.isSource(this, pageIndex) ? 1 : 0));
    final requested = at == null
        ? center + Offset(cascade, -cascade)
        : Offset(at.$1, at.$2);
    if (!requested.isFinite) return false;
    final halfWidth = bounds.width * scale / 2;
    final halfHeight = bounds.height * scale / 2;
    final clamped = Offset(
      requested.dx.clamp(
        box.left + margin + halfWidth,
        math.max(box.left + margin + halfWidth, box.right - margin - halfWidth),
      ),
      requested.dy.clamp(
        box.bottom + margin + halfHeight,
        math.max(
          box.bottom + margin + halfHeight,
          box.top - margin - halfHeight,
        ),
      ),
    );
    final delta = clamped - center;
    final page = inkPageId(document, pageIndex);
    final prefix = newInkId();
    final groups = <String, String>{};
    final add = [
      for (final (index, stroke) in strokes.indexed)
        stroke.transform(
          id: '$prefix-$index',
          page: page,
          order: ink.nextOrder + index,
          group: groups.putIfAbsent(stroke.group, newInkId),
          origin: center,
          scale: scale,
          delta: delta,
        ),
    ];
    final edit = InkEdit(add: add);
    ink.validate(edit);
    if (annotations.isNotEmpty) {
      final cropped = scale == 1
          ? annotations
          : _scaledClipboard(pageIndex, annotations, center, scale);
      final start = document.page(pageIndex).annotations.length;
      if (!apply((editor) {
        for (final annotation in cropped) {
          editor.pasteAnnotation(
            pageIndex,
            annotation,
            dx: delta.dx,
            dy: delta.dy,
          );
        }
      })) {
        return false;
      }
      if (selectPasted) {
        selectAnnotationSlots([
          for (var i = 0; i < cropped.length; i++) (pageIndex, start + i),
        ]);
      }
    } else if (selectPasted) {
      clearAnnotationSelection();
      tool = PdfEditTool.select;
    }
    ink.apply(edit);
    if (annotations.isNotEmpty) annotationClipboard.markPasted();
    if (selectPasted) ink.select(add.map((s) => s.id));
    return true;
  }

  // Resize through the PDF editor so appearances, markup quads and legacy
  // ink move with their rectangles. Only oversized groups need a staged PDF.
  List<pdf.PdfAnnotationSnapshot> _scaledClipboard(
    int pageIndex,
    List<pdf.PdfAnnotationSnapshot> annotations,
    Offset origin,
    double scale,
  ) {
    final staging = pdf.PdfEditor(pdf.PdfDocument.open(bytes));
    final start = document.page(pageIndex).annotations.length;
    for (final annotation in annotations) {
      staging.pasteAnnotation(pageIndex, annotation);
    }
    final staged = pdf.PdfDocument.open(staging.save());
    final resize = pdf.PdfEditor(staged);
    final page = staged.page(pageIndex);
    for (final annotation in page.annotations.skip(start)) {
      final r = annotation.rect;
      resize.resizeAnnotation(
        pageIndex,
        annotation,
        pdf.PdfRect(
          origin.dx + (r.left - origin.dx) * scale,
          origin.dy + (r.bottom - origin.dy) * scale,
          origin.dx + (r.right - origin.dx) * scale,
          origin.dy + (r.top - origin.dy) * scale,
        ),
      );
    }
    final resized = pdf.PdfDocument.open(resize.save());
    final resizedPage = resized.page(pageIndex);
    return [
      for (final annotation in resizedPage.annotations.skip(start))
        pdf.PdfAnnotationSnapshot.capture(
          resized,
          annotation,
          sourcePageRotation: resizedPage.rotation,
        )!,
    ];
  }

  @override
  void deleteSelected() => _transaction(() {
    super.deleteSelected();
    inkController?.call().deleteSelection();
  });

  @override
  void moveSelected(double dx, double dy) => _transaction(() {
    super.moveSelected(dx, dy);
    inkController?.call().transformSelection(delta: Offset(dx, dy));
  });

  @override
  bool get canRestyleSelected =>
      super.canRestyleSelected ||
      (inkController?.call().selected.isNotEmpty ?? false);

  @override
  bool restyleSelected({
    Color? color,
    (Color?,)? fill,
    double? strokeWidth,
    double? opacity,
    PdfLineStyle? lineStyle,
    double? cornerRadius,
    double? scale,
  }) => _transaction(() {
    final selected = <(int, pdf.PdfAnnotation)>[];
    if (opacity != null) {
      for (final (page, index) in selectedAnnotationSlots) {
        if (page < 0 || page >= document.pageCount) continue;
        final annotations = document.page(page).annotations;
        if (index >= 0 && index < annotations.length) {
          selected.add((page, annotations[index]));
        }
      }
    }
    final coversSelected = selected.any((entry) => isTape(entry.$2));
    final ordinaryOpacity = coversSelected
        ? [
            for (final (page, annotation) in selected)
              if (!isTape(annotation) &&
                  annotation.behavior.canRestyle &&
                  annotation.behavior.supportsOpacity)
                (page, annotation),
          ]
        : const <(int, pdf.PdfAnnotation)>[];
    final appliedOpacity =
        ordinaryOpacity.isNotEmpty &&
        apply((editor) {
          for (final (page, annotation) in ordinaryOpacity) {
            editor.restyleAnnotation(page, annotation, opacity: opacity);
          }
        });
    final pdfChanged = super.restyleSelected(
      color: color,
      fill: fill,
      strokeWidth: strokeWidth,
      opacity: coversSelected ? null : opacity,
      lineStyle: lineStyle,
      cornerRadius: cornerRadius,
      scale: scale,
    );
    final inkChanged =
        inkController?.call().restyleSelection(
          color: color?.toARGB32(),
          width: strokeWidth,
          opacity: opacity,
          scale: scale,
        ) ??
        false;
    return appliedOpacity || pdfChanged || inkChanged;
  });

  @override
  Uint8List exportPages(List<int> indices) {
    final ink = inkSnapshot?.call();
    if (ink == null || ink.strokes.isEmpty) return super.exportPages(indices);
    return pdf.PdfDocument.open(pdfWithInk(bytes, ink)).extractPages(indices);
  }
}
