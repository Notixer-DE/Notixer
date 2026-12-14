import 'package:flutter/material.dart';
import '../data/catalog.dart';
import 'drawing_color_swatch.dart';
import 'drawing_palette.dart';
import 'noter_theme.dart';

class PresetDialog extends StatefulWidget {
  const PresetDialog({super.key, required this.preset});
  final PenPreset preset;
  @override
  State<PresetDialog> createState() => _PresetDialogState();
}

class _PresetDialogState extends State<PresetDialog> {
  late final name = TextEditingController(text: widget.preset.name);
  late final color = TextEditingController(
    text: (widget.preset.color & 0xFFFFFF)
        .toRadixString(16)
        .padLeft(6, '0')
        .toUpperCase(),
  );
  late String tool = widget.preset.tool;
  late double width = widget.preset.width,
      opacity = widget.preset.opacity.isFinite
          ? widget.preset.opacity.clamp(.05, 1)
          : 1;
  late bool pressureSensitive = widget.preset.pressureSensitive;
  final form = GlobalKey<FormState>();
  @override
  void dispose() {
    name.dispose();
    color.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    insetPadding: NoterTheme.phonePdf(context) ? const EdgeInsets.all(8) : null,
    scrollable: true,
    title: const Text('Edit pen preset'),
    content: SizedBox(
      width: 360,
      child: Form(
        key: form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextFormField(
              controller: name,
              decoration: const InputDecoration(labelText: 'Name'),
              maxLength: 24,
              validator: (v) =>
                  v == null || v.trim().isEmpty ? 'Please enter a name.' : null,
            ),
            DropdownButtonFormField<String>(
              isExpanded: NoterTheme.phonePdf(context),
              initialValue: tool,
              decoration: const InputDecoration(labelText: 'Tool'),
              items: const [
                DropdownMenuItem(value: 'ink', child: Text('Pen')),
                DropdownMenuItem(
                  value: 'highlight',
                  child: Text('Highlighter'),
                ),
              ],
              onChanged: (value) => setState(() => tool = value!),
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: color,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                labelText: 'Color (hex)',
                prefixText: '#',
              ),
              validator: (v) => RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(v ?? '')
                  ? null
                  : 'Six hexadecimal digits, e.g. 202020.',
            ),
            const SizedBox(height: 8),
            Wrap(
              children: [
                for (final (label, c) in drawingPalette)
                  IconButton(
                    tooltip: 'Color · $label',
                    onPressed: () => setState(
                      () => color.text = (c & 0xFFFFFF)
                          .toRadixString(16)
                          .padLeft(6, '0')
                          .toUpperCase(),
                    ),
                    isSelected:
                        int.tryParse(color.text, radix: 16) == (c & 0xFFFFFF),
                    icon: DrawingColorSwatch(
                      Color(c),
                      selected:
                          int.tryParse(color.text, radix: 16) == (c & 0xFFFFFF),
                    ),
                  ),
              ],
            ),
            Text('Stroke width: ${width.toStringAsFixed(1)} pt'),
            Slider(
              value: width.clamp(.5, 30),
              semanticFormatterCallback: (value) =>
                  'Stroke width, ${value.toStringAsFixed(1)} points',
              min: .5,
              max: 30,
              onChanged: (v) => setState(() => width = v),
            ),
            Text('Opacity: ${(opacity * 100).round()} %'),
            Slider(
              value: opacity,
              semanticFormatterCallback: (value) =>
                  'Opacity, ${(value * 100).round()} percent',
              min: .05,
              max: 1,
              onChanged: (v) => setState(() => opacity = v),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Fixed width by default'),
              value: !pressureSensitive,
              onChanged: (value) => setState(() => pressureSensitive = !value),
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () {
          if (form.currentState!.validate()) {
            Navigator.pop(
              context,
              PenPreset(
                name.text.trim(),
                tool,
                0xFF000000 | int.parse(color.text, radix: 16),
                width,
                opacity,
                pressureSensitive: pressureSensitive,
              ),
            );
          }
        },
        child: const Text('Save'),
      ),
    ],
  );
}
