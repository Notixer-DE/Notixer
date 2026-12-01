import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../sync/sync_controller.dart';
import '../data/notebook.dart';
import 'live_sessions.dart';
import 'live_viewer_page.dart';

/// Shared workspace notice, including when a desktop editor tab is open.
class DesktopLiveBroadcasts extends StatefulWidget {
  const DesktopLiveBroadcasts({super.key, required this.sync, this.onSaved});
  final SyncController sync;
  final ValueChanged<Notebook>? onSaved;

  @override
  State<DesktopLiveBroadcasts> createState() => _DesktopLiveBroadcastsState();
}

class _DesktopLiveBroadcastsState extends State<DesktopLiveBroadcasts> {
  final _client = http.Client();
  Timer? _timer;
  late final AppLifecycleListener _lifecycle;
  bool _foreground = true;
  bool get _canPoll =>
      mounted && _foreground && !_opening && widget.sync.enabled;
  LiveCredentials? _credentials;
  List<ActiveLiveSession> _sessions = [];
  bool _checking = false, _opening = false;

  @override
  void initState() {
    super.initState();
    _foreground = _isForeground(WidgetsBinding.instance.lifecycleState);
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        _foreground = _isForeground(state);
        _syncChanged();
      },
    );
    widget.sync.addListener(_syncChanged);
    _syncChanged();
  }

  static bool _isForeground(AppLifecycleState? state) =>
      state == null ||
      state == AppLifecycleState.resumed ||
      state == AppLifecycleState.inactive;

  @override
  void didUpdateWidget(DesktopLiveBroadcasts oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sync == widget.sync) return;
    oldWidget.sync.removeListener(_syncChanged);
    widget.sync.addListener(_syncChanged);
    _update(null, []);
    _syncChanged();
  }

  void _syncChanged() {
    if (_canPoll) {
      if (_timer == null) {
        _timer = Timer.periodic(const Duration(seconds: 5), (_) => _check());
        unawaited(_check());
      }
    } else {
      _timer?.cancel();
      _timer = null;
      if (mounted && !widget.sync.enabled) _update(null, []);
    }
  }

  Future<void> _check() async {
    if (_checking || !_canPoll) return;
    _checking = true;
    try {
      final credentials = await widget.sync.liveCredentials();
      if (!_canPoll || credentials == null) return;
      if (_credentials != credentials) _update(credentials, []);
      final sessions = await LiveSessions(
        credentials,
        client: _client,
      ).active();
      if (_canPoll &&
          await widget.sync.liveCredentials() == credentials &&
          _canPoll) {
        _update(credentials, sessions);
      }
    } catch (_) {
      if (_canPoll) _update(null, []);
    } finally {
      _checking = false;
    }
  }

  void _update(LiveCredentials? credentials, List<ActiveLiveSession> sessions) {
    _credentials = credentials;
    if (!listEquals(_sessions, sessions)) setState(() => _sessions = sessions);
  }

  String _deviceLabel(ActiveLiveSession session) =>
      session.hostName ?? 'Device ${session.device.split('-').first}';

  Future<void> _watch() async {
    if (_opening) return;
    _opening = true;
    _syncChanged();
    final sessions = _sessions;
    final credentials = _credentials;
    try {
      if (credentials == null || sessions.isEmpty) return;
      final id = sessions.length == 1
          ? sessions.single.id
          : await showDialog<String>(
              context: context,
              builder: (context) => SimpleDialog(
                title: const Text('Live Canvases'),
                children: [
                  for (final session in sessions)
                    SimpleDialogOption(
                      onPressed: () => Navigator.pop(context, session.id),
                      child: Text(
                        '${_deviceLabel(session)} · ${session.id.substring(0, 6)}',
                      ),
                    ),
                ],
              ),
            );
      if (id == null || !mounted) return;
      if (await widget.sync.liveCredentials() != credentials || !mounted) {
        return;
      }
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => LiveViewerPage(
            repository: widget.sync.repository,
            onSaved: widget.onSaved,
            join: () async => (
              channel: await LiveSessions(credentials).channel(id),
              token: credentials.token,
            ),
          ),
        ),
      );
    } finally {
      _opening = false;
      if (mounted) _syncChanged();
    }
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    widget.sync.removeListener(_syncChanged);
    _timer?.cancel();
    _client.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_sessions.isEmpty) return const SizedBox.shrink();
    return Material(
      color: Theme.of(context).colorScheme.secondaryContainer,
      child: SafeArea(
        bottom: false,
        child: ListTile(
          dense: true,
          leading: const Icon(Icons.cast_connected),
          title: Text(
            _sessions.length == 1
                ? 'Live Canvas from ${_deviceLabel(_sessions.single)}'
                : '${_sessions.length} Live Canvases are being shared',
          ),
          trailing: FilledButton.tonal(
            onPressed: _watch,
            child: const Text('Watch live'),
          ),
        ),
      ),
    );
  }
}
