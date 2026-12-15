import 'package:flutter/material.dart';
import '../data/display_preferences.dart';

const tools = [
  'Pen',
  'Highlighter',
  'Eraser',
  'Lasso',
  'Select objects',
  'Select text',
  'Insert text',
  'Insert image',
  'Study cover',
  'Ruler',
  'Undo',
  'Redo',
  'Color',
  'Pen presets',
  'Stroke width',
  'Tool settings',
  'Search PDF',
];
const accents = [
  0,
  0xff1d766b,
  0xff2661bd,
  0xff703db5,
  0xffb52368,
  0xffb14025,
  0xff4a7522,
];
const folderIcons = [
  Icons.folder_outlined,
  Icons.school_outlined,
  Icons.work_outline,
  Icons.science_outlined,
  Icons.book_outlined,
  Icons.favorite_border,
  Icons.code,
];
List<String> toolOrder(DisplayPreferences d) => <String>{
  ...d.strings('toolOrder').where(tools.contains),
  ...tools,
}.toList();

Future<void> customizeToolbar(
  BuildContext context,
  DisplayPreferences d,
) async {
  final order = toolOrder(d);
  final hidden = d.strings('hiddenTools').toSet();
  final stars = d.strings('favoriteTools').toSet();
  final save = await showDialog<bool>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, update) => AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 16),
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        title: const Text('Customize toolbar'),
        content: SizedBox(
          width: 380,
          height: 460,
          child: ReorderableListView.builder(
            buildDefaultDragHandles: false,
            itemCount: order.length,
            onReorderItem: (a, b) =>
                update(() => order.insert(b, order.removeAt(a))),
            itemBuilder: (_, i) {
              final name = order[i];
              return ListTile(
                key: ValueKey(name),
                contentPadding: EdgeInsets.zero,
                leading: ReorderableDragStartListener(
                  index: i,
                  child: const Padding(
                    padding: EdgeInsets.all(6),
                    child: Icon(Icons.drag_indicator),
                  ),
                ),
                title: Text(name),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'Favorite $name',
                      icon: Icon(
                        stars.contains(name) ? Icons.star : Icons.star_border,
                      ),
                      onPressed: () => update(() {
                        if (!stars.remove(name)) {
                          stars.add(name);
                          hidden.remove(name);
                        }
                      }),
                    ),
                    IconButton(
                      tooltip: 'Show $name',
                      icon: Icon(
                        hidden.contains(name)
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined,
                      ),
                      onPressed: () => update(() {
                        if (!hidden.remove(name)) {
                          hidden.add(name);
                          stars.remove(name);
                        }
                      }),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => update(() {
              order
                ..clear()
                ..addAll(tools);
              stars.clear();
              hidden.clear();
            }),
            child: const Text('Reset'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Save'),
          ),
        ],
      ),
    ),
  );
  if (save == true) {
    await d.update({
      'toolOrder': order,
      'favoriteTools': stars.toList(),
      'hiddenTools': hidden.toList(),
    });
  }
}

class SettingsIndex extends StatefulWidget {
  const SettingsIndex({
    super.key,
    this.initialQuery = '',
    required this.items,
    required this.display,
  });
  final String initialQuery;
  final List<Widget> items;
  final DisplayPreferences display;
  @override
  State<SettingsIndex> createState() => _SettingsIndexState();
}

