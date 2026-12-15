import 'dart:async';
import 'package:flutter/material.dart';
import 'note_picker.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import '../sync/device_pairing.dart';
import 'device_pairing_scanner.dart';
import '../data/keyboard_shortcuts.dart';
import '../data/notebook.dart';
import '../sync/sync_controller.dart';
import '../sync/sync_crypto.dart';
import '../sync/server_remote.dart';
import 'busy_progress.dart';
import 'sync_button.dart';
import 'action_error.dart';

class SyncPage extends StatefulWidget {
  const SyncPage({
    super.key,
    required this.controller,
    this.shortcuts,
    this.hasOpenDocuments = false,
    this.onSaveAndCloseDocuments,
  });
  final SyncController controller;
  final KeyboardShortcuts? shortcuts;
  final bool hasOpenDocuments;
  final Future<bool> Function()? onSaveAndCloseDocuments;
  @override
  State<SyncPage> createState() => _SyncPageState();
}

class _SyncPageState extends State<SyncPage> {
  late final _server = TextEditingController(text: widget.controller.serverUrl);
  final _token = TextEditingController();
  final _key = TextEditingController();
  bool _showKey = false;
  bool _editConnection = false, _closeFailed = false;
  late bool _hasOpenDocuments = widget.hasOpenDocuments;
  bool _allowHttp = false;
  Notebook? _selectedNote;
  bool _validating = false;

  Notebook? get _selection {
    final note = _selectedNote;
    return note != null && widget.controller.includesNote(note) ? note : null;
  }

