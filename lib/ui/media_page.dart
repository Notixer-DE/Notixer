import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../data/file_gateway.dart';
import '../data/keyboard_shortcuts.dart';
import '../data/media.dart';
import '../data/media_gateway.dart';
import '../data/notebook.dart';
import 'document_tab.dart';
import 'organize_dialog.dart';
import 'workspace_chrome.dart';
import 'busy_progress.dart';

class MediaPage extends StatefulWidget {
  const MediaPage({
    super.key,
    required this.name,
    required this.bytes,
    required this.format,
    this.note,
    this.repository,
    this.tabController,
    this.onLibrary,
    this.onDeleted,
    this.fullResolutionImage = false,
    this.embedded = false,
  });
  final String name;
  final Uint8List bytes;
  final MediaFormat format;
  final bool fullResolutionImage, embedded;
  final Notebook? note;
  final LocalNotebookRepository? repository;
  final DocumentTabController? tabController;
  final Future<void> Function()? onLibrary;
  final Future<void> Function(Notebook)? onDeleted;
  @override
  State<MediaPage> createState() => _MediaPageState();
}

class _MediaPageState extends State<MediaPage> {
  final _owner = LocalNotebookRepository.newId();
  bool _busy = false, _playing = false, _loaded = false;
  int _playRequest = 0;
  int _position = 0, _duration = 0, _seekRequest = 0;
  bool _dragging = false, _polling = false;
  DateTime? _seekDeadline;
  String? _error;
  Timer? _timer;
  late String _name = widget.name;
  late Notebook? _note = widget.note;
  @override
  void initState() {
    super.initState();
    if (widget.tabController case final tab?) {
      tab.attach(this, save: () async => true, pause: _pause);
      tab.commandFor = (action) => switch (action) {
        AppShortcut.export => _export,
        AppShortcut.mediaPlay when widget.format.kind != 'image' => _play,
        _ => null,
      };
      if (widget.repository case final repository?) {
        tab.refreshMetadata = () async {
          final notes = await repository.list();
          if (!mounted) return;
          for (final note in notes) {
            if (note.id == _note?.id) {
              _updateNote(note);
              return;
            }
          }
        };
      }
    }
  }

  void _trackPlayback() {
    _timer ??= Timer.periodic(
      const Duration(milliseconds: 500),
      (_) => unawaited(_pollPlayback()),
    );
  }

  Future<void> _pollPlayback() async {
    if (_polling || !_loaded || !mounted) return;
    final request = _seekRequest;
    _polling = true;
    try {
      final status = await MediaGateway.channel
          .invokeMapMethod<String, dynamic>('status');
      if (!mounted || status == null) return;
      if (status['owner'] != _owner) {
        _timer?.cancel();
        _timer = null;
        setState(() {
          _loaded = false;
          _playing = false;
          _dragging = false;
          _seekDeadline = null;
          _position = 0;
          _duration = 0;
        });
        return;
      }
      final position = status['position'] as int;
      final duration = status['duration'] as int;
      final playing = status['playing'] as bool;
      final deadline = _seekDeadline;
      final settled =
          deadline == null ||
          DateTime.now().isAfter(deadline) ||
          (status['seeking'] != true && (position - _position).abs() < 750);
      final updatePosition = !_dragging && request == _seekRequest && settled;
      if (duration != _duration ||
          playing != _playing ||
          (updatePosition && (position != _position || deadline != null))) {
        setState(() {
          if (updatePosition) {
            _position = position;
            _seekDeadline = null;
          }
          _duration = duration;
          _playing = playing;
        });
      }
    } catch (_) {
      // Playback can be stopped when Android backgrounds the app.
    } finally {
      _polling = false;
    }
  }

  void _showSeekPosition(double value) {
    setState(() {
      _dragging = true;
      _position = value.round();
    });
  }