class _SettingsIndexState extends State<SettingsIndex> {
  late final _input = TextEditingController(text: widget.initialQuery);
  late String query = widget.initialQuery.trim().toLowerCase();

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.display;
    Future<void> save(String key, Object value) async {
      try {
        await d.set(key, value);
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Could not save setting.')),
          );
        }
      }
    }

    Widget options(String name, String key, Map<String, String> labels) =>
        ListTile(
          title: Text(name),
          subtitle: DropdownButton<String>(
            isExpanded: true,
            value: labels.containsKey(d.choice(key, ''))
                ? d.choice(key, '')
                : labels.keys.first,
            items: [
              for (final e in labels.entries)
                DropdownMenuItem(value: e.key, child: Text(e.value)),
            ],
            onChanged: (v) {
              if (v != null) save(key, v);
            },
          ),
        );
    final sections = <String, List<Widget>>{
      'Workspace': [],
      'Appearance and size': [
        ListTile(
          title: const Text('Input profile'),
          subtitle: Wrap(
            children: [
              for (final (label, size) in [
                ('Stylus', PdfDensity.minimal),
                ('Balanced', PdfDensity.micro),
                ('Touch', PdfDensity.standard),
              ])
                ChoiceChip(
                  label: Text(label),
                  selected: d.inputProfile == size.name,
                  onSelected: (_) => d.selectProfile(size),
                ),
            ],
          ),
        ),

        ListTile(
          title: const Text('Interface size'),
          subtitle: DropdownButton<PdfDensity>(
            isExpanded: true,
            hint: const Text('Automatic'),
            value: d.density,
            items: [
              for (final size in PdfDensity.values.reversed)
                DropdownMenuItem(value: size, child: Text(size.description)),
            ],
            onChanged: (v) {
              if (v != null) d.setDensity(v);
            },
          ),
        ),
        ListTile(
          title: const Text('Accent color'),
          subtitle: Wrap(
            children: [
              for (final c in accents)
                IconButton(
                  tooltip: c == 0
                      ? 'Notixer violet'
                      : 'Accent #${c.toRadixString(16).substring(2)}',
                  icon: Icon(
                    d.number('accent') == c ? Icons.check_circle : Icons.circle,
                    color: Color(c == 0 ? 0xff704be1 : c),
                  ),
                  onPressed: () => save('accent', c),
                ),
            ],
          ),
        ),
        SwitchListTile(
          title: const Text('AMOLED black'),
          subtitle: const Text('Use black surfaces in dark mode'),
          value: d.flag('amoled', false),
          onChanged: (v) => save('amoled', v),
        ),
        ListTile(
          title: const Text('Text size'),
          subtitle: Wrap(
            children: [
              for (final v in [0.9, 1.0, 1.15, 1.3])
                ChoiceChip(
                  label: Text('${(v * 100).round()}%'),
                  selected: d.zoom('interfaceZoom') == v,
                  onSelected: (_) => save('interfaceZoom', v),
                ),
            ],
          ),
        ),
      ],
      'PDF editor and drawing': [
        ListTile(
          title: const Text('Customize toolbar'),
          subtitle: const Text('Drag tools to reorder, hide or favorite them'),
          trailing: const Icon(Icons.tune),
          onTap: () => customizeToolbar(context, d),
        ),
        options('Color bar position', 'paletteSide', {
          'center': 'Center',
          'left': 'Left',
          'right': 'Right',
        }),
        options('Page background', 'canvas', {
          'theme': 'Follow theme',
          'paper': 'Ivory',
          'gray': 'Gray',
          'black': 'Black',
        }),
        SwitchListTile(
          title: const Text('Auto-hide PDF toolbar'),
          subtitle: const Text(
            'Enter full screen after 8 seconds of inactivity',
          ),
          value: d.flag('autoHide', false),
          onChanged: (v) => save('autoHide', v),
        ),
        SwitchListTile(
          title: const Text('Swipe to switch documents'),
          subtitle: const Text(
            'Swipe horizontally from the PDF overflow button',
          ),
          value: d.flag('tabSwipe', true),
          onChanged: (v) => save('tabSwipe', v),
        ),
      ],
      'Files and Markdown': [
        SwitchListTile(
          title: const Text('Landscape covers'),
          subtitle: const Text('Today, journal and file list'),
          value: d.flag('landscapes', true),
          onChanged: (v) => save('landscapes', v),
        ),
      ],
      'Sync and backup': [],
      'About': [],
    };
    String title(Widget w) {
      final t = switch (w) {
        ListTile() => w.title,
        SwitchListTile() => w.title,
        _ => null,
      };
      return t is Text ? t.data ?? '' : '';
    }

    for (final w in widget.items) {
      final t = title(w);
      if (t.isEmpty) continue;
      final group = switch (t) {
        'Appearance' => 'Appearance and size',
        'Sync' || 'Backups and recovery' => 'Sync and backup',
        'Open-source licenses' => 'About',
        'Show folders in Files' ||
        'Show the Markdown sidebar' => 'Files and Markdown',
        'PDF toolbar size' ||
        'Show PDF color bar' ||
        'Erase whole strokes' => 'PDF editor and drawing',
        _ => 'Workspace',
      };
      sections[group]!.add(w);
    }
    final matches = <Widget>[];
    for (final group in sections.entries) {
      final rows = group.value
          .where(
            (w) => ('${group.key} ${title(w)}').toLowerCase().contains(query),
          )
          .toList();
      if (rows.isEmpty) continue;
      matches.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 16, 12, 6),
          child: Text(
            group.key,
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
        ),
      );
      matches.add(
        Card(
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              for (final (index, row) in rows.indexed) ...[
                if (index > 0)
                  const Divider(height: 1, indent: 16, endIndent: 16),
                row,
              ],
            ],
          ),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        TextField(
          controller: _input,
          decoration: InputDecoration(
            suffixIcon: query.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Clear settings search',
                    onPressed: () => setState(() {
                      _input.clear();
                      query = '';
                    }),
                    icon: const Icon(Icons.clear),
                  ),
            labelText: 'Search settings',
            prefixIcon: const Icon(Icons.search),
          ),
          onChanged: (v) => setState(() => query = v.trim().toLowerCase()),
        ),
        if (matches.isEmpty)
          const ListTile(title: Text('No matching settings')),
        ...matches,
      ],
    );
  }
}

Icon folderSymbol(DisplayPreferences d, String id) {
  final index = d.number('folderIcon.$id');
  final color = d.number('folderColor.$id');
  return Icon(
    folderIcons[index.clamp(0, folderIcons.length - 1)],
    size: 20,
    color: color == 0 ? null : Color(color),
  );
}

Future<void> styleFolder(
  BuildContext context,
  DisplayPreferences d,
  String id,
) async {
  var icon = d.number('folderIcon.$id');
  var color = d.number('folderColor.$id');
  final save = await showDialog<bool>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, update) => AlertDialog(
        title: const Text('Folder style'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Wrap(
                children: [
                  for (final (i, symbol) in folderIcons.indexed)
                    IconButton(
                      tooltip: 'Folder icon ${i + 1}',
                      isSelected: i == icon,
                      icon: Icon(symbol),
                      onPressed: () => update(() => icon = i),
                    ),
                ],
              ),
              const Divider(),
              Wrap(
                children: [
                  for (final value in accents)
                    IconButton(
                      tooltip: value == 0
                          ? 'Default color'
                          : 'Color #${value.toRadixString(16).substring(2)}',
                      icon: Icon(
                        value == color ? Icons.check_circle : Icons.circle,
                        color: value == 0 ? null : Color(value),
                      ),
                      onPressed: () => update(() => color = value),
                    ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Save'),
          ),
        ],
      ),
    ),
  );
  if (save == true) {
    await d.update({'folderIcon.$id': icon, 'folderColor.$id': color});
  }
}
