import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'reading_positions.dart';
import 'display_preferences.dart';
import 'drawing_preferences.dart';
import 'flashcard_profile_library.dart';

class NoteFolder {
  const NoteFolder(this.id, this.name);
  final String id, name;
  Map<String, Object> toJson() => {'id': id, 'name': name};
}

class PenPreset {
  const PenPreset(
    this.name,
    this.tool,
    this.color,
    this.width,
    this.opacity, {
    this.pressureSensitive = true,
  });
  final String name, tool;
  final int color;
  final double width, opacity;
  final bool pressureSensitive;
  Map<String, Object> toJson() => {
    'name': name,
    'tool': tool,
    'color': color,
    'width': width,
    'opacity': opacity,
    'pressureSensitive': pressureSensitive,
  };
  factory PenPreset.fromJson(Map<String, dynamic> value) {
    final preset = PenPreset(
      value['name'] as String,
      value['tool'] as String,
      value['color'] as int,
      (value['width'] as num).toDouble(),
      (value['opacity'] as num).toDouble(),
      pressureSensitive: value['pressureSensitive'] as bool? ?? true,
    );
    if (!['ink', 'highlight'].contains(preset.tool) ||
        preset.name.trim().isEmpty ||
        preset.name.length > 24 ||
        preset.color < 0 ||
        preset.color > 0xffffffff ||
        !preset.width.isFinite ||
        !preset.opacity.isFinite ||
        preset.width <= 0 ||
        preset.width > 40 ||
        preset.opacity < 0.05 ||
        preset.opacity > 1) {
      throw const FormatException('Invalid pen preset.');
    }
    return preset;
  }
}

class LibraryCatalog extends ChangeNotifier {
  LibraryCatalog(this.file)
    : displayPreferences = DisplayPreferences(
        File('${file.parent.path}/.display-preferences.json'),
      ),
      drawingPreferences = DrawingPreferences(
        File('${file.parent.path}/.drawing-preferences.json'),
      ),
      readingPositions = ReadingPositions(
        File('${file.parent.path}/.reading-positions.json'),
      ),
      flashcardProfiles = FlashcardProfileLibrary(
        File('${file.parent.path}/${FlashcardProfileLibrary.fileName}'),
      );
  final File file;
  final ReadingPositions readingPositions;
  final DisplayPreferences displayPreferences;
  final DrawingPreferences drawingPreferences;
  final FlashcardProfileLibrary flashcardProfiles;
  List<NoteFolder> _folders = [];
  Map<String, String> _formerFolderNames = {};
  static const _defaultPresets = [
    PenPreset('Writing', 'ink', 0xFF202020, 2, 1),
    PenPreset('Correction', 'ink', 0xFFBC2424, 2, 1),
    PenPreset('Highlight', 'highlight', 0xFFFFD740, 14, 0.35),
  ];
  List<PenPreset> _presets = _defaultPresets;
  List<NoteFolder> get folders => List.unmodifiable(_folders);
  List<PenPreset> get presets => List.unmodifiable(_presets);
  Future<void> _queue = Future.value();
  Future<void>? _loading;
  Future<void> flush() async {
    await _queue;
    await drawingPreferences.flush();
    await readingPositions.flush();
    await displayPreferences.flush();
    await flashcardProfiles.flush();
  }

  Future<void> reload() async {
    await flush();
    await drawingPreferences.reload();
    await readingPositions.reload();
    await displayPreferences.reload();
    _loading = null;
    await load();
    notifyListeners();
  }

  String? loadWarning;
  bool _needsSyncRestore = false, _needsFolderSyncRestore = false;

  /// True after a damaged catalog was replaced by placeholders until a sync
  /// restored folders and presets from other devices. Survives restarts so a
  /// catalog rewritten from placeholders is never uploaded as deletions.
  bool get needsSyncRestore => _needsSyncRestore;
  bool get needsFolderSyncRestore => _needsFolderSyncRestore;
  File get _restoreMarker => File('${file.path}.recovered');
  Future<void> load() => _loading ??= _loadSafely();
  Future<void> _loadSafely() async {
    loadWarning = null;
    try {
      await _load();
    } on FormatException catch (error) {
      await _recover(error);
    } on TypeError catch (error) {
      await _recover(error);
    }
    _needsSyncRestore = await _restoreMarker.exists();
    _needsFolderSyncRestore =
        _needsSyncRestore &&
        await _restoreMarker.readAsString() != 'folders-restored';
  }

  Future<void> _recover(Object error) async {
    // Optional library metadata must not prevent opening intact documents.
    // Preserve the source before replacing the in-memory catalog defaults.
    final backup = File('${file.path}.invalid');
    await _restoreMarker.writeAsString('', flush: true);
    if (await backup.exists()) {
      await backup.rename(
        '${backup.path}-${DateTime.now().microsecondsSinceEpoch}',
      );
    }
    await file.rename(backup.path);
    await _recoverReferencedFolders();
    loadWarning = 'Could not read the library catalog: $error';
  }

  Future<void> _recoverReferencedFolders() async {
    _folders = [];
    _formerFolderNames = {};
    // Keep IDs still referenced by documents, so notes stay in their folders
    // and folders restored by sync (matched by name) reuse the same identity.
    final source = recoverFolders;
    if (source != null) {
      try {
        final ids = <String>{}, names = <String>{};
        _folders = [
          for (final folder in await source())
            if (folder.name.trim().isNotEmpty &&
                !ids.contains(folder.id) &&
                names.add(folder.name.toLowerCase()) &&
                ids.add(folder.id))
              folder,
        ];
      } catch (_) {
        // Best effort only; sync can still restore folders by name.
      }
    }
  }

