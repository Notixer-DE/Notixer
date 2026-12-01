import 'dart:convert';
import 'dart:io';

/// Portable view state, stored separately from notebook archives and synced
/// as individual preference records. A damaged/missing preference file must never prevent PDF access.
class ReadingPositions {
  ReadingPositions(this.file);
  final File file;
  final Map<String, int> _pages = {};
  final Map<String, double> _markdown = {};
  final Map<String, double> _pdfZooms = {};
  File get _pdfZoomFile => File('${file.path}.pdf-zoom');
  Future<void>? _loading;
  bool _loaded = false;
  Future<void>? _queue;

  Future<void> _enqueue(Future<void> Function() action) {
    final previous = _queue;
    final result = previous == null ? action() : previous.then((_) => action());
    final settled = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _queue = settled;
    settled.then((_) {
      if (identical(_queue, settled)) _queue = null;
    });
    return result;
  }

  Map<String, dynamic> toJson() => {
    'version': 1,
    'pages': Map<String, int>.of(_pages),
    'markdown': Map<String, double>.of(_markdown),
  };
  Future<void> reload() => _enqueue(() async {
    await _loading;
    await _beginLoad();
  });

  Future<void> load() => _loading ?? (_loaded ? Future.value() : _beginLoad());

  Future<void> _beginLoad() {
    final pending = Future.wait([
      _load(),
      _loadPdfZooms(),
    ]).then<void>((_) {}).whenComplete(() => _loading = null);
    _loading = pending;
    return pending;
  }

  Future<void> _load() async {
    final pages = <String, int>{};
    final markdown = <String, double>{};
    try {
      if (!await file.exists()) return;
      final json = jsonDecode(await file.readAsString()) as Map;
      if (json['version'] != 1 || json['pages'] is! Map) return;
      for (final entry in (json['pages'] as Map).entries) {
        if (entry.key is String && entry.value is int && entry.value >= 0) {
          pages[entry.key as String] = entry.value as int;
        }
      }
      if (json['markdown'] is Map) {
        for (final entry in (json['markdown'] as Map).entries) {
          final value = entry.value;
          if (entry.key is String &&
              value is num &&
              value.isFinite &&
              value >= 0) {
            markdown[entry.key as String] = value.toDouble();
          }
        }
      }
    } on FormatException {
      // View preferences are disposable; document data is not.
    } on IOException {
      // Opening a document remains possible with unavailable preferences.
    } on TypeError {
      // Treat structurally invalid JSON like an absent preference file.
    } finally {
      _pages
        ..clear()
        ..addAll(pages);
      _markdown
        ..clear()
        ..addAll(markdown);
      _loaded = true;
    }
  }

  int pageFor(String id, int pageCount) =>
      (_pages[id] ?? 0).clamp(0, pageCount > 0 ? pageCount - 1 : 0);

  double? pdfZoom(String id) => _pdfZooms[id];

  Future<void> _loadPdfZooms() async {
    final values = <String, double>{};
    try {
      if (!await _pdfZoomFile.exists()) return;
      final json = jsonDecode(await _pdfZoomFile.readAsString());
      if (json is! Map<String, dynamic>) return;
      for (final entry in json.entries) {
        final zoom = entry.value;
        if (zoom is num && zoom.isFinite && zoom > 0) {
          values[entry.key] = zoom.toDouble();
        }
      }
    } on FormatException {
      // A damaged zoom preference must never prevent access to the document.
    } on IOException {
      // Zoom will use the viewer default.
    } finally {
      _pdfZooms
        ..clear()
        ..addAll(values);
    }
  }

  Future<void> savePdfZooms(Map<String, double> zooms) => _enqueue(() async {
    await load();
    final updated = {
      ..._pdfZooms,
      for (final entry in zooms.entries)
        if (entry.value.isFinite && entry.value > 0) entry.key: entry.value,
    };
    if (updated.length == _pdfZooms.length &&
        updated.entries.every((entry) => _pdfZooms[entry.key] == entry.value)) {
      return;
    }
    await _pdfZoomFile.parent.create(recursive: true);
    final temporary = File('${_pdfZoomFile.path}.tmp');
    await temporary.writeAsString(jsonEncode(updated), flush: true);
    await temporary.rename(_pdfZoomFile.path);
    _pdfZooms
      ..clear()
      ..addAll(updated);
  });

  double markdownOffset(String id) => _markdown[id] ?? 0;

  Future<void> saveMarkdown(String id, double offset) {
    if (!offset.isFinite || offset < 0) return Future.value();
    return _enqueue(() async {
      await load();
      if (_markdown[id] == offset) return;
      final next = {..._markdown, id: offset};
      await _write(_pages, next);
      _markdown
        ..clear()
        ..addAll(next);
    });
  }

  Future<void> _write(
    Map<String, int> pages,
    Map<String, double> markdown,
  ) async {
    await file.parent.create(recursive: true);
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(
      jsonEncode({'version': 1, 'pages': pages, 'markdown': markdown}),
      flush: true,
    );
    await temporary.rename(file.path);
  }

  /// Callers resolve duplicate views before saving: the active pane wins.
  Future<void> save(Map<String, int> pages) {
    final snapshot = Map<String, int>.from(pages);
    return _enqueue(() async {
      await load();
      final updated = {..._pages, ...snapshot};
      if (updated.length == _pages.length &&
          updated.entries.every((e) => _pages[e.key] == e.value)) {
        return;
      }
      await _write(updated, _markdown);
      _pages
        ..clear()
        ..addAll(updated);
    });
  }

  Future<void> flush() => _queue ?? Future.value();
}
