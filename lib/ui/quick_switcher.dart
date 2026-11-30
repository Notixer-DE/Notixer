import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/keyboard_shortcuts.dart';

class QuickSwitchEntry {
  QuickSwitchEntry(this.label, this.icon, this.run, {this.detail})
    : searchText = '$label ${detail ?? ''}'.toLowerCase();

  final String label;
  final IconData icon;
  final ShortcutAction run;
  final String? detail;
  final String searchText;
}

class QuickSwitcher extends StatefulWidget {
  const QuickSwitcher({
    super.key,
    required this.commands,
    required this.loadFiles,
    this.label = 'Quick switcher',
    this.hint = 'Find a file or run a command',
    this.emptyMessage = 'No matching files or commands',
  });

  final String label, hint, emptyMessage;

  final List<QuickSwitchEntry> commands;
  final Future<({List<QuickSwitchEntry> recent, List<QuickSwitchEntry> files})>
  Function()
  loadFiles;

  @override
  State<QuickSwitcher> createState() => _QuickSwitcherState();
}

class _QuickSwitcherState extends State<QuickSwitcher> {
  final _scroll = ScrollController();
  List<QuickSwitchEntry> _recent = [], _files = [], _matches = [];
  String _query = '';
  bool _loading = true, _failed = false;
  int _selected = 0;
  static const _rowHeight = 48.0;

  @override
  void initState() {
    super.initState();
    _filter();
    _load();
  }

  Future<void> _load() async {
    try {
      final entries = await widget.loadFiles();
      if (!mounted) return;
      setState(() {
        _recent = entries.recent;
        _files = entries.files;
        _loading = false;
        _filter();
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _failed = true;
          _loading = false;
        });
      }
    }
  }

  void _filter() {
    final words = _query.trim().toLowerCase().split(RegExp(r'\s+'));
    if (_query.trim().isEmpty) {
      _matches = [..._recent, ...widget.commands];
    } else {
      _matches = widget.commands
          .followedBy(_files)
          .where((entry) => words.every(entry.searchText.contains))
          .take(40)
          .toList();
    }
    _selected = 0;
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _move(int delta) {
    if (_matches.isEmpty) return;
    setState(() => _selected = (_selected + delta) % _matches.length);
    if (!_scroll.hasClients) return;
    final top = _selected * _rowHeight;
    final position = _scroll.position;
    if (top < position.pixels) {
      _scroll.jumpTo(top);
    } else if (top + _rowHeight >
        position.pixels + position.viewportDimension) {
      _scroll.jumpTo(
        (top + _rowHeight - position.viewportDimension).clamp(
          0.0,
          position.maxScrollExtent,
        ),
      );
    }
  }

  void _pick() {
    if (_matches.isNotEmpty) Navigator.of(context).pop(_matches[_selected]);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.enter): _pick,
      const SingleActivator(LogicalKeyboardKey.numpadEnter): _pick,
      const SingleActivator(LogicalKeyboardKey.arrowDown): () => _move(1),
      const SingleActivator(LogicalKeyboardKey.arrowUp): () => _move(-1),
      const SingleActivator(LogicalKeyboardKey.escape): () =>
          Navigator.pop(context),
    },
    child: Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 580, maxHeight: 420),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: TextField(
                autofocus: true,
                textInputAction: TextInputAction.go,
                decoration: InputDecoration(
                  labelText: widget.label,
                  hintText: widget.hint,
                  prefixIcon: const Icon(Icons.manage_search),
                ),
                onChanged: (value) => setState(() {
                  _query = value;
                  _filter();
                }),
                onSubmitted: (_) => _pick(),
              ),
            ),
            if (_loading) const LinearProgressIndicator(),
            if (_failed)
              const ListTile(
                title: Text('Could not load files. Commands are available.'),
              ),
            Expanded(
              child: _matches.isEmpty && !_loading
                  ? Center(child: Text(widget.emptyMessage))
                  : ListView.builder(
                      controller: _scroll,
                      itemExtent: _rowHeight,
                      itemCount: _matches.length,
                      itemBuilder: (context, index) {
                        final entry = _matches[index];
                        return ListTile(
                          leading: Icon(entry.icon),
                          title: Text(
                            entry.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: entry.detail == null
                              ? null
                              : Text(entry.detail!),
                          selected: index == _selected,
                          onTap: () => Navigator.of(context).pop(entry),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    ),
  );
}
