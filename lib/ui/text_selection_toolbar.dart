import 'package:dart_pdf_editor/dart_pdf_editor.dart';
import 'package:flutter/material.dart';
import '../editor/operations.dart' show addTapes;
import 'drawing_color_swatch.dart';
import 'drawing_palette.dart';
import 'noter_theme.dart';
import 'workspace_chrome.dart';

/// Anchor text actions to the selected glyphs, clamped inside this pane. The
/// overlay never changes page layout and follows scrolling/zoom independently.
class NoterTextSelectionOverlay extends StatefulWidget {
  const NoterTextSelectionOverlay({
    super.key,
    required this.viewer,
    required this.editing,
    this.onCreateSourceNote,
    this.onCreateFlashcard,
  });
  final PdfViewerController viewer;
  final PdfEditingController editing;
  final VoidCallback? onCreateSourceNote;
  final VoidCallback? onCreateFlashcard;
  @override
  State<NoterTextSelectionOverlay> createState() =>
      _NoterTextSelectionOverlayState();
}

class _NoterTextSelectionOverlayState extends State<NoterTextSelectionOverlay> {
  final _bounds = GlobalKey();
  @override
  Widget build(BuildContext context) => SizedBox.expand(
    key: _bounds,
    child: LayoutBuilder(
      builder: (context, constraints) => ValueListenableBuilder<Rect?>(
        valueListenable: widget.viewer.selectionGlobalRect,
        builder: (context, rect, _) {
          if (rect == null) return const SizedBox.shrink();
          final box = _bounds.currentContext?.findRenderObject();
          if (box is! RenderBox || !box.hasSize) return const SizedBox.shrink();
          final local = rect.shift(-box.localToGlobal(Offset.zero));
          final width = (constraints.maxWidth - 16).clamp(0.0, 548.0);
          final height = NoterTheme.compactPdf(context)
              ? WorkspaceToolbar.overlayHeight
              : NoterTheme.compactControlTargets(context)
              ? 44.0
              : 56.0;
          final maximumTop = (constraints.maxHeight - height - 8).clamp(
            0.0,
            double.infinity,
          );
          final below = local.bottom + 12;
          final top = (below <= maximumTop ? below : local.top - height - 12)
              .clamp(0.0, maximumTop);
          final left = (local.center.dx - width / 2).clamp(
            8.0,
            (constraints.maxWidth - width - 8).clamp(8.0, double.infinity),
          );
          return Stack(
            children: [
              Positioned(
                top: top,
                left: left,
                width: width,
                height: height,
                child: NoterTextSelectionToolbar(
                  viewer: widget.viewer,
                  editing: widget.editing,
                  onCreateSourceNote: widget.onCreateSourceNote,
                  onCreateFlashcard: widget.onCreateFlashcard,
                ),
              ),
            ],
          );
        },
      ),
    ),
  );
}

/// Retain native selection handles and annotation menus, but replace the
/// package's touch-only text chip with our shared mouse/touch palette.
class NoterTextSelectionPresenter extends PdfEditorPresenter {
  const NoterTextSelectionPresenter({this.hideAnnotationActions});
  final bool Function()? hideAnnotationActions;

  @override
  Widget actionBar(BuildContext context, PdfActionBarRequest request) =>
      request.kind == PdfActionBarKind.textSelection ||
          (request.kind == PdfActionBarKind.annotationSelection &&
              hideAnnotationActions?.call() == true)
      ? const SizedBox.shrink()
      : super.actionBar(context, request);
}

/// Actions operate on PDF glyph rectangles, never on a freehand stroke.
/// Kept over the viewport so selecting text does not shift the document.
class NoterTextSelectionToolbar extends StatefulWidget {
  const NoterTextSelectionToolbar({
    super.key,
    required this.viewer,
    required this.editing,
    this.onCreateSourceNote,
    this.onCreateFlashcard,
  });

  final PdfViewerController viewer;
  final PdfEditingController editing;
  final VoidCallback? onCreateSourceNote;
  final VoidCallback? onCreateFlashcard;

