import 'customization.dart';
import '../data/display_preferences.dart';
import 'package:dart_pdf_editor/dart_pdf_editor.dart';
import 'package:flutter/material.dart';

import 'drawing_color_swatch.dart';
import 'drawing_palette.dart';
import '../data/catalog.dart';
import '../data/keyboard_shortcuts.dart';
import '../data/document_session.dart';
import '../data/drawing_preferences.dart';
import 'phone_toolbar.dart';

enum ToolStyleSection { all, color, width }

void _applyColor(
  PdfEditingController editing,
  Color color,
  DisplayPreferences display,
) {
  display.rememberColor(color.toARGB32()).catchError((Object _) {});
  editing.color = color;
  if (editing.restyleEditingTextSelection(color: color.toARGB32() & 0xFFFFFF)) {
    return;
  }
  if (editing.canRestyleSelected) editing.restyleSelected(color: color);
}

void _showPhoneSettings(
  BuildContext context,
  DocumentSession session,
  ToolStyleSection section,
) {
  final catalog = session.repository.catalog;
  showDialog<void>(
    context: context,
    barrierColor: Colors.black12,
    builder: (dialog) => Dialog(
      alignment: Alignment.topRight,
      insetPadding: EdgeInsets.fromLTRB(
        8,
        catalog.displayPreferences.pdfDensity.height + 4,
        8,
        8,
      ),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      child: SizedBox(
        width: 306,
        height: switch (section) {
          ToolStyleSection.width => 242,
          ToolStyleSection.color => 310,
          _ => 420,
        },
        child: ToolPropertiesPanel(
          section: section,
          session: session,
          catalog: catalog,
          onClose: () => Navigator.pop(dialog),
        ),
      ),
    ),
  );
}

