import 'dart:async';
import 'dart:io' show WebSocketException;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../data/notebook.dart';
import 'live_canvas.dart';
import 'live_canvas_storage.dart';
import 'live_channel.dart';

class LiveViewerPage extends StatefulWidget {
  const LiveViewerPage({
    super.key,
    required this.join,
    this.repository,
    this.onSaved,
  });
  final LocalNotebookRepository? repository;
  final ValueChanged<Notebook>? onSaved;
  final Future<({LiveChannel channel, String token})> Function() join;

  @override
  State<LiveViewerPage> createState() => _LiveViewerPageState();
}

class _LiveViewerPageState extends State<LiveViewerPage> {
  final _model = LiveCanvasModel();
  final _snapshot = LiveSnapshotAssembly();
  WebSocketChannel? _socket;
  StreamSubscription<void>? _subscription;
  Timer? _retry, _snapshotTimeout;
  late ({LiveChannel channel, String token}) _access;
  bool _presentation = false;
  int? _sequence;
  bool _waitingForSnapshot = true;
  int _attempts = 0;
  bool _finished = true;
  String _status = 'Connecting…';
  Notebook? _saved;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    unawaited(_prepare());
  }

  Future<void> _prepare() async {
    if (!_finished) return;
    setState(() {
      _finished = false;
      _attempts = 0;
      _sequence = null;
      _status = 'Connecting…';
    });
    try {
      _access = await widget.join();
      if (mounted) await _connect();
    } catch (_) {
      if (mounted) _end('Could not open this Live Canvas.');
    }
  }

  Future<void> _connect() async {
    try {
      final socket = await _access.channel.join(
        'account-viewer',
        _access.token,
      );
      if (!mounted || _finished) {
        await socket.sink.close();
        return;
      }
      _socket = socket;
      _waitingForSnapshot = true;
      _waitForSnapshot(socket);
      _subscription = socket.stream
          .asyncMap<void>((message) async {
            if (_socket != socket || !mounted) return;
            switch (message) {
              case 'joined':
                setState(() => _status = 'Waiting for the drawing…');
                return;
              case 'resync':
                _waitingForSnapshot = true;
                _snapshot.reset();
                _waitForSnapshot(socket);
                _model.cancel(send: false);
                _model.pointLaser(null, send: false);
                setState(() => _status = 'Recovering the drawing…');
                return;
              case 'host-offline':
                _waitingForSnapshot = true;
                _snapshot.reset();
                _waitForSnapshot(socket);
                _model.cancel(send: false);
                _model.pointLaser(null, send: false);
                setState(() => _status = 'Waiting for the host to reconnect…');
                return;
              case 'ended':
                _end('The host ended sharing.');
                return;
              case 'denied':
                _end('This broadcast is unavailable for your device.');
                return;
            }
            var event = await _access.channel.decode(message);
            if (_socket != socket || !mounted) return;
            if (event['type'] == 'snapshot-part') {
              if (_waitingForSnapshot) _waitForSnapshot(socket);
              final complete = await _snapshot.accept(event);
              if (complete == null || _socket != socket || !mounted) return;
              event = complete;
            }
            final sequence = event['seq'] as int;
            final previous = _sequence;
            if (event['type'] == 'snapshot') {
              if (previous != null &&
                  (sequence < previous ||
                      (sequence == previous && !_waitingForSnapshot))) {
                return;
              }
              _snapshot.reset();
              _model.receive(event);
              _sequence = sequence;
              _waitingForSnapshot = false;
              _snapshotTimeout?.cancel();
              _attempts = 0;
              setState(() => _status = 'Live');
            } else if (!_waitingForSnapshot && previous != null) {
              if (sequence != previous + 1) {
                throw StateError('Live Canvas sequence gap.');
              }
              _model.receive(event);
              _sequence = sequence;
            }
          })
          .listen(
            (_) {},
            onError: (Object _) => _lost(socket),
            onDone: () => _lost(socket),
          );
    } on WebSocketException catch (error) {
      if (!mounted) return;
      if (error.httpStatusCode == 404 || error.httpStatusCode == 410) {
        _end('The Live Canvas broadcast ended or no longer exists.');
      } else {
        _lost(null);
      }
    } catch (_) {
      _lost(null);
    }
  }

  void _waitForSnapshot(WebSocketChannel socket) {
    _snapshotTimeout?.cancel();
    _snapshotTimeout = Timer(const Duration(seconds: 30), () => _lost(socket));
  }

  void _lost(WebSocketChannel? socket) {
    if (_socket != socket || !mounted || _finished) return;
    _closeConnection();
    _model.cancel(send: false);
    _model.pointLaser(null, send: false);
    if (++_attempts > 12) {
      _end('The Live Canvas broadcast is unavailable or has expired.');
      return;
    }
    setState(() => _status = 'Reconnecting…');
    _retry?.cancel();
    _retry = Timer(Duration(seconds: _attempts > 4 ? 8 : 2), _connect);
  }

  void _end(String status) {
    _finished = true;
    _retry?.cancel();
    _closeConnection();
    _model.cancel(send: false);
    _model.pointLaser(null, send: false);
    if (mounted) setState(() => _status = status);
  }

  void _closeConnection() {
    final socket = _socket;
    _socket = null;
    final subscription = _subscription;
    _subscription = null;
    _snapshotTimeout?.cancel();
    _snapshot.reset();
    if (subscription != null) unawaited(subscription.cancel());
    if (socket != null) unawaited(socket.sink.close());
  }

  Future<void> _save() async {
    final repository = widget.repository;
    if (_saving || repository == null || _sequence == null) return;
    setState(() => _saving = true);
    final now = DateTime.now();
    final date = MaterialLocalizations.of(context).formatShortDate(now);
    try {
      final note = await saveLiveCanvas(
        repository,
        _model,
        now: now,
        date: date,
        existing: _saved,
      );
      _saved = note;
      widget.onSaved?.call(note);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Saved to your library')));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not save the canvas: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _fullscreen() => setState(() => _presentation = !_presentation);

  @override
  void dispose() {
    _retry?.cancel();
    _closeConnection();
    _model.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.escape): () {
        if (_presentation) setState(() => _presentation = false);
      },
    },
    child: Focus(
      autofocus: true,
      child: Scaffold(
        appBar: _presentation
            ? null
            : AppBar(
                title: const Text('Live Canvas'),
                actions: [
                  if (widget.repository != null)
                    IconButton(
                      tooltip: 'Save to library',
                      icon: const Icon(Icons.save_outlined),
                      onPressed: _sequence == null || _saving ? null : _save,
                    ),
                  IconButton(
                    tooltip: 'Presentation mode',
                    icon: const Icon(Icons.fullscreen),
                    onPressed: _fullscreen,
                  ),
                ],
              ),
        body: SafeArea(
          child: Column(
            children: [
              if (!_presentation || _status != 'Live')
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: Semantics(liveRegion: true, child: Text(_status)),
                ),
              if (_finished)
                TextButton(onPressed: _prepare, child: const Text('Retry')),
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    LiveCanvasSurface(model: _model),
                    if (_presentation)
                      Positioned(
                        top: 8,
                        right: 8,
                        child: IconButton.filledTonal(
                          tooltip: 'Exit presentation mode',
                          icon: const Icon(Icons.fullscreen_exit),
                          onPressed: _fullscreen,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