  @override
  State<NoterTextSelectionToolbar> createState() =>
      _NoterTextSelectionToolbarState();
}

class _NoterTextSelectionToolbarState extends State<NoterTextSelectionToolbar> {
  Color _selectedColor = NoterTheme.markupYellow;
  PdfViewerController get viewer => widget.viewer;
  PdfEditingController get editing => widget.editing;

  void _coverText() {
    final added = addTapes(editing, {
      for (final page in viewer.selectionPages)
        page: viewer.selectionRectsOn(page),
    });
    if (added) viewer.clearSelection();
  }

  void _mark(PdfMarkupKind kind, Color color) {
    // Capture before the document mutation clears the viewer's selection.
    final quads = {
      for (final page in viewer.selectionPages)
        page: viewer.selectionRectsOn(page),
    };
    if (quads.values.every((rects) => rects.isEmpty)) return;
    final previousColor = editing.color;
    final previousOpacity = editing.preferences.opacity;
    try {
      editing.color = color;
      editing.preferences.opacity = kind == PdfMarkupKind.highlight ? .35 : 1;
      editing.addMarkup(kind, quads);
    } finally {
      // A text-markup choice must not recolor the user's pen or favorites.
      editing.color = previousColor;
      editing.preferences.opacity = previousOpacity;
    }
    viewer.clearSelection();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([viewer, editing]),
    builder: (context, _) {
      if (!viewer.hasSelection ||
          (editing.tool != null && editing.tool != PdfEditTool.select)) {
        return const SizedBox.shrink();
      }
      return Align(
        alignment: Alignment.bottomCenter,
        child: Material(
          key: const ValueKey('noter-text-selection-toolbar'),
          elevation: 2,
          color: Theme.of(context).colorScheme.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(6),
            side: BorderSide(
              color: Theme.of(context).colorScheme.outlineVariant,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: WorkspaceToolbar(
            phoneOverlay: NoterTheme.compactPdf(context),
            child: Row(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final (kind, label, icon) in const [
                          (PdfMarkupKind.highlight, 'Highlight', Icons.title),
                          (
                            PdfMarkupKind.underline,
                            'Underline',
                            Icons.format_underlined,
                          ),
                          (
                            PdfMarkupKind.strikeOut,
                            'Strikethrough',
                            Icons.format_strikethrough,
                          ),
                        ])
                          IconButton(
                            tooltip: label,
                            onPressed: () => _mark(kind, _selectedColor),
                            icon: Icon(icon, size: 18),
                          ),
                        const SizedBox(
                          height: 26,
                          child: VerticalDivider(width: 1),
                        ),
                        for (final (name, value) in drawingPalette)
                          IconButton(
                            tooltip: 'Markup color · $name',
                            isSelected: _selectedColor == Color(value),
                            onPressed: () =>
                                setState(() => _selectedColor = Color(value)),
                            icon: DrawingColorSwatch(
                              Color(value),
                              selected: _selectedColor == Color(value),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Cover selected text',
                  onPressed: _coverText,
                  icon: const Icon(Icons.layers_outlined, size: 20),
                ),
                if (widget.onCreateSourceNote != null)
                  IconButton(
                    tooltip: 'Create linked source note',
                    onPressed: widget.onCreateSourceNote,
                    icon: const Icon(Icons.add_link, size: 20),
                  ),
                if (widget.onCreateFlashcard != null)
                  IconButton(
                    tooltip: 'Create flashcard from selection',
                    onPressed: widget.onCreateFlashcard,
                    icon: const Icon(Icons.style_outlined, size: 20),
                  ),
                IconButton(
                  tooltip: 'Copy text',
                  onPressed: viewer.copySelection,
                  icon: const Icon(Icons.copy, size: 20),
                ),
                IconButton(
                  tooltip: 'Clear text selection',
                  onPressed: viewer.clearSelection,
                  icon: const Icon(Icons.close, size: 20),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