  Future<void> _seek(double value) async {
    final request = ++_seekRequest;
    setState(() {
      _dragging = false;
      _position = value.round();
      _seekDeadline = DateTime.now().add(const Duration(seconds: 2));
    });
    try {
      await MediaGateway.channel.invokeMethod<void>('seek', {
        'position': value.round(),
        'owner': _owner,
      });
    } catch (error) {
      if (mounted && request == _seekRequest) {
        setState(() {
          _error = '$error';
          _seekDeadline = null;
        });
      }
    }
  }

  void _pause() {
    _playRequest++;
    if (mounted && _playing) setState(() => _playing = false);
    if (Platform.isAndroid && widget.format.kind == 'audio') {
      unawaited(
        MediaGateway.channel
            .invokeMethod<void>('pause', {'owner': _owner})
            .catchError((Object _) {}),
      );
    }
  }

  Future<void> _action(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _export() => _action(() async {
    final saved = await FileGateway().save(
      FileGateway.exportName(_name, widget.format.extension),
      widget.bytes,
      widget.format.mime,
    );
    if (saved && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Media file exported.')));
    }
  });

  void _updateNote(Notebook note) {
    setState(() {
      _note = note;
      _name = note.title;
    });
    widget.tabController?.update(note.title, false);
  }

  Future<void> _play() => _action(() async {
    final request = ++_playRequest;
    if (Platform.isAndroid && widget.format.kind == 'audio') {
      if (!_loaded) {
        final path = await MediaGateway.playbackFile(
          widget.bytes,
          widget.format,
        );
        if (!mounted || request != _playRequest) return;
        final duration = await MediaGateway.channel.invokeMethod<int>('play', {
          'path': path,
          'owner': _owner,
        });
        if (mounted) {
          setState(() {
            _loaded = true;
            _playing = request == _playRequest;
            _duration = duration ?? 0;
          });
          _trackPlayback();
        }
      } else {
        if (_playing) {
          await MediaGateway.channel.invokeMethod<void>('pause', {
            'owner': _owner,
          });
        } else {
          if (_position >= _duration) {
            await MediaGateway.channel.invokeMethod<void>('seek', {
              'position': 0,
              'owner': _owner,
            });
          }
          if (!mounted || request != _playRequest) return;
          await MediaGateway.channel.invokeMethod<void>('resume', {
            'owner': _owner,
          });
        }
        if (mounted && request == _playRequest) {
          setState(() => _playing = !_playing);
        }
      }
    } else {
      final path = await MediaGateway.playbackFile(widget.bytes, widget.format);
      if (!mounted || request != _playRequest) return;
      if (Platform.isAndroid) {
        await MediaGateway.channel.invokeMethod<void>('openVideo', {
          'path': path,
          'owner': _owner,
        });
      } else if (!await launchUrl(
        Uri.file(path),
        mode: LaunchMode.externalApplication,
      )) {
        throw const FormatException(
          'No media player is available. Export the file to open it in another app.',
        );
      }
    }
  });
  String _time(int millis) =>
      '${millis ~/ 60000}:${(millis ~/ 1000 % 60).toString().padLeft(2, '0')}';
  @override
  void dispose() {
    _timer?.cancel();
    if (Platform.isAndroid && widget.format.kind == 'audio') {
      unawaited(
        MediaGateway.channel
            .invokeMethod<void>('stop', {'owner': _owner})
            .catchError((Object _) {}),
      );
    }
    widget.tabController?.detach(this);
    super.dispose();
  }

  Future<void> _organize() => _action(() async {
    final updated = await showDialog<Notebook>(
      context: context,
      builder: (_) =>
          OrganizeDialog(note: _note!, repository: widget.repository!),
    );
    if (updated != null && mounted) {
      final saved = await widget.repository!.saveMediaMetadata(updated);
      if (mounted) _updateNote(saved);
    }
  });

  Future<void> _rename() => _action(() async {
    final form = GlobalKey<FormState>();
    var title = _name;
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Rename media file'),
        content: Form(
          key: form,
          child: TextFormField(
            initialValue: title,
            autofocus: true,
            maxLength: 120,
            decoration: const InputDecoration(labelText: 'Title'),
            onChanged: (value) => title = value,
            validator: (value) =>
                value == null || value.trim().isEmpty ? 'Enter a title.' : null,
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
                Navigator.pop(context, title.trim());
              }
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (value != null && mounted && value != _name) {
      final note = await widget.repository!.saveMediaMetadata(
        _note!.copy(title: value),
      );
      if (mounted) _updateNote(note);
    }
  });

  Future<void> _delete() => _action(() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Move media to Trash?'),
        content: Text('“$_name” can be restored from Trash.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Move to Trash'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final note = _note!;
    _pause();
    await widget.repository!.delete(note.id);
    if (!mounted) return;
    if (widget.onDeleted case final deleted?) {
      await deleted(note);
    } else {
      Navigator.pop(context);
    }
  });

  @override
  Widget build(BuildContext context) =>
      widget.embedded ? _content() : _page(context);

  Widget _page(BuildContext context) => Scaffold(
    appBar: AppBar(
      leadingWidth: DocumentTabsChrome.leadingWidth(context),
      leading: DocumentNavigation(
        child: BackButton(
          onPressed: () {
            _pause();
            if (widget.onLibrary != null) {
              widget.onLibrary!();
            } else {
              Navigator.maybePop(context);
            }
          },
        ),
      ),
      title: Text(_name, maxLines: 1, overflow: TextOverflow.ellipsis),
      actions: [
        if (widget.tabController != null ||
            (_note != null && widget.repository != null))
          PopupMenuButton<String>(
            tooltip: 'File menu',
            enabled: !_busy,
            onSelected: (action) => switch (action) {
              'organize' => _organize(),
              'rename' => _rename(),
              'delete' => _delete(),
              _ => _export(),
            },
            itemBuilder: (_) => [
              if (_note != null && widget.repository != null) ...[
                const PopupMenuItem(value: 'rename', child: Text('Rename')),
                const PopupMenuItem(
                  value: 'organize',
                  child: Text('Folders and tags'),
                ),
                const PopupMenuItem(
                  value: 'delete',
                  child: Text('Move to Trash'),
                ),
              ],
              const PopupMenuItem(
                value: 'export',
                child: Text('Export media file'),
              ),
            ],
          )
        else ...[
          IconButton(
            tooltip: 'Export media',
            onPressed: _busy ? null : _export,
            icon: const Icon(Icons.save_alt),
          ),
        ],
      ],
    ),
    body: SafeArea(child: _content()),
  );

  Widget _content() => Column(
    children: [
      BusyProgress(busy: _busy),
      if (_error != null)
        Padding(padding: const EdgeInsets.all(16), child: Text(_error!)),
      Expanded(
        child: widget.format.kind == 'image'
            ? InteractiveViewer(
                minScale: .5,
                maxScale: 8,
                child: Center(
                  child: Image.memory(
                    widget.bytes,
                    cacheWidth: widget.fullResolutionImage ? null : 2048,
                    fit: BoxFit.contain,
                    errorBuilder: (_, _, _) =>
                        const Text('This image cannot be displayed.'),
                  ),
                ),
              )
            : Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 500),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          widget.format.kind == 'audio'
                              ? Icons.audio_file_outlined
                              : Icons.video_file_outlined,
                          size: 64,
                        ),
                        const SizedBox(height: 16),
                        Text(_name, textAlign: TextAlign.center),
                        const SizedBox(height: 16),
                        if (_loaded && _duration > 0) ...[
                          Slider(
                            value: _position.clamp(0, _duration).toDouble(),
                            max: _duration.toDouble(),
                            label: _time(_position),
                            semanticFormatterCallback: (position) =>
                                'Playback position, ${_time(position.round())}',
                            onChanged: _showSeekPosition,
                            onChangeEnd: _seek,
                          ),
                          Text('${_time(_position)} / ${_time(_duration)}'),
                        ],
                        FilledButton.icon(
                          onPressed: _busy ? null : _play,
                          icon: Icon(_playing ? Icons.pause : Icons.play_arrow),
                          label: Text(
                            _playing
                                ? 'Pause'
                                : Platform.isAndroid
                                ? 'Play'
                                : 'Open in media player',
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
      ),
    ],
  );
}
