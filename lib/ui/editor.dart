import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show AppExitResponse, PointerDeviceKind;

import 'package:dart_pdf_editor/dart_pdf_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/catalog.dart';
import '../data/document_session.dart';
import '../data/display_preferences.dart';
import '../data/keyboard_shortcuts.dart';
import '../data/file_gateway.dart';
import '../data/notebook.dart';
import '../data/markdown_document.dart';
import '../data/paper.dart';
import '../input/stylus_eraser.dart';
import 'editor_pane.dart';
import 'organize_dialog.dart';
import 'page_manager.dart';
import 'preset_dialog.dart';
import 'editor_toolbar.dart';
import 'phone_toolbar.dart';
import 'template_library.dart';
import 'noter_theme.dart';
import 'document_tab.dart';
import 'workspace_chrome.dart';
import 'busy_progress.dart';
import '../data/media_gateway.dart';

class EditorPage extends StatefulWidget {
  const EditorPage({
    super.key,
    required this.note,
    required this.bytes,
    required this.repository,
    this.initialPage,
    this.initialQuery = '',
    this.initialTapeId,
    this.startDrawing = false,
    this.tabController,
    this.shortcuts,
    this.workspaceSessions,
    this.onLibrary,
    this.onReviewRated,
    this.reviewProgress,
    this.reviewClock,
  });
  final String? reviewProgress;
  final DateTime Function()? reviewClock;
  final Notebook note;
  final Uint8List bytes;
  final NotebookRepository repository;
  final int? initialPage;
  final String initialQuery;
  final String? initialTapeId;
  final bool startDrawing;
  final DocumentTabController? tabController;
  final KeyboardShortcuts? shortcuts;
  final WorkspacePdfSessions? workspaceSessions;
  final Future<void> Function()? onLibrary;
  final ({String tapeId, String progress})? Function(DocumentSession)?
  onReviewRated;
  @override
  State<EditorPage> createState() => _EditorPageState();
}

class _Pane {
  _Pane(this.session);
  final DocumentSession session;
  final key = GlobalKey<EditorPaneState>();
  final region = GlobalKey();
}

enum _PdfWorkspaceMode { read, draw }

