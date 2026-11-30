import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/keyboard_shortcuts.dart';
import 'busy_progress.dart';
import 'action_error.dart';

class KeyboardSettingsPage extends StatefulWidget {
  const KeyboardSettingsPage({super.key, required this.shortcuts});

  final KeyboardShortcuts shortcuts;

  @override
  State<KeyboardSettingsPage> createState() => _KeyboardSettingsPageState();
}

enum _ShortcutMenu { reset, unassign }

class _KeyboardSettingsPageState extends State<KeyboardSettingsPage> {
  bool _saving = false;
  String? _error;
  String _query = '';

  bool _matches(AppShortcut action) {
    final label = widget.shortcuts.displayLabel(action);
    return '${action.label} ${action.section.label} $label'
        .toLowerCase()
        .contains(_query);
  }

  Future<void> _save(Future<void> Function() action) async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) {
        setState(
          () =>
              _error = 'Could not save shortcuts. ${actionErrorMessage(error)}',
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _edit(AppShortcut action) async {
    SingleActivator? candidate;
    String? error;
    final binding = await showDialog<SingleActivator>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => Focus(
          autofocus: true,
          onKeyEvent: (_, event) {
            if (event is! KeyDownEvent) return KeyEventResult.ignored;
            final keyboard = HardwareKeyboard.instance;
            final key = event.logicalKey;
            if (KeyboardShortcuts.isModifier(key)) {
              return KeyEventResult.handled;
            }
            final modified =
                keyboard.isControlPressed ||
                keyboard.isAltPressed ||
                keyboard.isMetaPressed;
            if (!modified &&
                (key == LogicalKeyboardKey.escape ||
                    key == LogicalKeyboardKey.tab ||
                    key == LogicalKeyboardKey.enter ||
                    key == LogicalKeyboardKey.space)) {
              return KeyEventResult.ignored;
            }
            final next = SingleActivator(
              key,
              control: keyboard.isControlPressed,
              alt: keyboard.isAltPressed,
              shift: keyboard.isShiftPressed,
              meta: keyboard.isMetaPressed,
              includeRepeats: false,
            );
            update(() {
              candidate = next;
              error = widget.shortcuts.validate(action, next);
            });
            return KeyEventResult.handled;
          },
          child: AlertDialog(
            scrollable: true,
            title: Text(action.label),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(candidate?.label ?? 'Press a shortcut'),
                if (error != null)
                  Text(
                    error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: candidate == null || error != null
                    ? null
                    : () => Navigator.pop(context, candidate),
                child: const Text('Save'),
              ),
            ],
          ),
        ),
      ),
    );
    if (mounted && binding != null) {
      await _save(() => widget.shortcuts.assign(action, binding));
    }
  }

  Future<void> _restoreDefaults() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Restore default shortcuts?'),
        content: const Text('This removes all custom keyboard shortcuts.'),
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
            child: const Text('Restore defaults'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) await _save(widget.shortcuts.reset);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Keyboard shortcuts')),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600),
          child: ListenableBuilder(
            listenable: widget.shortcuts,
            builder: (context, _) => ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text(
                  'Keyboard shortcuts',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const Text(
                  'Select an action, then press the keys you want to use.',
                ),
                const SizedBox(height: 8),
                TextField(
                  decoration: const InputDecoration(
                    labelText: 'Find a shortcut',
                    prefixIcon: Icon(Icons.search),
                  ),
                  onChanged: (value) =>
                      setState(() => _query = value.trim().toLowerCase()),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton(
                    onPressed: _saving ? null : _restoreDefaults,
                    child: const Text('Restore defaults'),
                  ),
                ),
                BusyProgress(busy: _saving),
                if (_error != null)
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                if (!AppShortcut.values.any(_matches))
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('No matching shortcuts'),
                  ),
                for (final section in ShortcutSection.values)
                  if (AppShortcut.values.any(
                    (action) => action.section == section && _matches(action),
                  )) ...[
                    const Divider(),
                    Text(
                      section.label,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    for (final action in AppShortcut.values.where(
                      (action) => action.section == section && _matches(action),
                    ))
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(action.label),
                        subtitle: Text(
                          widget.shortcuts[action] == null
                              ? 'Unassigned'
                              : widget.shortcuts.displayLabel(action),
                        ),
                        trailing: PopupMenuButton<_ShortcutMenu>(
                          tooltip: 'Options for ${action.label}',
                          enabled: !_saving,
                          onSelected: (option) => _save(
                            () => switch (option) {
                              _ShortcutMenu.reset =>
                                widget.shortcuts.resetAction(action),
                              _ShortcutMenu.unassign =>
                                widget.shortcuts.unassign(action),
                            },
                          ),
                          itemBuilder: (_) => [
                            const PopupMenuItem(
                              value: _ShortcutMenu.reset,
                              child: Text('Restore default shortcut'),
                            ),
                            PopupMenuItem(
                              value: _ShortcutMenu.unassign,
                              enabled: widget.shortcuts[action] != null,
                              child: const Text('Remove shortcut'),
                            ),
                          ],
                        ),
                        enabled: !_saving,
                        onTap: () => _edit(action),
                      ),
                  ],
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