/// A contextual overlay keeps the canvas fixed while switching tools.
class PhoneColorBar extends StatelessWidget {
  const PhoneColorBar({super.key, required this.session});
  final DocumentSession session;
  @override
  Widget build(BuildContext context) {
    final display = session.repository.catalog.displayPreferences;
    final editing = session.editing;
    return ListenableBuilder(
      listenable: Listenable.merge([display, editing, session.preferences]),
      builder: (context, _) {
        if (!display.phoneColors ||
            (editing.tool != PdfEditTool.ink &&
                editing.tool != PdfEditTool.highlight)) {
          return const SizedBox.shrink();
        }
        final density = display.pdfDensity;
        // Keep the first line of fit-page documents clear on short displays.
        final landscape =
            MediaQuery.orientationOf(context) == Orientation.landscape;
        final height = landscape ? 20.0 : 18 + density.height / 4;
        final diameter = density.icon.clamp(12.0, height - 6);

        void custom() =>
            _showPhoneSettings(context, session, ToolStyleSection.color);
        return Material(
          key: const ValueKey('phone-pdf-colors'),
          color: Theme.of(context).colorScheme.surface,
          elevation: 1,
          borderRadius: const BorderRadius.vertical(bottom: Radius.circular(6)),
          child: SizedBox(
            height: height,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: IconTheme.merge(
                data: IconThemeData(size: diameter),
                child: PhoneScroll(
                  children: [
                    for (final color in display.strings('recentColors'))
                      if (int.tryParse(color) case final rgb?)
                        PhoneButton(
                          'Recent color',
                          Icons.circle,
                          session.toolsReady
                              ? () => _applyColor(editing, Color(rgb), display)
                              : null,
                          color: Color(rgb),
                          swatch: true,
                          selected: editing.color.toARGB32() == rgb,
                        ),
                    if (display.strings('recentColors').isNotEmpty)
                      const PhoneDivider(),
                    for (final (label, rgb) in drawingPalette)
                      PhoneButton(
                        'Quick color · $label',
                        Icons.circle,
                        session.toolsReady
                            ? () => _applyColor(editing, Color(rgb), display)
                            : null,
                        swatch: true,
                        color: Color(rgb),
                        selected: editing.color.toARGB32() == rgb,
                        hold: custom,
                      ),
                    const PhoneDivider(),
                    PhoneButton(
                      'Custom color',
                      Icons.palette_outlined,
                      session.toolsReady ? custom : null,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// One tool strip for every viewport. Secondary tools scroll rather than
/// adding another row above the document on a phone or split pane.
class EditorToolbar extends StatelessWidget {
  const EditorToolbar({
    super.key,
    required this.session,
    required this.catalog,
    required this.onTextSelection,
    required this.onTool,
    required this.onLasso,
    required this.onTape,
    required this.onImage,
    required this.onPreset,
    required this.onEditPreset,
    this.onSearch,
    required this.menu,
    this.shortcuts,
    this.navigation = const [],
    this.lassoActive = false,
    this.tapeActive = false,
    this.learningActive = false,
    this.preferredPreset,
  });

  final VoidCallback? onSearch;
  final Widget menu;
  final KeyboardShortcuts? shortcuts;
  final List<Widget> navigation;
  final DocumentSession session;
  final LibraryCatalog catalog;
  final VoidCallback onTextSelection, onLasso, onTape, onImage;
  final ValueChanged<PdfEditTool> onTool;
  final ValueChanged<PenPreset> onPreset;
  final ValueChanged<int> onEditPreset;
  final bool lassoActive, tapeActive, learningActive;
  final PenPreset? preferredPreset;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      shortcuts,
      catalog.displayPreferences,
      session.editing,
      session.preferences,
      catalog,
      catalog.drawingPreferences,
    ]),
    builder: (context, _) {
      final editing = session.editing;
      final rulerTool = switch (editing.tool) {
        PdfEditTool.ink => 'ink',
        PdfEditTool.highlight => 'highlight',
        _ => null,
      };
      final normal = !lassoActive && !tapeActive && !learningActive;
      bool matches(PenPreset preset) =>
          normal && !session.eraser.held && session.matchesPresetStyle(preset);
      // Derive activity from the actual style, not just the last button tap.
      // Identical styles have one deterministic winner; retain the clicked
      // preset when two favourites deliberately use the same configuration.
      var presetIndex = catalog.presets.indexWhere(matches);
      final preferred = preferredPreset == null
          ? -1
          : catalog.presets.indexOf(preferredPreset!);
      if (preferred >= 0 && matches(catalog.presets[preferred])) {
        presetIndex = preferred;
      }
      void settings([ToolStyleSection section = ToolStyleSection.all]) =>
          _showPhoneSettings(context, session, section);
      String tip(String label, AppShortcut command) =>
          shortcuts?.tooltip(label, command) ?? label;
      final selectionTools = [
        (
          tip('Lasso selection', AppShortcut.pdfLasso),
          Icons.gesture,
          onLasso,
          lassoActive,
        ),
        (
          tip('Select text', AppShortcut.pdfSelectText),
          Icons.highlight_alt,
          onTextSelection,
          normal && editing.tool == null,
        ),
        (
          tip('Select', AppShortcut.pdfSelect),
          Icons.near_me_outlined,
          () => onTool(PdfEditTool.select),
          normal && editing.tool == PdfEditTool.select,
        ),
      ];
      final insertTools = <(String, IconData, VoidCallback, bool)>[
        (
          tip('Insert text', AppShortcut.pdfInsertText),
          Icons.text_fields_outlined,
          () => onTool(PdfEditTool.freeText),
          normal && editing.tool == PdfEditTool.freeText,
        ),
        ('Insert image', Icons.image_outlined, onImage, false),
        ('Draw study cover', Icons.rectangle_outlined, onTape, tapeActive),
      ];
      final ruler = PhoneButton(
        'Straight strokes (ruler)',
        Icons.straighten,
        !session.toolsReady || rulerTool == null
            ? null
            : () async {
                try {
                  await catalog.drawingPreferences.toggleStraightStrokes(
                    rulerTool,
                  );
                } catch (e) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Could not save ruler mode: $e')),
                    );
                  }
                }
              },
        hold: settings,
        selected:
            rulerTool != null &&
            catalog.drawingPreferences.straightStrokesFor(rulerTool),
      );
      final ready = session.toolsReady;
      final prefs = catalog.displayPreferences;
      final buttons = <Widget>[
        for (final (label, icon, value) in [
          (
            tip('Pen', AppShortcut.pdfPen),
            Icons.edit_outlined,
            PdfEditTool.ink,
          ),
          (
            tip('Highlighter', AppShortcut.pdfHighlighter),
            Icons.highlight_outlined,
            PdfEditTool.highlight,
          ),
          (
            tip('Eraser', AppShortcut.pdfEraser),
            Icons.auto_fix_normal,
            PdfEditTool.eraser,
          ),
        ])
          PhoneButton(
            label,
            icon,
            ready ? () => onTool(value) : null,
            selected: normal && editing.tool == value,
            hold: () {
              onTool(value);
              settings();
            },
          ),
        for (final (label, icon, action, selected) in [
          selectionTools.first,
          selectionTools.last,
          selectionTools[1],
          ...insertTools,
        ])
          PhoneButton(
            label,
            icon,
            ready ? action : null,
            selected: selected,
            hold: settings,
          ),
        ruler,

        PhoneButton(
          tip('Undo', AppShortcut.undo),
          Icons.undo,
          editing.canUndo ? session.undo : null,
        ),
        PhoneButton(
          tip('Redo', AppShortcut.redo),
          Icons.redo,
          editing.canRedo ? session.redo : null,
        ),

        PhoneButton(
          'Current color',
          Icons.circle,
          ready && editing.tool != PdfEditTool.eraser
              ? () => settings(ToolStyleSection.color)
              : null,
          color: editing.color,
        ),
        ...[
          for (final (i, preset) in catalog.presets.indexed)
            PhoneButton(
              preset.name,
              preset.tool == 'highlight' ? Icons.highlight : Icons.edit,
              ready ? () => onPreset(preset) : null,
              key: ValueKey('pen-preset-$i'),
              selected: presetIndex == i,
              color: Color(preset.color),
              hold: () => onEditPreset(i),
            ),
        ],
        PhoneButton(
          editing.tool == PdfEditTool.eraser
              ? 'Eraser diameter'
              : 'Stroke width',
          Icons.line_weight,
          ready ? () => settings(ToolStyleSection.width) : null,
        ),
        PhoneButton('Tool settings', Icons.tune, ready ? settings : null),
        PhoneButton('Search PDF', Icons.search, onSearch),
      ];
      final byName = <String, List<Widget>>{};
      var offset = 0;
      for (final name in tools) {
        final count = name == 'Pen presets' ? catalog.presets.length : 1;
        byName[name] = buttons.sublist(offset, offset + count);
        offset += count;
      }
      final hidden = prefs.strings('hiddenTools');
      final favorites = prefs.strings('favoriteTools');
      final order = toolOrder(prefs).where((name) => !hidden.contains(name));
      return PhoneToolbar(
        density: prefs.pdfDensity,
        menu: menu,
        children: [
          ...navigation,
          for (final favorite in [true, false])
            for (final name in order.where(
              (name) => favorites.contains(name) == favorite,
            )) ...[
              if (name == 'Pen' || name == 'Undo' || name == 'Color')
                const PhoneDivider(),
              ...byName[name]!,
            ],
        ],
      );
    },
  );
}

class ToolPropertiesPanel extends StatelessWidget {
  const ToolPropertiesPanel({
    this.section = ToolStyleSection.all,
    super.key,
    required this.session,
    required this.catalog,
    required this.onClose,
  });

  final DocumentSession session;
  final LibraryCatalog catalog;
  final ToolStyleSection section;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      session.editing,
      session.preferences,
      catalog.drawingPreferences,
    ]),
    builder: (context, _) => _ToolStyleDialog(
      display: catalog.displayPreferences,
      section: section,
      key: ObjectKey(session),
      editing: session.editing,
      preferences: session.preferences,
      drawing: catalog.drawingPreferences,
      pressureSensitive: session.pressureSensitive,
      onClose: onClose,
    ),
  );
}

class _ToolStyleDialog extends StatefulWidget {
  final ToolStyleSection section;
  final DisplayPreferences display;
  const _ToolStyleDialog({
    required this.display,
    this.section = ToolStyleSection.all,
    required this.preferences,
    required this.editing,
    required this.drawing,
    required this.pressureSensitive,
    super.key,
    required this.onClose,
  });
  final VoidCallback onClose;
  final PdfEditingPreferences preferences;
  final PdfEditingController editing;
  final DrawingPreferences drawing;
  final bool Function(String) pressureSensitive;
  @override
  State<_ToolStyleDialog> createState() => _ToolStyleDialogState();
}

class _ToolStyleDialogState extends State<_ToolStyleDialog> {
  int get _currentColor => widget.preferences.color.toARGB32() & 0xFFFFFF;
  late int _shownColor = _currentColor;
  String _hexValue(int rgb) =>
      rgb.toRadixString(16).padLeft(6, '0').toUpperCase();
  late final _hex = TextEditingController(text: _hexValue(_shownColor));
  String? _error, _storageError;
  double? _widthPreview, _opacityPreview;
  Future<void> _changeDrawing(Future<void> change) async {
    try {
      await change;
      if (mounted) setState(() => _storageError = null);
    } catch (e) {
      if (mounted) {
        setState(() => _storageError = 'Could not save the setting: $e');
      }
    }
  }