class _EditorPageState extends State<EditorPage> with WidgetsBindingObserver {
  final Map<String, DocumentSession> _sessions = {};
  final List<_Pane> _panes = [];
  int _active = 0;
  bool _allowPop = false, _leaving = false, _busy = false;
  bool _showChrome = !Platform.isAndroid;
  bool _initialLayout = true;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialLayout && _compactEditor) _showChrome = true;
    _initialLayout = false;
  }

  bool get _workspaceModes => widget.tabController != null;
  late _PdfWorkspaceMode _pdfMode = widget.startDrawing
      ? _PdfWorkspaceMode.draw
      : _PdfWorkspaceMode.read;
  PdfEditTool? _drawingTool;
  PdfEditTool get _preferredDrawingTool =>
      _drawingTool ?? session.baseTool ?? PdfEditTool.ink;
  bool _showToolProperties = false;
  final _showBarsKey = GlobalKey();
  late String? _reviewProgress = widget.reviewProgress;
  bool? _stacked;
  double _fraction = 0.5;
  bool _splitDividerFocused = false;
  _Pane get active => _panes[_active];
  DocumentSession get session => active.session;
  KeyboardShortcuts? get _shortcuts =>
      widget.tabController?.shortcuts ?? widget.shortcuts;
  Future<bool> Function()? _previousClose;
  StylusEraser? Function(PointerEvent)? _previousResolver;
  bool Function(PointerEvent)? _previousInterceptor;
  late final Future<bool> Function() _closeHandler = _saveAll;
  late final StylusEraser? Function(PointerEvent) _eraserResolver =
      _resolveEraser;
  late final bool Function(PointerEvent) _inputInterceptor;
  @override
  void initState() {
    super.initState();
    if (_workspaceModes ||
        widget.initialTapeId != null ||
        widget.startDrawing) {
      _showChrome = true;
    }
    WidgetsBinding.instance.addObserver(this);
    final initial = _create(widget.note, widget.bytes);
    _panes.add(_Pane(initial));
    _previousClose = FileGateway.beforeClose;
    _previousResolver = NoterBinding.resolveEraser;
    _previousInterceptor = NoterBinding.interceptEvent;

    _inputInterceptor = (event) {
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return false;
      // The reveal button lies over the canvas. Custom lasso/learning gestures
      // must let a new contact on that button reach Flutter's normal hit test.
      if (event is PointerDownEvent) {
        final box = _showBarsKey.currentContext?.findRenderObject();
        if (box is RenderBox &&
            box.hasSize &&
            (box.localToGlobal(Offset.zero) & box.size).contains(
              event.position,
            )) {
          return false;
        }
      }
      for (final pane in _panes) {
        if (pane.key.currentState?.handleCustomInput(event) == true) {
          return true;
        }
      }
      return false;
    };
    if (widget.tabController case final tab?) {
      tab.attach(
        this,
        save: _saveAll,
        eraser: _eraserResolver,
        input: _inputInterceptor,
        pause: _pauseTab,
        anchor: (anchor) async {
          final page = markdownPdfPage(anchor);
          if (page == null) {
            _message('Invalid PDF page link: $anchor');
            return;
          }
          await WidgetsBinding.instance.endOfFrame;
          if (!mounted) return;
          final index = _panes.indexWhere(
            (pane) => pane.session.note.id == widget.note.id,
          );
          if (index < 0) return;
          final pane = _panes[index];
          if (_active != index) {
            setState(() => _active = index);
            pane.key.currentState?.activateTools();
          }
          final found = await pane.key.currentState?.revealLinkedPage(
            page - 1,
            query: markdownPdfQuote(anchor),
          );
          if (found != true && mounted) {
            _message('PDF page $page does not exist.');
          }
        },
      );
      tab.commandFor = _commandFor;
      tab.refreshMetadata = () async {
        final notes = await widget.repository.list();
        if (!mounted) return;
        for (final session in _sessions.values) {
          final current = notes.where((n) => n.id == session.note.id);
          if (current.isNotEmpty) session.note = current.first;
        }
        _changed();
      };
    } else {
      FileGateway.beforeClose = _closeHandler;
      NoterBinding.resolveEraser = _eraserResolver;
      NoterBinding.interceptEvent = _inputInterceptor;
    }
    widget.repository.catalog.load().catchError((Object e) {
      if (mounted) _message('$e');
    });
  }

  DocumentSession _create(Notebook note, Uint8List bytes) {
    final existing = _sessions[note.id];
    if (existing != null) return existing;
    final value =
        (widget.workspaceSessions?.acquire(note, bytes) ??
              DocumentSession(note, bytes, widget.repository))
          ..addListener(_changed);
    _sessions[note.id] = value;
    return value;
  }

  void _changed() {
    if (mounted) {
      widget.tabController?.update(
        _sessions[widget.note.id]?.note.title ?? widget.note.title,
        _sessions.values.any((s) => s.dirty || s.saving),
        status:
            (_sessions.values.where((s) => s.error != null).firstOrNull ??
                    _sessions.values
                        .where((s) => s.saving || s.dirty)
                        .firstOrNull ??
                    session)
                .saveStatus,
      );
      setState(() {});
    }
  }

  StylusEraser? _resolveEraser(PointerEvent event) {
    if (ModalRoute.of(context)?.isCurrent != true) return null;
    if (event.kind == PointerDeviceKind.touch &&
        NoterBinding.stylusContactActive) {
      return session.eraser;
    }
    for (var i = 0; i < _panes.length; i++) {
      final box = _panes[i].region.currentContext?.findRenderObject();
      if (box is RenderBox &&
          box.hasSize &&
          (Offset.zero & box.size).contains(
            box.globalToLocal(event.position),
          )) {
        if (event is PointerDownEvent && _active != i) {
          setState(() => _active = i);
          _panes[i].key.currentState?.activateTools();
        }
        final pane = _panes[i];
        return pane.key.currentState?.allowsStylusEraser == true
            ? pane.session.eraser
            : null;
      }
    }
    return null;
  }

  void _pauseTab() {
    for (final pane in _panes) {
      pane.key.currentState?.finishInput();
    }
    for (final session in _sessions.values) {
      NoterBinding.unregister(session.eraser);
    }
  }

  Future<bool> _saveAll() async {
    // Different documents retain independent positions. If two panes display
    // the same document, the active pane takes precedence over the other.
    for (final pane in _panes) {
      pane.key.currentState?.finishInput();
    }
    final pages = <String, int>{};
    final zooms = <String, double>{};
    for (final pane in [..._panes.where((p) => p != active), active]) {
      final page = pane.key.currentState?.pageForPersistence;
      if (page != null) pages[pane.session.note.id] = page;
      final zoom = pane.key.currentState?.zoomForPersistence;
      if (zoom != null) zooms[pane.session.note.id] = zoom;
    }
    var success = true;
    for (final s in _sessions.values.toList()) {
      if (!await s.save()) success = false;
    }
    await widget.repository.flush();
    try {
      final positions = widget.repository.catalog.readingPositions;
      await positions.save(pages);
      await positions.savePdfZooms(zooms);
    } catch (_) {
      if (mounted) {
        _message('Could not save the reading position.');
      }
    }
    return success;
  }

  void _message(String text) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), duration: const Duration(seconds: 6)),
    );
  }

  Future<void> _perform(Future<void> Function() task) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await task();
    } catch (e) {
      if (mounted) _message('Action failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _leave() async {
    if (_leaving) return;
    _leaving = true;
    if (await _saveAll()) {
      if (!mounted) return;
      if (widget.onLibrary != null) {
        await widget.onLibrary!();
        _leaving = false;
        return;
      }
      setState(() => _allowPop = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.pop(context);
      });
    } else {
      _leaving = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      for (final s in _sessions.values) {
        NoterBinding.unregister(s.eraser);
      }
      _saveAll();
    }
  }

  @override
  Future<AppExitResponse> didRequestAppExit() async =>
      widget.tabController != null || await _saveAll()
      ? AppExitResponse.exit
      : AppExitResponse.cancel;

  Future<void> _openSide() => _perform(() async {
    final notes = await widget.repository.list();
    if (!mounted) return;
    final choice = await showDialog<Notebook>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Open second view'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, session.note),
            child: const Text('Open the same note again'),
          ),
          for (final note in notes.where(
            (n) => n.isPdf && n.id != session.note.id,
          ))
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, note),
              child: Text(note.title),
            ),
        ],
      ),
    );
    if (choice == null || !mounted) return;
    if (!await _saveAll()) return;
    final bytes = await widget.repository.load(choice.id);
    if (!mounted) return;
    final next = _create(choice, bytes);
    setState(() {
      if (_panes.length == 1) {
        _panes.add(_Pane(next));
      } else {
        _panes[1] = _Pane(next);
      }
      _active = 1;
    });
    _releaseUnused();
  });
  void _releaseUnused() {
    final unused = _sessions.keys
        .where((id) => !_panes.any((p) => p.session.note.id == id))
        .toList();
    for (final id in unused) {
      final s = _sessions.remove(id)!;
      NoterBinding.unregister(s.eraser);
      s.removeListener(_changed);
      // The replaced pane is unmounted at the end of this frame.
      WidgetsBinding.instance.addPostFrameCallback((_) => _releaseSession(s));
    }
  }

  Future<void> _closeSide() => _perform(() async {
    if (_panes.length < 2 || !await _saveAll() || !mounted) return;
    setState(() {
      _panes.removeLast();
      _active = 0;
    });
    _releaseUnused();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) active.key.currentState?.activateTools();
    });
  });

  Future<void> _export(bool archive) => _perform(() async {
    final target = session;
    bool withTapes = false;
    if (!archive && target.tapes.isNotEmpty) {
      final result = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: const Text('Export PDF'),
          content: const Text('Should study covers be visible in the PDF?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            OutlinedButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('With study covers'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Without study covers'),
            ),
          ],
        ),
      );
      if (result == null || !mounted) return;
      withTapes = result;
    }
    if (!await target.save() || !mounted) return;
    final bytes = archive
        ? await widget.repository.exportArchive(target.note)
        : await target.exportSnapshot(withTapes: withTapes);
    if (!mounted) return;
    final name = FileGateway.exportName(
      target.note.title,
      archive ? 'noter' : 'pdf',
    );
    if (await FileGateway().save(
          name,
          bytes,
          archive ? 'application/octet-stream' : 'application/pdf',
        ) &&
        mounted) {
      _message('File exported.');
    }
  });
  Future<void> _organize() => _perform(() async {
    final target = session;
    final repository = target.repository;
    if (repository is! LocalNotebookRepository ||
        !await target.save() ||
        !mounted) {
      return;
    }
    final update = await showDialog<Notebook>(
      context: context,
      builder: (_) => OrganizeDialog(note: target.note, repository: repository),
    );
    if (update != null && mounted) {
      target.note = await repository.checkpointInk(
        target.note.copy(
          folderId: update.folderId,
          clearFolder: update.folderId == null,
          tags: update.tags,
        ),
        target.ink.snapshot(),
      );
    }
  });

  Future<void> _addPage() => _perform(() async {
    final pane = active;
    final s = pane.session;
    final bytes = await createPaper(
      s.note.paper == 'pdf' ? 'blank' : s.note.paper,
      lineColor: s.note.lineColor,
    );
    if (!mounted) return;
    s.editing.finishInk();
    final newPage = s.editing.document.pageCount;
    s.editing.insertPagesFromBytes(bytes);
    await WidgetsBinding.instance.endOfFrame;
    if (mounted) pane.key.currentState?.navigation.jumpToPage(newPage);
  });
  Future<void> _image() => _perform(() async {
    final pane = active;
    ImportedMedia? capture;
    if (MediaGateway.canCapture) {
      final useCamera = await showDialog<bool>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('Insert image'),
          children: [
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Choose image file'),
            ),
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Take photo'),
            ),
          ],
        ),
      );
      if (useCamera == null || !mounted) return;
      if (useCamera) {
        capture = await MediaGateway.capture(limit: 32 * 1024 * 1024);
        if (capture == null) return;
      }
    }
    final bytes = capture?.bytes ?? await FileGateway().pickImage();
    if (bytes == null || !mounted) return;
    pane.key.currentState?.normalTool();
    final editing = pane.session.editing;
    final page = (pane.key.currentState?.viewer.currentPage ?? 0).clamp(
      0,
      editing.document.pageCount - 1,
    );
    final box = editing.document.page(page).cropBox;
    if (!await editing.placeImageAsync(
      page,
      (box.left + box.right) / 2,
      (box.bottom + box.top) / 2,
      bytes,
    )) {
      throw const FormatException(
        'Could not read the image. Please select PNG or JPEG.',
      );
    }
    if (!mounted) return;
    editing.selectAnnotation(
      page,
      editing.document.page(page).annotations.length - 1,
    );
    if (capture != null && await pane.session.save()) await capture.release();
  });
  Future<void> _pages() async {
    final pane = active;
    final route = DialogRoute<bool>(
      context: context,
      builder: (_) => PageManager(
        session: pane.session,
        currentPage: pane.key.currentState?.viewer.currentPage ?? 0,
        shortcuts: _shortcuts,
        canToggleThumbnails: true,
        onSavePageTemplate: (page) =>
            _saveTemplate(singlePage: true, pageIndex: page),
        onSaveNotebookTemplate: () => _saveTemplate(singlePage: false),
        onPage: (page) {
          pane.key.currentState?.navigation.jumpToPage(page);
        },
        onCopyTo: (note, pages) async {
          pane.session.editing.finishInk();
          final source = await pane.session.editing.editablePages(pages);
          final open =
              _sessions[note.id] ?? widget.workspaceSessions?.lookup(note.id);
          if (open != null) {
            await open.ready;
            if (!open.inkReady) throw StateError(open.error!);
            open.editing.finishInk();
            open.editing.insertEditablePages(source);
            if (!await open.save()) throw StateError(open.error!);
          } else {
            final target = DocumentSession(
              note,
              await widget.repository.load(note.id),
              widget.repository,
            );
            try {
              await target.ready;
              if (!target.inkReady) throw StateError(target.error!);
              target.editing.insertEditablePages(source);
              if (!await target.save()) throw StateError(target.error!);
            } finally {
              target.dispose();
            }
          }
        },
      ),
    );
    final showThumbnails = await Navigator.of(
      context,
      rootNavigator: true,
    ).push(route);
    await route.completed;
    if (showThumbnails == true && mounted) {
      pane.key.currentState?.togglePageThumbnails();
    }
  }

  Future<void> _saveTemplate({required bool singlePage, int? pageIndex}) async {
    final target = session;
    final page = pageIndex ?? active.key.currentState?.viewer.currentPage ?? 0;
    FocusManager.instance.primaryFocus?.unfocus();
    FocusManager.instance.applyFocusChangesIfNeeded();
    target.editing.finishInk();
    final suggestion = singlePage
        ? '${target.note.title} – Page ${page + 1}'
        : target.note.title;
    final name = await askTemplateName(
      context,
      initial: suggestion.length > 120
          ? suggestion.substring(0, 120)
          : suggestion,
    );
    if (name == null || !mounted) return;
    await _perform(() async {
      await target.repository.templates.save(
        name,
        Uint8List.fromList(target.editing.bytes),
        ink: target.ink.snapshot(),
        page: singlePage ? page : null,
      );
      if (mounted) _message('Template saved.');
    });
  }

  Future<void> _insertTemplate() async {
    final pane = active;
    final entry = await pickTemplate(context, widget.repository.templates);
    if (entry == null || !mounted) return;
    await _perform(() async {
      final pages = await widget.repository.templates.instantiateEditable(
        entry.id,
      );
      if (!mounted) return;
      pane.session.editing.finishInk();
      final at = (pane.key.currentState?.viewer.currentPage ?? 0) + 1;
      pane.session.editing.insertEditablePages(pages, at: at);
      pane.key.currentState?.navigation.jumpToPage(at);
    });
  }

  void _preset(PenPreset preset) {
    if (_busy || _leaving || !session.toolsReady) return;
    final targetSession = session;
    targetSession.preferredPreset = preset;
    targetSession.editing.finishInk();
    _selectPdfTool(
      preset.tool == 'highlight' ? PdfEditTool.highlight : PdfEditTool.ink,
    );
    targetSession.preferences
      ..color = Color(preset.color)
      ..strokeWidth = preset.width
      ..opacity = preset.opacity;
  }

  Future<void> _editPreset([int? index]) async {
    final catalog = widget.repository.catalog;
    index ??= await showDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Edit pen preset'),
        children: [
          for (var i = 0; i < catalog.presets.length; i++)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, i),
              child: Text(catalog.presets[i].name),
            ),
        ],
      ),
    );
    if (index == null || !mounted) return;
    final preset = await showDialog<PenPreset>(
      context: context,
      builder: (_) => PresetDialog(preset: catalog.presets[index!]),
    );
    if (preset != null) await _perform(() => catalog.setPreset(index!, preset));
  }

  void _selectPdfTool(PdfEditTool tool) {
    if (!session.toolsReady) return;
    if (_workspaceModes) {
      _drawingTool = tool;
      if (_pdfMode != _PdfWorkspaceMode.draw || !_showChrome) {
        setState(() {
          _pdfMode = _PdfWorkspaceMode.draw;
          _showChrome = true;
        });
      }
    }
    active.key.currentState?.selectTool(tool);
  }

  ShortcutAction? _commandFor(AppShortcut action) {
    final pane = active.key.currentState;
    if (_busy || _leaving || pane == null) return null;
    return switch (action) {
      AppShortcut.export => () => _export(false),
      AppShortcut.undo => session.undo,
      AppShortcut.redo => session.redo,
      AppShortcut.zoomIn => () => pane.viewer.setZoom(pane.viewer.zoom + .25),
      AppShortcut.zoomOut => () => pane.viewer.setZoom(
        (pane.viewer.zoom - .25).clamp(.25, double.infinity),
      ),
      AppShortcut.resetZoom => () => pane.viewer.setZoom(1),
      AppShortcut.outline => pane.openNavigation,
      AppShortcut.toolbars => () => setState(() => _showChrome = !_showChrome),
      AppShortcut.pdfSearch => () {
        if (!_showChrome) setState(() => _showChrome = true);
        pane.toggleSearch();
      },
      AppShortcut.pdfPages => _pages,
      AppShortcut.pdfAddPage => _addPage,
      AppShortcut.pdfNextPage => () => pane.navigation.jumpToPage(
        pane.viewer.currentPage + 1,
      ),
      AppShortcut.pdfPreviousPage => () => pane.navigation.jumpToPage(
        pane.viewer.currentPage - 1,
      ),
      AppShortcut.pdfPen => () => _selectPdfTool(PdfEditTool.ink),
      AppShortcut.pdfHighlighter => () => _selectPdfTool(PdfEditTool.highlight),
      AppShortcut.pdfEraser => () => _selectPdfTool(PdfEditTool.eraser),
      AppShortcut.pdfLasso when session.toolsReady => () async {
        if (_workspaceModes && _pdfMode != _PdfWorkspaceMode.draw) {
          _selectPdfTool(_preferredDrawingTool);
          await WidgetsBinding.instance.endOfFrame;
        }
        if (pane.mounted) pane.toggleLasso();
      },
      AppShortcut.pdfSelect => () => _selectPdfTool(PdfEditTool.select),
      AppShortcut.pdfSelectText when session.toolsReady => () {
        if (_workspaceModes) _switchMode(_PdfWorkspaceMode.read);
        pane.selectText(temporary: _workspaceModes);
      },
      AppShortcut.pdfInsertText => () => _selectPdfTool(PdfEditTool.freeText),
      _ => null,
    };
  }

  KeyEventResult _handleShortcut(FocusNode node, KeyEvent event) {
    if (widget.tabController != null ||
        ModalRoute.of(context)?.isCurrent != true ||
        _busy ||
        _leaving) {
      return KeyEventResult.ignored;
    }
    final action = _shortcuts?.match(event);
    if (action == null) return KeyEventResult.ignored;
    final command = action == AppShortcut.save
        ? () async {
            await _saveAll();
          }
        : _commandFor(action);
    if (command == null) return KeyEventResult.ignored;
    unawaited(
      Future<void>.sync(command).catchError((Object error) {
        if (mounted) {
          _message('Could not run ${action.label.toLowerCase()}: $error');
        }
      }),
    );
    return KeyEventResult.handled;
  }

  Future<void> _action(String action) async {
    switch (action) {
      case 'phoneColors':
        final prefs = widget.repository.catalog.displayPreferences;
        try {
          await prefs.setPhoneColors(!prefs.phoneColors);
        } catch (_) {
          if (mounted) _message('Could not save color bar visibility.');
        }
      case 'toolbarSize':
        final display = widget.repository.catalog.displayPreferences;
        final choice = await showDialog<PdfDensity>(
          context: context,
          builder: (dialog) => SimpleDialog(
            title: const Text('PDF toolbar size'),
            children: [
              for (final d in PdfDensity.values.reversed)
                ListTile(
                  selected: display.pdfDensity == d,
                  leading: Icon(Icons.edit_outlined, size: d.icon),
                  title: Text(d.description),
                  onTap: () => Navigator.pop(dialog, d),
                ),
            ],
          ),
        );
        if (choice == null || !mounted) return;
        try {
          await display.setPdfDensity(choice);
        } catch (_) {
          if (mounted) _message('Could not save toolbar size.');
        }
      case 'fullscreen':
        setState(() => _showChrome = false);
      case 'finger':
        session.preferences.fingerDrawsInk =
            !session.preferences.fingerDrawsInk;
      case 'singlePage':
        active.key.currentState?.toggleSinglePage();
      case 'pageRulers':
        final display = session.repository.catalog.displayPreferences;
        try {
          await display.setPdfPageRulers(!display.showPdfPageRulers);
        } catch (_) {
          if (mounted) _message('Could not save page ruler visibility.');
        }
      case 'addPage':
        await _addPage();
      case 'paste':
        active.key.currentState?.normalTool();
        session.editing.pasteAnnotations(
          active.key.currentState?.viewer.currentPage ?? 0,
        );
      case 'pages':
        await _pages();
      case 'pageTemplate':
        await _saveTemplate(singlePage: true);
      case 'notebookTemplate':
        await _saveTemplate(singlePage: false);
      case 'insertTemplate':
        await _insertTemplate();
      case 'search':
        active.key.currentState?.toggleSearch();
      case 'split':
        await _openSide();
      case 'orientation':
        setState(
          () =>
              _stacked = !(_stacked ?? MediaQuery.sizeOf(context).width < 700),
        );
      case 'closeSplit':
        await _closeSide();
      case 'loupe':
        active.key.currentState?.toggleLoupe();
      case 'learn':
        active.key.currentState?.toggleLearning();
      case 'reveal':
        active.key.currentState?.revealAll();
      case 'cover':
        active.key.currentState?.coverAll();
      case 'presets':
        await _editPreset();
      case 'organize':
        await _organize();
      case 'pdf':
        await _export(false);
      case 'noter':
        await _export(true);
    }
  }

  Widget _pane(int index) {
    final pane = _panes[index];
    return Container(
      key: pane.region,
      decoration: _compactEditor && _panes.length == 1
          ? null
          : BoxDecoration(
              border: Border.all(
                color: _panes.length > 1 && _active == index
                    ? Theme.of(context).colorScheme.primary
                    : Colors.transparent,
                width: 2,
              ),
            ),
      child: EditorPane(
        key: pane.key,
        session: pane.session,
        onSaveAll: _saveAll,
        onManagePages: () {
          if (_active != index) setState(() => _active = index);
          unawaited(_pages());
        },
        shortcuts: _shortcuts,
        useDefaultSaveShortcut: _shortcuts == null,
        onOpenSourceNote: widget.tabController == null
            ? null
            : (note) async {
                await FileGateway.openDocument?.call(note);
              },
        onReviewRated: widget.onReviewRated == null
            ? null
            : () async {
                final next = widget.onReviewRated!(pane.session);
                if (next == null) {
                  await _leave();
                  return;
                }
                setState(() => _reviewProgress = next.progress);
                await pane.key.currentState?.beginReview(next.tapeId);
              },
        onModeChanged: _changed,
        active: _active == index,
        split: _panes.length > 1,
        showChrome: _showChrome,
        reviewProgress: _reviewProgress,
        reviewClock: widget.reviewClock,
        readOnlyMode: _workspaceModes && _pdfMode != _PdfWorkspaceMode.draw,
        startDrawing: index == 0 && widget.startDrawing,
        initialPage: index == 0 ? widget.initialPage : null,
        initialQuery: index == 0 ? widget.initialQuery : '',
        initialTapeId: index == 0 ? widget.initialTapeId : null,
        onActivate: () {
          if (_active != index) {
            setState(() => _active = index);
            pane.key.currentState?.activateTools();
          }
        },
      ),
    );
  }

  Widget _workspace() => LayoutBuilder(
    builder: (context, constraints) {
      if (_panes.length == 1) return _pane(0);
      final stacked =
          (_stacked ?? constraints.maxWidth < 700) &&
          constraints.maxHeight >= 488;
      final extent =
          (stacked ? constraints.maxHeight : constraints.maxWidth) - 48;
      final lower = ((stacked ? 220.0 : 160.0) / extent).clamp(.25, .5);
      final upper = 1 - lower;
      final fraction = _fraction.clamp(lower, upper);
      void resize(double amount) {
        setState(
          () => _fraction = (_fraction.clamp(lower, upper) + amount).clamp(
            lower,
            upper,
          ),
        );
      }

      final divider = Semantics(
        label: 'View sizes',
        value: '${(fraction * 100).round()} percent',
        increasedValue:
            '${((fraction + .1).clamp(lower, upper) * 100).round()} percent',
        decreasedValue:
            '${((fraction - .1).clamp(lower, upper) * 100).round()} percent',
        slider: true,
        onIncrease: () => resize(.1),
        onDecrease: () => resize(-.1),
        child: Focus(
          onFocusChange: (focused) {
            if (mounted) setState(() => _splitDividerFocused = focused);
          },
          onKeyEvent: (_, event) {
            if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
              return KeyEventResult.ignored;
            }
            final shrink = stacked
                ? LogicalKeyboardKey.arrowUp
                : LogicalKeyboardKey.arrowLeft;
            final grow = stacked
                ? LogicalKeyboardKey.arrowDown
                : LogicalKeyboardKey.arrowRight;
            if (event.logicalKey == shrink || event.logicalKey == grow) {
              resize(event.logicalKey == grow ? .05 : -.05);
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: MouseRegion(
            cursor: stacked
                ? SystemMouseCursors.resizeUpDown
                : SystemMouseCursors.resizeLeftRight,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanUpdate: (details) => resize(
                (stacked ? details.delta.dy : details.delta.dx) / extent,
              ),
              child: ColoredBox(
                color: _splitDividerFocused
                    ? Theme.of(context).colorScheme.primaryContainer
                    : Colors.transparent,
                child: SizedBox(
                  width: stacked ? null : 48,
                  height: stacked ? 48 : null,
                  child: Center(
                    child: Icon(
                      stacked ? Icons.drag_handle : Icons.drag_indicator,
                      size: 20,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      return Flex(
        direction: stacked ? Axis.vertical : Axis.horizontal,
        children: [
          SizedBox(
            width: stacked ? null : extent * fraction,
            height: stacked ? extent * fraction : null,
            child: _pane(0),
          ),
          divider,
          Expanded(child: _pane(1)),
        ],
      );
    },
  );
  void _releaseSession(DocumentSession session) {
    final pool = widget.workspaceSessions;
    if (pool == null) {
      session.dispose();
    } else {
      pool.release(session);
    }
  }

  @override
  void dispose() {
    widget.tabController?.detach(this);
    WidgetsBinding.instance.removeObserver(this);
    if (identical(FileGateway.beforeClose, _closeHandler)) {
      FileGateway.beforeClose = _previousClose;
    }
    if (identical(NoterBinding.resolveEraser, _eraserResolver)) {
      NoterBinding.resolveEraser = _previousResolver;
    }
    if (identical(NoterBinding.interceptEvent, _inputInterceptor)) {
      NoterBinding.interceptEvent = _previousInterceptor;
    }
    for (final s in _sessions.values) {
      NoterBinding.unregister(s.eraser);
      s.removeListener(_changed);
      _releaseSession(s);
    }
    super.dispose();
  }

  void _switchMode(_PdfWorkspaceMode mode) {
    if (mode == _pdfMode) return;
    session.editing.finishInk();
    if (mode == _PdfWorkspaceMode.draw) {
      _selectPdfTool(_preferredDrawingTool);
    } else {
      active.key.currentState?.selectText(temporary: true);
      setState(() => _pdfMode = mode);
    }
  }

  Widget _modeStrip() {
    final mode = _pdfMode;
    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: Align(
        alignment: Alignment.centerLeft,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            children: [
              for (final (value, label, icon) in [
                (
                  _PdfWorkspaceMode.read,
                  'Read',
                  Icons.chrome_reader_mode_outlined,
                ),
                (_PdfWorkspaceMode.draw, 'Draw', Icons.draw_outlined),
              ])
                TextButton.icon(
                  key: ValueKey('pdf-mode-${value.name}'),
                  style: value == mode
                      ? TextButton.styleFrom(
                          backgroundColor: Theme.of(
                            context,
                          ).colorScheme.secondaryContainer,
                        )
                      : null,
                  onPressed: () => _switchMode(value),
                  icon: Icon(icon),
                  label: Text(label),
                ),
              TextButton.icon(
                key: const ValueKey('pdf-mode-pages'),
                onPressed: _busy ? null : _pages,
                icon: const Icon(Icons.grid_view_outlined),
                label: const Text('Pages'),
              ),
              const SizedBox(width: 8),
              if (mode == _PdfWorkspaceMode.read)
                IconButton(
                  tooltip:
                      _shortcuts?.tooltip(
                        'Search PDF',
                        AppShortcut.pdfSearch,
                      ) ??
                      'Search PDF',
                  onPressed: () => active.key.currentState?.toggleSearch(),
                  icon: const Icon(Icons.search),
                ),
              if (mode == _PdfWorkspaceMode.read)
                ListenableBuilder(
                  listenable: session.editing,
                  builder: (context, _) => Row(
                    children: [
                      IconButton(
                        tooltip:
                            _shortcuts?.tooltip('Undo', AppShortcut.undo) ??
                            'Undo',
                        icon: const Icon(Icons.undo),
                        onPressed: session.editing.canUndo
                            ? session.undo
                            : null,
                      ),
                      IconButton(
                        tooltip:
                            _shortcuts?.tooltip('Redo', AppShortcut.redo) ??
                            'Redo',
                        icon: const Icon(Icons.redo),
                        onPressed: session.editing.canRedo
                            ? session.redo
                            : null,
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Focus(
    autofocus: widget.tabController == null && _shortcuts != null,
    onKeyEvent: _handleShortcut,
    child: _buildEditor(context),
  );

  bool _inlineModeStrip(BuildContext context) =>
      _workspaceModes &&
      MediaQuery.sizeOf(context).width >= 760 &&
      MediaQuery.textScalerOf(context).scale(14) <= 21 &&
      !(active.key.currentState?.learningActive ?? false);

  Widget _fileMenu(bool phone) => PopupMenuButton<String>(
    tooltip: _workspaceModes ? 'File menu' : 'Tools and export',
    enabled: !_busy,
    padding: phone ? EdgeInsets.zero : const EdgeInsets.all(8),
    onSelected: _action,
    itemBuilder: (_) => [
      if (phone)
        const PopupMenuItem(value: 'fullscreen', child: Text('Hide toolbars')),
      if (phone || !_workspaceModes)
        const PopupMenuItem(value: 'search', child: Text('Search PDF')),
      if (phone)
        const PopupMenuItem(value: 'toolbarSize', child: Text('Toolbar size')),
      if (phone)
        CheckedPopupMenuItem(
          value: 'phoneColors',
          checked: widget.repository.catalog.displayPreferences.phoneColors,
          child: const Text('Show color bar'),
        ),
      if (phone || !_workspaceModes)
        const PopupMenuItem(value: 'addPage', child: Text('Add page')),
      if (phone || !_workspaceModes)
        const PopupMenuItem(value: 'pages', child: Text('Manage pages')),
      if (phone || !_workspaceModes)
        const PopupMenuItem(
          value: 'insertTemplate',
          child: Text('Insert from template'),
        ),
      if (phone || !_workspaceModes)
        const PopupMenuItem(
          value: 'pageTemplate',
          child: Text('Save current page as template'),
        ),
      if (phone || !_workspaceModes)
        const PopupMenuItem(
          value: 'notebookTemplate',
          child: Text('Save note as template'),
        ),
      if (_workspaceModes && session.repository is LocalNotebookRepository)
        const PopupMenuItem(value: 'organize', child: Text('Folder and tags')),
      if (session.editing.hasAnnotationClipboard)
        const PopupMenuItem(value: 'paste', child: Text('Paste selection')),
      const PopupMenuDivider(),
      if (phone || !_workspaceModes || _pdfMode == _PdfWorkspaceMode.draw)
        CheckedPopupMenuItem(
          value: 'finger',
          checked: session.preferences.fingerDrawsInk,
          child: const Text('Finger drawing'),
        ),
      if (phone || !_workspaceModes || _pdfMode == _PdfWorkspaceMode.draw)
        const PopupMenuItem(value: 'presets', child: Text('Edit pen presets')),
      if (phone || !_workspaceModes || _pdfMode == _PdfWorkspaceMode.draw)
        const PopupMenuItem(value: 'loupe', child: Text('Writing magnifier')),
      const PopupMenuDivider(),
      CheckedPopupMenuItem(
        value: 'singlePage',
        checked: active.key.currentState?.singlePage ?? false,
        child: const Text('Single-page view'),
      ),
      CheckedPopupMenuItem(
        value: 'pageRulers',
        checked: session.preferences.showPageRulers,
        child: const Text('Show page rulers'),
      ),
      const PopupMenuItem(value: 'split', child: Text('Open second view')),
      if (_panes.length > 1) ...const [
        PopupMenuItem(value: 'orientation', child: Text('Arrange views')),
        PopupMenuItem(value: 'closeSplit', child: Text('Close second view')),
      ],
      const PopupMenuDivider(),
      CheckedPopupMenuItem(
        value: 'learn',
        checked: active.key.currentState?.learningActive ?? false,
        child: const Text('Study mode'),
      ),
      const PopupMenuItem(
        value: 'reveal',
        child: Text('Reveal all study covers'),
      ),
      const PopupMenuItem(value: 'cover', child: Text('Hide all study covers')),
      const PopupMenuDivider(),
      const PopupMenuItem(value: 'pdf', child: Text('Export as PDF')),
      const PopupMenuItem(
        value: 'noter',
        child: Text('Export Notixer archive'),
      ),
    ],
    child: phone ? const Center(child: Icon(Icons.more_vert)) : null,
  );
  bool get _compactEditor => NoterTheme.compactPdf(context);
  void _drawAction(VoidCallback action) {
    if (_compactEditor && _workspaceModes) _switchMode(_PdfWorkspaceMode.draw);
    action();
  }

  Widget _buildEditor(BuildContext context) => PopScope(
    canPop: widget.tabController != null || _allowPop,
    onPopInvokedWithResult: (popped, _) {
      if (!popped && widget.tabController == null) _leave();
    },
    child: Scaffold(
      backgroundColor: Theme.of(context).colorScheme.surface,
      resizeToAvoidBottomInset: !_compactEditor,
      appBar: _compactEditor || !_showChrome
          ? null
          : AppBar(
              toolbarHeight: NoterTheme.headerHeight(context),
              leadingWidth: DocumentTabsChrome.leadingWidth(context),
              automaticallyImplyLeading: false,
              leading:
                  _inlineModeStrip(context) &&
                      DocumentTabsChrome.visible(context)
                  ? null
                  : DocumentNavigation(
                      child: IconButton(
                        tooltip: 'Back to library',
                        onPressed: _leave,
                        icon: const Icon(Icons.arrow_back),
                      ),
                    ),
              title: _inlineModeStrip(context)
                  ? _modeStrip()
                  : DocumentTabsChrome.visible(context)
                  ? null
                  : Text(session.note.title, overflow: TextOverflow.ellipsis),
              actions: [
                IconButton(
                  tooltip: 'Hide toolbars',
                  onPressed: () => setState(() => _showChrome = false),
                  icon: const Icon(Icons.fullscreen),
                ),
                _fileMenu(false),
              ],
            ),
      body: Stack(
        children: [
          SafeArea(
            child: Column(
              children: [
                if (!_compactEditor) BusyProgress(busy: _busy),
                if (_showChrome &&
                    !_compactEditor &&
                    !_inlineModeStrip(context) &&
                    _workspaceModes &&
                    !(active.key.currentState?.learningActive ?? false))
                  _modeStrip(),
                if (_showChrome &&
                    (_compactEditor ||
                        ((!_workspaceModes ||
                                _pdfMode == _PdfWorkspaceMode.draw) &&
                            !(active.key.currentState?.learningActive ??
                                false))))
                  EditorToolbar(
                    onSearch: () => active.key.currentState?.toggleSearch(),
                    phoneMenu: _compactEditor ? _fileMenu(true) : null,
                    phoneNavigation: _compactEditor
                        ? [
                            PhoneButton(
                              'Back to library',
                              Icons.arrow_back,
                              _leave,
                            ),
                            if (DocumentTabsChrome.action(context)
                                case final tabs?)
                              PhoneButton('Open documents', Icons.tab, tabs),
                            for (final mode in _PdfWorkspaceMode.values)
                              PhoneButton(
                                mode == _PdfWorkspaceMode.read
                                    ? 'Read'
                                    : 'Draw',
                                mode == _PdfWorkspaceMode.read
                                    ? Icons.chrome_reader_mode_outlined
                                    : Icons.draw_outlined,
                                () {
                                  if (_workspaceModes) {
                                    _switchMode(mode);
                                  } else if (mode == _PdfWorkspaceMode.read) {
                                    active.key.currentState?.selectText();
                                  } else {
                                    _selectPdfTool(_preferredDrawingTool);
                                  }
                                },
                                key: ValueKey('pdf-mode-${mode.name}'),
                                selected:
                                    (_workspaceModes
                                        ? _pdfMode
                                        : session.editing.tool == null
                                        ? _PdfWorkspaceMode.read
                                        : _PdfWorkspaceMode.draw) ==
                                    mode,
                              ),
                          ]
                        : const [],
                    session: session,
                    catalog: widget.repository.catalog,
                    shortcuts: _shortcuts,
                    onToggleProperties:
                        !_compactEditor &&
                            _workspaceModes &&
                            MediaQuery.sizeOf(context).width >= 1200
                        ? () => setState(
                            () => _showToolProperties = !_showToolProperties,
                          )
                        : null,
                    propertiesVisible: _showToolProperties,
                    contextualProperties: _workspaceModes,
                    lassoActive: active.key.currentState?.lassoActive ?? false,
                    tapeActive: active.key.currentState?.tapeActive ?? false,
                    learningActive:
                        active.key.currentState?.learningActive ?? false,
                    preferredPreset: session.preferredPreset,
                    onTextSelection: () {
                      if (_compactEditor && _workspaceModes) {
                        _switchMode(_PdfWorkspaceMode.read);
                      }
                      active.key.currentState?.selectText(
                        temporary: _compactEditor && _workspaceModes,
                      );
                    },
                    onTool: _selectPdfTool,
                    onLasso: () => _drawAction(
                      () => active.key.currentState?.toggleLasso(),
                    ),
                    onTape: () => _drawAction(
                      () => active.key.currentState?.toggleTape(),
                    ),
                    onImage: () => _drawAction(_image),
                    onPreset: _preset,
                    onEditPreset: _editPreset,
                  ),
                Expanded(
                  child: Row(
                    children: [
                      Expanded(child: _workspace()),
                      if (_showChrome &&
                          !_compactEditor &&
                          _workspaceModes &&
                          _pdfMode == _PdfWorkspaceMode.draw &&
                          _showToolProperties &&
                          MediaQuery.sizeOf(context).width >= 1200 &&
                          !(active.key.currentState?.learningActive ?? false))
                        SizedBox(
                          width: 270,
                          child: ToolPropertiesPanel(
                            session: session,
                            catalog: widget.repository.catalog,
                            onClose: () =>
                                setState(() => _showToolProperties = false),
                          ),
                        ),
                    ],
                  ),
                ),
                for (final s in _sessions.values.where((s) => s.error != null))
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${s.note.title}: ${s.error}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        TextButton(
                          onPressed: () => s.save(),
                          child: const Text('Retry'),
                        ),
                        TextButton(
                          onPressed: () async {
                            try {
                              final omitInk = s.inkLoadFailed;
                              if (omitInk) {
                                final proceed = await showDialog<bool>(
                                  context: context,
                                  builder: (context) => AlertDialog(
                                    scrollable: true,
                                    title: const Text(
                                      'Recover PDF without handwriting?',
                                    ),
                                    content: const Text(
                                      'The corrupted ink layer cannot be exported. '
                                      'The base PDF will be saved separately. '
                                      'The original note and its ink journal remain unchanged.',
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () =>
                                            Navigator.pop(context, false),
                                        child: const Text('Cancel'),
                                      ),
                                      FilledButton(
                                        onPressed: () =>
                                            Navigator.pop(context, true),
                                        child: const Text('Export base PDF'),
                                      ),
                                    ],
                                  ),
                                );
                                if (proceed != true) return;
                              }
                              await FileGateway().save(
                                'Note-recovery.pdf',
                                await s.exportSnapshot(withoutInk: omitInk),
                                'application/pdf',
                              );
                            } catch (e) {
                              if (mounted) _message('$e');
                            }
                          },
                          child: const Text('Recover PDF'),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          if (_compactEditor && _busy)
            const Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: LinearProgressIndicator(minHeight: 2),
            ),
          if (!_showChrome && DocumentTabsChrome.action(context) != null)
            Positioned(
              left: 8,
              top: 8,
              child: SafeArea(
                child: IconButton.filledTonal(
                  tooltip: _compactEditor
                      ? 'Open documents'
                      : 'Show document tabs',
                  onPressed: DocumentTabsChrome.action(context),
                  icon: const Icon(Icons.tab),
                ),
              ),
            ),
          if (!_showChrome)
            PositionedDirectional(
              top: 8,
              end: 8,
              child: SafeArea(
                child: SizedBox(
                  key: _showBarsKey,
                  width: 48,
                  height: 48,
                  child: IconButton.filledTonal(
                    tooltip: 'Show toolbars',
                    onPressed: () => setState(() => _showChrome = true),
                    icon: const Icon(Icons.fullscreen_exit),
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}