  Future<void> _editDeviceName() async {
    final sync = widget.controller;
    final initial = await sync.readDeviceName();
    if (!mounted || sync.error != null || !sync.enabled) return;
    var name = initial ?? '';
    final chosen = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Device name'),
        content: TextFormField(
          initialValue: name,
          autofocus: true,
          maxLength: 80,
          decoration: const InputDecoration(
            labelText: 'Name',
            helperText: 'Visible in sync administration and Live Canvas.',
            helperMaxLines: 2,
          ),
          onChanged: (value) => name = value,
          onFieldSubmitted: (_) => Navigator.pop(context, name.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, name.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (chosen != null && mounted) {
      await sync.setDeviceName(chosen.isEmpty ? null : chosen);
    }
  }

  Future<void> _scanPairing() async {
    final sync = widget.controller;
    if (sync.busy) return;
    final pairing = await Navigator.of(context).push<DevicePairing>(
      MaterialPageRoute(builder: (_) => const DevicePairingScanner()),
    );
    if (!mounted || pairing == null) return;
    final form = GlobalKey<FormState>();
    String key = pairing.recoveryKey ?? '';
    final wantsKey = pairing.needsKey && key.isEmpty;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) {
        void submit() {
          if (form.currentState!.validate()) Navigator.pop(context, true);
        }

        return AlertDialog(
          scrollable: true,
          title: const Text('Connect to this sync server?'),
          content: Form(
            key: form,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                SelectableText(pairing.server.origin),
                const SizedBox(height: 8),
                Text(
                  sync.enabled
                      ? 'This will replace the current connection. The next sync merges your local notes with the new account.'
                      : 'The next sync merges your local notes with this account.',
                ),
                if (wantsKey)
                  TextFormField(
                    decoration: const InputDecoration(
                      labelText: 'Recovery key',
                    ),
                    obscureText: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    onChanged: (value) => key = value.trim(),
                    onFieldSubmitted: (_) => submit(),
                    validator: (value) => (value?.trim().isEmpty ?? true)
                        ? 'Enter the existing recovery key.'
                        : null,
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(onPressed: submit, child: const Text('Pair device')),
          ],
        );
      },
    );
    if (!mounted || confirmed != true) return;
    final generated = key.isEmpty;
    if (generated) key = await SyncCrypto.generateRecoveryKey();
    if (!mounted) return;
    await sync.pair(pairing, key);
    if (!mounted) return;
    final connected = sync.error == null;
    if (connected) {
      _server.text = sync.serverUrl;
      _token.clear();
      _key.clear();
      setState(() {
        _allowHttp = false;
        _editConnection = false;
      });
    }
    if (generated) {
      await _showKeyDialog(
        key,
        title: 'Back up your recovery key',
        message: connected
            ? 'Store this key somewhere safe. You can also find it later in Sync settings.'
            : 'Pairing did not finish. Keep this key in case the server registered it, then generate a new pairing code.',
      );
    }
  }

  Future<void> _copyKey(String key, BuildContext dialogContext) async {
    await Clipboard.setData(ClipboardData(text: key));
    if (dialogContext.mounted) {
      ScaffoldMessenger.of(
        dialogContext,
      ).showSnackBar(const SnackBar(content: Text('Recovery key copied.')));
    }
  }

  Future<void> _showKeyDialog(
    String key, {
    required String title,
    required String message,
  }) => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: Text(title),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(message),
          const SizedBox(height: 12),
          SelectableText(key),
        ],
      ),
      actions: [
        TextButton.icon(
          onPressed: () => _copyKey(key, context),
          icon: const Icon(Icons.copy),
          label: const Text('Copy recovery key'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    ),
  );

  Future<void> _revealSavedKey() async {
    try {
      final key = await widget.controller.recoveryKey();
      if (!mounted) return;
      if (key == null) {
        throw const FormatException('There is no recovery key on this device.');
      }
      await _showKeyDialog(
        key,
        title: 'Keep your recovery key safe',
        message:
            'This key unlocks your library. Keep it private and store a copy outside this device.',
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not read the recovery key from the keychain.'),
        ),
      );
    }
  }

  Future<void> _saveAndCloseDocuments() async {
    final close = widget.onSaveAndCloseDocuments;
    if (close == null || _validating) return;
    setState(() {
      _validating = true;
      _closeFailed = false;
    });
    try {
      final closed = await close();
      if (mounted) {
        setState(() {
          _hasOpenDocuments = !closed;
          _closeFailed = !closed;
        });
      }
    } finally {
      if (mounted) setState(() => _validating = false);
    }
  }

  Future<void> _synchronize() async {
    final sync = widget.controller;
    if (_validating || sync.busy || _hasOpenDocuments) return;
    setState(() => _validating = true);
    try {
      final noteId = _selection?.id;
      if (noteId != null) {
        final selected = (await sync.repository.list()).where(
          (n) => n.id == noteId && sync.includesNote(n),
        );
        if (!mounted) return;
        if (selected.isEmpty) {
          setState(() => _selectedNote = null);
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'The selected note no longer exists. Please check the sync selection again.',
              ),
            ),
          );
          return;
        }
        setState(() => _selectedNote = selected.single);
      }
      unawaited(sync.synchronize(noteId: noteId));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(actionErrorMessage(e))));
      }
    } finally {
      if (mounted) setState(() => _validating = false);
    }
  }

  Future<void> _chooseNote() async {
    try {
      final sync = widget.controller;
      final notes = (await sync.repository.list())
          .where(sync.includesNote)
          .toList();
      if (!mounted) return;
      final selected = await showNotePicker(
        context,
        title: 'Select a single note',
        notes: notes,
      );
      if (!mounted || selected == null) return;
      setState(() => _selectedNote = selected);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not load the note list. Please try again.'),
        ),
      );
    }
  }

  Future<void> _setHttpAllowed(bool value) async {
    if (!value) {
      setState(() => _allowHttp = false);
      return;
    }
    final address = _server.text;
    Uri server;
    try {
      server = validateServerUrl(address, allowInsecureHttp: true);
    } catch (_) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('First enter a valid server address without a path.'),
        ),
      );
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Allow HTTP without transport security?'),
        content: Text(
          '${server.origin} does not use TLS. The device access token '
          'and connection metadata can be read or modified in transit. '
          'A stolen token can provide access to your server account. '
          'Note contents remain end-to-end encrypted; this does not replace HTTPS. '
          'Use only on trusted networks you have deliberately chosen.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Allow HTTP anyway'),
          ),
        ],
      ),
    );
    if (mounted && address == _server.text && confirmed == true) {
      setState(() => _allowHttp = true);
    }
  }

  @override
  void dispose() {
    _server.dispose();
    _token.dispose();
    _key.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Focus(
    autofocus: widget.shortcuts != null,
    onKeyEvent: (_, event) {
      if (ModalRoute.of(context)?.isCurrent != true ||
          !widget.controller.enabled ||
          widget.shortcuts?.match(event) != AppShortcut.syncNow) {
        return KeyEventResult.ignored;
      }
      unawaited(_synchronize());
      return KeyEventResult.handled;
    },
    child: _buildSyncPage(),
  );

  Widget _buildSyncPage() => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final sync = widget.controller;
      final selection = _selection;
      return AbsorbPointer(
        absorbing: _validating && !sync.canCancel,
        child: PopScope(
          canPop: (!sync.busy || sync.canCancel) && !_validating,
          child: Scaffold(
            appBar: AppBar(
              title: const Text('Sync settings'),
              automaticallyImplyLeading: !sync.busy || sync.canCancel,
              actions: [
                if (sync.canCancel)
                  IconButton(
                    tooltip: 'Cancel sync',
                    onPressed: sync.cancelSync,
                    icon: const Icon(Icons.stop_circle_outlined),
                  ),
              ],
            ),
            body: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 680),
                child: ListView(
                  padding: const EdgeInsets.all(24),
                  children: [
                    Card(
                      color: sync.offline
                          ? Theme.of(context).colorScheme.errorContainer
                          : Theme.of(
                              context,
                            ).colorScheme.surfaceContainerHighest,
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  sync.offline
                                      ? Icons.cloud_off_outlined
                                      : sync.enabled
                                      ? Icons.cloud_done_outlined
                                      : Icons.cloud_outlined,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    sync.offline
                                        ? 'Offline'
                                        : sync.enabled
                                        ? 'Connected'
                                        : 'Not connected',
                                    style: Theme.of(
                                      context,
                                    ).textTheme.titleLarge,
                                  ),
                                ),
                              ],
                            ),
                            if (sync.enabled) Text(sync.serverUrl),
                            const SizedBox(height: 12),
                            Semantics(
                              liveRegion: true,
                              child: Text(sync.error ?? sync.status),
                            ),
                            if (sync.offline)
                              const Text('Local files remain available.'),
                            SyncDetails(controller: sync),
                            if (sync.busy && sync.totalFiles > 0)
                              LinearProgressIndicator(
                                value: (sync.currentFile / sync.totalFiles)
                                    .clamp(0, 1),
                              )
                            else
                              BusyProgress(busy: sync.busy || _validating),
                            if (sync.canCancel)
                              OutlinedButton.icon(
                                onPressed: sync.cancelSync,
                                icon: const Icon(Icons.stop_circle_outlined),
                                label: const Text('Stop transfer'),
                              ),
                          ],
                        ),
                      ),
                    ),
                    if (sync.enabled) ...[
                      const SizedBox(height: 12),
                      if (sync.warnsAboutHttp)
                        Material(
                          color: Theme.of(context).colorScheme.errorContainer,
                          borderRadius: BorderRadius.circular(12),
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'HTTP active – connection without TLS',
                                  style: TextStyle(fontWeight: FontWeight.bold),
                                ),
                                Text(sync.serverUrl),
                                const Text(
                                  'The access token is unprotected in transit. End-to-end encryption only protects note contents.',
                                ),
                                TextButton(
                                  onPressed: sync.busy
                                      ? null
                                      : sync.disableHttp,
                                  child: const Text('Disable HTTP connection'),
                                ),
                              ],
                            ),
                          ),
                        ),
                      if (_hasOpenDocuments) ...[
                        const ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.info_outline),
                          title: Text(
                            'Save and close open tabs to sync manually.',
                          ),
                        ),
                        if (widget.onSaveAndCloseDocuments != null)
                          OutlinedButton.icon(
                            onPressed: sync.busy
                                ? null
                                : _saveAndCloseDocuments,
                            icon: const Icon(Icons.tab_unselected),
                            label: const Text('Save and close all tabs'),
                          ),
                        if (_closeFailed)
                          Text(
                            'Could not save all open documents. The tabs are still open.',
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                            ),
                          ),
                      ] else ...[
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Sync note (optional)'),
                          subtitle: Text(
                            selection?.title ??
                                (sync.settingsSync
                                    ? 'Entire library, templates and preferences'
                                    : sync.pdfPageSync
                                    ? 'Entire library, templates and PDF page positions'
                                    : 'Entire library and templates'),
                          ),
                          onTap: sync.busy ? null : _chooseNote,
                          trailing: selection == null
                              ? const Icon(Icons.chevron_right)
                              : IconButton(
                                  tooltip: 'Clear selection',
                                  onPressed: sync.busy
                                      ? null
                                      : () => setState(
                                          () => _selectedNote = null,
                                        ),
                                  icon: const Icon(Icons.clear),
                                ),
                        ),
                        FilledButton.icon(
                          onPressed: sync.busy ? null : _synchronize,
                          icon: const Icon(Icons.sync),
                          label: Text(
                            selection == null
                                ? 'Sync now'
                                : 'Sync selected note',
                          ),
                        ),
                      ],
                      ListTile(
                        leading: const Icon(Icons.devices_outlined),
                        title: const Text('Device name'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: sync.busy ? null : _editDeviceName,
                      ),
                      SwitchListTile.adaptive(
                        title: const Text('Automatic sync'),
                        subtitle: const Text(
                          'At startup and after changes in the library. Open notes sync after closing.',
                        ),
                        value: sync.automatic,
                        onChanged: sync.busy ? null : sync.setAutomatic,
                      ),
                      SwitchListTile.adaptive(
                        title: const Text('Sync settings on this device'),
                        subtitle: const Text(
                          'Includes pen presets, drawing and display preferences, Markdown scroll positions, keyboard shortcuts and journal preferences. Files, tasks, folders, templates and saved views sync independently.',
                        ),
                        value: sync.settingsSync,
                        onChanged: sync.busy || _validating
                            ? null
                            : sync.setSettingsSync,
                      ),
                      SwitchListTile.adaptive(
                        title: const Text('Sync last opened PDF page'),
                        subtitle: const Text(
                          'Resume each PDF on the same page across devices. This can be enabled separately from settings sync.',
                        ),
                        value: sync.pdfPageSync,
                        onChanged: sync.busy || _validating
                            ? null
                            : sync.setPdfPageSync,
                      ),
                      TextButton(
                        onPressed: sync.busy ? null : _revealSavedKey,
                        child: const Text('Show recovery key'),
                      ),
                      TextButton(
                        onPressed: sync.busy
                            ? null
                            : () async {
                                final confirmed = await showDialog<bool>(
                                  context: context,
                                  builder: (context) => AlertDialog(
                                    scrollable: true,
                                    title: const Text('Remove device key?'),
                                    content: const Text(
                                      'Credentials and the recovery key will be removed from this device\'s keychain. '
                                      'Only continue if the recovery key is safely backed up or available on another device.',
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () =>
                                            Navigator.pop(context, false),
                                        child: const Text('Cancel'),
                                      ),
                                      FilledButton(
                                        style: FilledButton.styleFrom(
                                          backgroundColor: Theme.of(
                                            context,
                                          ).colorScheme.error,
                                          foregroundColor: Theme.of(
                                            context,
                                          ).colorScheme.onError,
                                        ),
                                        onPressed: () =>
                                            Navigator.pop(context, true),
                                        child: const Text(
                                          'Key backed up, disconnect',
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                                if (confirmed == true) {
                                  await sync.disconnect();
                                  if (mounted && !sync.enabled) {
                                    setState(() {
                                      _selectedNote = null;
                                    });
                                  }
                                }
                              },
                        child: const Text('Disconnect this device'),
                      ),
                    ],
                    if (sync.enabled)
                      TextButton(
                        onPressed: sync.busy
                            ? null
                            : () => setState(
                                () => _editConnection = !_editConnection,
                              ),
                        child: Text(
                          _editConnection
                              ? 'Hide connection setup'
                              : 'Set up a different connection',
                        ),
                      ),
                    if (!sync.enabled || _editConnection) ...[
                      const Divider(height: 28),
                      if (switch (defaultTargetPlatform) {
                        TargetPlatform.android ||
                        TargetPlatform.iOS ||
                        TargetPlatform.macOS => true,
                        _ => false,
                      }) ...[
                        const SizedBox(height: 12),
                        OutlinedButton.icon(
                          onPressed: sync.busy ? null : _scanPairing,
                          icon: const Icon(Icons.qr_code_scanner),
                          label: const Text('Scan pairing QR code'),
                        ),
                        const SizedBox(height: 8),
                      ],
                      TextField(
                        controller: _server,
                        enabled: !sync.busy,
                        keyboardType: TextInputType.url,
                        autocorrect: false,
                        onChanged: (_) => setState(() => _allowHttp = false),
                        decoration: const InputDecoration(
                          labelText: 'Server address',
                          hintText: 'https://sync.example.org',
                        ),
                      ),
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Allow HTTP for this new connection'),
                        subtitle: const Text(
                          'Insecure: requires explicit confirmation. HTTPS is recommended. Confirm again if the server address changes. HTTP remains available on localhost.',
                        ),
                        value: _allowHttp,
                        onChanged:
                            sync.busy ||
                                Uri.tryParse(_server.text.trim())?.scheme !=
                                    'http'
                            ? null
                            : _setHttpAllowed,
                      ),
                      TextField(
                        controller: _token,
                        enabled: !sync.busy,
                        obscureText: true,
                        autocorrect: false,
                        enableSuggestions: false,
                        decoration: const InputDecoration(
                          labelText: 'Device access token',
                        ),
                      ),
                      TextField(
                        controller: _key,
                        enabled: !sync.busy,
                        obscureText: !_showKey,
                        autocorrect: false,
                        enableSuggestions: false,
                        decoration: InputDecoration(
                          labelText: 'Recovery key',
                          suffixIcon: IconButton(
                            tooltip: _showKey
                                ? 'Hide recovery key'
                                : 'Show recovery key',
                            onPressed: () =>
                                setState(() => _showKey = !_showKey),
                            icon: Icon(
                              _showKey
                                  ? Icons.visibility_off
                                  : Icons.visibility,
                            ),
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: sync.busy
                            ? null
                            : () async {
                                final key =
                                    await SyncCrypto.generateRecoveryKey();
                                if (!mounted) return;
                                setState(() {
                                  _key.text = key;
                                  _showKey = true;
                                });
                              },
                        child: const Text('Generate key for a new account'),
                      ),
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: sync.busy
                            ? null
                            : () async {
                                final confirmed = await showDialog<bool>(
                                  context: context,
                                  builder: (context) => AlertDialog(
                                    scrollable: true,
                                    title: const Text(
                                      'Recovery key backed up?',
                                    ),
                                    content: const Text(
                                      'Without this key or a configured device, your notes cannot be recovered. '
                                      'Store it safely outside this device. The server operator cannot reset it. '
                                      'The next sync will merge all local notes with this server account.',
                                    ),
                                    actions: [
                                      if (_key.text.trim().isNotEmpty)
                                        TextButton(
                                          onPressed: () => _copyKey(
                                            _key.text.trim(),
                                            context,
                                          ),
                                          child: const Text(
                                            'Copy recovery key',
                                          ),
                                        ),
                                      TextButton(
                                        onPressed: () =>
                                            Navigator.pop(context, false),
                                        child: const Text('Back'),
                                      ),
                                      FilledButton(
                                        onPressed: () =>
                                            Navigator.pop(context, true),
                                        child: const Text('Safely saved'),
                                      ),
                                    ],
                                  ),
                                );
                                if (confirmed != true || !mounted) return;
                                await sync.connect(
                                  _server.text,
                                  _token.text,
                                  _key.text,
                                  allowHttp: _allowHttp,
                                );
                                if (mounted && sync.error == null) {
                                  _token.clear();
                                  _key.clear();
                                  setState(() {
                                    _allowHttp = false;
                                    _editConnection = false;
                                  });
                                }
                              },
                        child: const Text('Connect to server'),
                      ),
                    ],
                    const ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      title: Text('How syncing and recovery work'),
                      children: [
                        ListTile(
                          title: Text('End-to-end encrypted sync'),
                          subtitle: Text(
                            'Your files remain available offline. The server can see technical identifiers, sizes and access times.',
                          ),
                        ),
                        ListTile(
                          title: Text('Device access and recovery'),
                          subtitle: Text(
                            'Use a separate access token per device and the same recovery key for one account. Generate a new key only for an empty account.',
                          ),
                        ),
                        ListTile(
                          title: Text('Switching servers'),
                          subtitle: Text(
                            'Export local Notixer archives before switching. Notixer preserves concurrent changes as conflict copies.',
                          ),
                        ),
                        ListTile(
                          title: Text('Automatic sync'),
                          subtitle: Text(
                            'The file selection applies to manual sync. Automatic sync follows the library and open tabs sync after closing.',
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