  /// Supplies folder identities still referenced by documents.
  Future<List<NoteFolder>> Function()? recoverFolders;

  /// Called by sync once remote folders and presets were applied locally.
  Future<void> markSyncRestored({bool foldersOnly = false}) async {
    if (foldersOnly && _needsSyncRestore) {
      await _restoreMarker.writeAsString('folders-restored', flush: true);
    } else {
      if (await _restoreMarker.exists()) await _restoreMarker.delete();
      _needsSyncRestore = false;
    }
    _needsFolderSyncRestore = false;
  }

  Future<void> _load() async {
    await drawingPreferences.load();
    await displayPreferences.load();
    if (!await file.exists()) {
      _folders = [];
      _formerFolderNames = {};
      _presets = _defaultPresets;
      if (await _restoreMarker.exists()) await _recoverReferencedFolders();
      return;
    }
    final json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    if (json['version'] != 1) {
      throw const FormatException('Unsupported library catalog.');
    }
    final folders = (json['folders'] as List)
        .map((v) => NoteFolder(v['id'] as String, v['name'] as String))
        .toList();
    final presets = (json['presets'] as List)
        .map((v) => PenPreset.fromJson(Map<String, dynamic>.from(v)))
        .toList();
    final formerNames = json['formerFolderNames'];
    _formerFolderNames = {
      if (formerNames is Map)
        for (final MapEntry(:key, :value) in formerNames.entries)
          if (key is String && value is String) key: value,
    };
    _folders = folders;
    _presets = presets;
    notifyListeners();
  }

  NoteFolder? projectFolder(String? id, String? savedName) {
    final byId = _folders.where((folder) => folder.id == id).firstOrNull;
    if (byId != null || savedName == null) return byId;
    final name = savedName.toLowerCase();
    final formerId = _formerFolderNames[name];
    final former = _folders
        .where((folder) => folder.id == formerId)
        .firstOrNull;
    final current = _folders
        .where((folder) => folder.name.toLowerCase() == name)
        .firstOrNull;
    // Legacy tasks use the prior name. An unknown, explicit ID may belong to
    // another device, where the current portable name is the best match.
    return id == null ? former ?? current : current ?? former;
  }

  String? folderName(String? id) {
    for (final folder in _folders) {
      if (folder.id == id) return folder.name;
    }
    return null;
  }

  Future<T> _change<T>(Future<T> Function() action) {
    final result = _queue.then((_) async {
      await load();
      return action();
    });
    _queue = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<void> _persist(
    List<NoteFolder> folders,
    List<PenPreset> presets, {
    Map<String, String>? formerFolderNames,
  }) async {
    final formerNames = formerFolderNames ?? _formerFolderNames;
    final snapshot = jsonEncode({
      'version': 1,
      'folders': folders.map((f) => f.toJson()).toList(),
      'presets': presets.map((p) => p.toJson()).toList(),
      if (formerNames.isNotEmpty) 'formerFolderNames': formerNames,
    });
    await file.parent.create(recursive: true);
    if (await file.exists() && await file.readAsString() == snapshot) return;
    final temporary = File('${file.path}.tmp');
    try {
      await temporary.writeAsString(snapshot, flush: true);
      await temporary.rename(file.path);
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
    _folders = folders;
    _presets = presets;
    _formerFolderNames = formerNames;
    notifyListeners();
  }

  Future<NoteFolder> ensureFolder(String name) => _change(() async {
    name = name.trim();
    if (name.isEmpty) {
      throw const FormatException('Please enter a folder name.');
    }
    for (final folder in _folders) {
      if (folder.name.toLowerCase() == name.toLowerCase()) return folder;
    }
    var next = DateTime.now().microsecondsSinceEpoch;
    final ids = _folders.map((folder) => folder.id).toSet();
    while (ids.contains('$next')) {
      next++;
    }
    final folder = NoteFolder('$next', name);
    await _persist([..._folders, folder], _presets);
    return folder;
  });
  Future<void> renameFolder(String id, String name) => _change(() async {
    name = name.trim();
    if (name.isEmpty ||
        _folders.any(
          (f) => f.id != id && f.name.toLowerCase() == name.toLowerCase(),
        )) {
      throw const FormatException(
        'The folder name is empty or already in use.',
      );
    }
    final current = folderName(id);
    if (current == null || current == name) return;
    final formerNames = Map<String, String>.of(_formerFolderNames);
    formerNames.putIfAbsent(current.toLowerCase(), () => id);
    await _persist(
      [for (final f in _folders) f.id == id ? NoteFolder(id, name) : f],
      _presets,
      formerFolderNames: formerNames,
    );
  });
  Future<void> removeFolder(String id) => _change(() async {
    await _persist(
      _folders.where((f) => f.id != id).toList(),
      _presets,
      formerFolderNames: Map.of(_formerFolderNames)
        ..removeWhere((_, folderId) => folderId == id),
    );
  });
  Future<void> restorePresets(List<PenPreset> presets) => _change(
    () => _persist(_folders, [
      for (final preset in presets) PenPreset.fromJson(preset.toJson()),
    ]),
  );

  Future<void> setPreset(int index, PenPreset preset) => _change(() async {
    // Reuse the parser's validation for values entered by the app, too.
    PenPreset.fromJson(preset.toJson());
    final updated = List<PenPreset>.of(_presets);
    updated[index] = preset;
    await _persist(_folders, updated);
  });
}