  @override
  void didUpdateWidget(_ToolStyleDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    final color = _currentColor;
    if (color == _shownColor) return;
    _shownColor = color;
    final text = _hexValue(color);
    _hex.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _error = null;
  }

  @override
  void dispose() {
    _hex.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.preferences;
    final tool = widget.editing.tool;
    final showStroke = tool != PdfEditTool.eraser;
    final showEraser = tool == PdfEditTool.eraser;
    final tools = [
      if (widget.section == ToolStyleSection.all &&
          (tool == PdfEditTool.ink || tool == PdfEditTool.highlight))
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Straight strokes (ruler)'),
          value: widget.drawing.straightStrokesFor(tool!.name),
          onChanged: (v) => _changeDrawing(
            widget.drawing.setStraightStrokes(v, tool: tool.name),
          ),
        ),
      if (showStroke && widget.section != ToolStyleSection.width) ...[
        Wrap(
          children: [
            for (final (label, c) in drawingPalette)
              IconButton(
                tooltip: 'Color · $label',
                onPressed: () => setState(() {
                  _applyColor(widget.editing, Color(c), widget.display);
                  _shownColor = _currentColor;
                  _hex.text = _hexValue(_shownColor);
                  _error = null;
                }),
                isSelected: widget.editing.color.toARGB32() == c,
                icon: DrawingColorSwatch(
                  Color(c),
                  selected: widget.editing.color.toARGB32() == c,
                ),
              ),
          ],
        ),
        TextField(
          controller: _hex,
          maxLength: 6,
          decoration: InputDecoration(
            labelText: 'Color (hex)',
            prefixText: '#',
            errorText: _error,
          ),
          onChanged: (value) => setState(() {
            if (RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(value)) {
              _applyColor(
                widget.editing,
                Color(0xFF000000 | int.parse(value, radix: 16)),
                widget.display,
              );
              _shownColor = _currentColor;
              _error = null;
            } else {
              _error = 'Enter six hexadecimal digits.';
            }
          }),
        ),
      ],
      if (showStroke && widget.section != ToolStyleSection.color) ...[
        Text(
          'Stroke width: ${(_widthPreview ?? p.strokeWidth).toStringAsFixed(1)} pt',
        ),
        Slider(
          value: (_widthPreview ?? p.strokeWidth).clamp(.5, 30),
          semanticFormatterCallback: (value) =>
              'Stroke width, ${value.toStringAsFixed(1)} points',
          min: .5,
          max: 30,
          onChanged: (value) => setState(() => _widthPreview = value),
          onChangeEnd: (value) => setState(() {
            _widthPreview = null;
            p.strokeWidth = value;
            widget.editing.restyleSelected(strokeWidth: value);
          }),
        ),
        Text('Opacity: ${((_opacityPreview ?? p.opacity) * 100).round()} %'),
        Slider(
          value: (_opacityPreview ?? p.opacity).clamp(.05, 1),
          semanticFormatterCallback: (value) =>
              'Opacity, ${(value * 100).round()} percent',
          min: .05,
          max: 1,
          onChanged: (value) => setState(() => _opacityPreview = value),
          onChangeEnd: (value) => setState(() {
            _opacityPreview = null;
            p.opacity = value;
            widget.editing.restyleSelected(opacity: value);
          }),
        ),
        if (widget.section == ToolStyleSection.all && (tool == PdfEditTool.ink))
          SwitchListTile(
            key: const ValueKey('fixed-pressure-ink'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Fixed width – pen'),
            value: !widget.pressureSensitive('ink'),
            onChanged: (value) => _changeDrawing(
              widget.drawing.setPressureSensitive('ink', !value),
            ),
          ),
        if (widget.section == ToolStyleSection.all &&
            (tool == PdfEditTool.highlight))
          SwitchListTile(
            key: const ValueKey('fixed-pressure-highlight'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Fixed width – highlighter'),
            value: !widget.pressureSensitive('highlight'),
            onChanged: (value) => _changeDrawing(
              widget.drawing.setPressureSensitive('highlight', !value),
            ),
          ),
      ],
      if (showEraser) ...[
        Text('Eraser diameter: ${(p.eraserRadius * 2).toStringAsFixed(0)} pt'),
        Slider(
          key: const ValueKey('eraser-diameter'),
          value: (p.eraserRadius * 2).clamp(4, 80),
          semanticFormatterCallback: (value) =>
              'Eraser diameter, ${value.round()} points',
          min: 4,
          max: 80,
          label: '${(p.eraserRadius * 2).round()} pt',
          onChanged: (diameter) =>
              setState(() => p.eraserRadius = diameter / 2),
        ),
        const Text(
          'Applies to the eraser and stylus side button. Pen width is independent.',
        ),
        SwitchListTile(
          key: const ValueKey('whole-stroke-eraser'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Erase whole strokes'),
          subtitle: const Text(
            'Also applies to the stylus side button. Off: erase parts of strokes.',
          ),
          value: widget.drawing.wholeStrokeEraser,
          onChanged: (value) =>
              _changeDrawing(widget.drawing.setWholeStrokeEraser(value)),
        ),
      ],
      if (_storageError != null)
        Text(
          _storageError!,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
    ];

    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(switch (tool) {
              PdfEditTool.ink => 'Pen',
              PdfEditTool.highlight => 'Highlighter',
              PdfEditTool.eraser => 'Eraser',
              _ => 'Tool settings',
            }),
            trailing: IconButton(
              tooltip: 'Close tool settings',
              icon: const Icon(Icons.close),
              onPressed: widget.onClose,
            ),
          ),
          ...tools,
        ],
      ),
    );
  }
}
