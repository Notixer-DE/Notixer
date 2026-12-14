import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:path/path.dart' as p;
import '../data/catalog.dart';
import '../data/drawing_preferences.dart';
import '../data/ink.dart';
import '../data/keyboard_shortcuts.dart';
import '../data/knowledge.dart';
import '../data/markdown_document.dart';
import '../data/notebook.dart';
import '../data/quick_todos.dart';
import '../data/templates.dart';
import 'notebook_sync.dart';
import 'sync_revision.dart';

/// Reuse the encrypted revision/conflict protocol for individually addressable
/// templates and preferences. Staging archives never appear as user documents.
class LibraryExtrasSync {
  LibraryExtrasSync(
    this.repository,
    this.remote, {
    this.onProgress,
    this.cachedAccountId,
    this.syncSettings = true,
    bool? syncPdfPages,
  }) : syncPdfPages = syncPdfPages ?? syncSettings;
  final LocalNotebookRepository repository;
  final RevisionRemote remote;
  final String? cachedAccountId;
  final void Function(String)? onProgress;
  final bool syncSettings, syncPdfPages;
  static const _readingPositionsFile = '.reading-positions.json';
  static final _epoch = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
  static String _id(String kind, String key) => libraryExtraId(kind, key);
  static const _preferenceFiles = [
    KeyboardShortcuts.fileName,
    '.drawing-preferences.json',
    _readingPositionsFile,
    '.display-preferences.json',
  ];
  Iterable<String> get _files => [
    '.knowledge.json',
    QuickTodoStore.fileName,
    '.library.json',
    for (final name in _preferenceFiles)
      if (syncSettings || syncPdfPages && name == _readingPositionsFile) name,
  ];
  static bool _isSetting(String kind) =>
      kind == 'knowledge' ||
      kind == 'preset' ||
      _preferenceFiles.contains(kind);
  bool _includes(String kind, String key) {
    if (kind == _readingPositionsFile && key.startsWith('pages.')) {
      return syncPdfPages;
    }
    return syncSettings || !_isSetting(kind);
  }

  bool _includesExtra(Notebook note) {
    final metadata = jsonDecode(note.tags.single) as Map;
    return _includes(metadata['kind'] as String, metadata['key'] as String);
  }

  static String _kindOf(Notebook note) =>
      (jsonDecode(note.tags.single) as Map)['kind'] as String;

  /// Archive the original notice in place so later syncs retain its identity.
  static Future<void> resolveSettingConflict(
    LocalNotebookRepository repository,
    String id, {
    required bool accept,
  }) async {
    final snapshot = await repository.snapshotForSync(id);
    if (snapshot == null) {
      throw const FormatException('Conflict note is missing.');
    }
    final (note, bytes) = await LocalNotebookRepository.decodeValidated(
      snapshot.archive,
    );
    if (!note.isSettingsConflict || note.isArchivedSettingsConflict) {
      throw const FormatException(
        'This note is not an open settings conflict.',
      );
    }
    final folder = await repository.catalog.ensureFolder(
      'Archived settings conflicts',
    );
    if (accept) {
      final source = (await decodeMarkdownAsync(bytes)).source;
      final match = RegExp(
        r'^```json\r?\n([\s\S]*?)\r?\n```[ \t]*$',
        multiLine: true,
      ).firstMatch(source);
      if (match == null) {
        throw const FormatException('The alternative setting is missing.');
      }
      final record = jsonDecode(match[1]!);
      if (record is! Map ||
          record['setting'] is! String ||
          record['key'] is! String ||
          !record.containsKey('value')) {
        throw const FormatException('Invalid alternative setting.');
      }
      final kind = record['setting'] as String, key = record['key'] as String;
      final value = record['value'];
      _validate(kind, key, value);
      await _applyAlternative(repository, kind, key, value);
    }
    final archived = await LocalNotebookRepository.encodeAsync(
      note.copy(
        folderId: folder.id,
        folderName: folder.name,
        tags: [
          for (final tag in note.tags)
            if (tag != 'Sync conflict') tag,
          archivedSettingsConflictTag,
        ],
      ),
      bytes,
    );
    await repository.applySync(id, snapshot.raw, archived);
  }

  static Future<void> _applyAlternative(
    LocalNotebookRepository repository,
    String kind,
    String key,
    Object? value,
  ) async {
    final catalog = repository.catalog;
    await catalog.load();
    switch (kind) {
      case 'knowledge':
        final store = KnowledgeStore(repository);
        await store.load();
        if (key == 'journalTemplate') {
          if (value != null &&
              !store.templates.any((template) => template.id == value)) {
            throw const FormatException(
              'The alternative journal template is missing.',
            );
          }
          store.journalTemplate = value as String?;
        } else {
          store.automaticBackups = value as bool;
        }
        await store.save();
      case 'preset':
        final index = int.parse(key);
        if (index >= catalog.presets.length) {
          throw const FormatException(
            'The alternative pen preset is unavailable.',
          );
        }
        await catalog.setPreset(
          index,
          PenPreset.fromJson(Map<String, dynamic>.from(value as Map)),
        );
      case '.drawing-preferences.json':
        final drawing = catalog.drawingPreferences;
        switch (key) {
          case 'values.lastTool':
            drawing.rememberTool(
              DrawingToolChoice.fromJson(
                Map<String, dynamic>.from(value as Map),
              ),
            );
            await drawing.flush();
          case 'values.wholeStrokeEraser':
            await drawing.setWholeStrokeEraser(value as bool);
          case 'values.straightStrokes':
            await drawing.setStraightStrokes(value as bool);
          case 'values.straightStrokesInk':
            await drawing.setStraightStrokes(value as bool, tool: 'ink');
          case 'values.straightStrokesHighlight':
            await drawing.setStraightStrokes(value as bool, tool: 'highlight');
          default:
            await drawing.setPressureSensitive(
              key.substring('pressureSensitive.'.length),
              value as bool,
            );
        }
      case KeyboardShortcuts.fileName:
        final file = File(
          p.join(repository.directory.path, KeyboardShortcuts.fileName),
        );
        final before = await _readLocalFile(file);
        final existing = before == null
            ? <String, dynamic>{}
            : jsonDecode(utf8.decode(before)) as Map<String, dynamic>;
        final updated = _shortcutSettings({
          ...existing,
          key.substring('values.'.length): value,
        });
        await _ExtrasChanges().replace(
          file,
          before,
          Uint8List.fromList(utf8.encode(jsonEncode(updated))),
        );
      case '.reading-positions.json':
        if (key.startsWith('pages.')) {
          await catalog.readingPositions.save({
            key.substring('pages.'.length): value as int,
          });
        } else {
          await catalog.readingPositions.saveMarkdown(
            key.substring('markdown.'.length),
            (value as num).toDouble(),
          );
        }
      case '.display-preferences.json':
        await catalog.displayPreferences.set(
          key.substring('values.'.length),
          value!,
        );
      default:
        throw const FormatException(
          'This conflict does not contain a setting.',
        );
    }
  }

  static Future<void> clearStagingHistory(Directory library) async {
    for (final name in ['.trash', '.history']) {
      final directory = Directory(p.join(library.path, '.sync-extras', name));
      if (await directory.exists()) await directory.delete(recursive: true);
    }
  }

  Future<SyncReport> run({bool onlyIfChanged = false}) async {
    final cached = cachedAccountId;
    if (onlyIfChanged && cached != null) {
      await repository.catalog.load();
      await repository.flush();
      if (!repository.catalog.needsSyncRestore && await _unchanged(cached)) {
        return SyncReport(skipped: true);
      }
    }
    final directory = Directory(
      p.join(repository.directory.path, '.sync-extras'),
    );
    await directory.create(recursive: true);
    bool isBaseline(String name) =>
        name.endsWith('.noter') ||
        (name.startsWith('.sync-state-') && name.endsWith('.json'));
    final backup = await Directory.systemTemp.createTemp('notixer-extras-');
    final saved = <String>{};
    try {
      await for (final file in directory.list(followLinks: false)) {
        final name = p.basename(file.path);
        if (file is File && isBaseline(name)) {
          await file.copy(p.join(backup.path, name));
          saved.add(name);
        }
      }
      try {
        return await _run(onlyIfChanged: onlyIfChanged);
      } catch (_) {
        // Archives and revision state describe the same baseline.
        await for (final file in directory.list(followLinks: false)) {
          final name = p.basename(file.path);
          if (file is File && isBaseline(name) && !saved.contains(name)) {
            await file.delete();
          }
        }
        for (final name in saved) {
          final path = p.join(directory.path, name);
          final restored = await File(
            p.join(backup.path, name),
          ).copy('$path.tmp');
          await restored.rename(path);
        }
        rethrow;
      }
    } finally {
      await backup.delete(recursive: true);
      try {
        await clearStagingHistory(repository.directory);
      } on FileSystemException {
        // Staging history can be removed after the next sync or disconnect.
      }
    }
  }

  File _fingerprintFile(String accountId) {
    final account = sha256.convert(utf8.encode(accountId));
    return File(
      p.join(
        repository.directory.path,
        '.sync-extras',
        '.local-fingerprint-$account',
      ),
    );
  }

  Future<bool> _unchanged(String accountId) async {
    final file = _fingerprintFile(accountId);
    return await file.exists() &&
        await file.readAsString() == await _fingerprint();
  }

  Future<String> _fingerprint() async {
    final parts = <String>[];
    for (final name in _files) {
      final file = File(p.join(repository.directory.path, name));
      parts.add(
        '$name:${await file.exists() ? sha256.convert(await file.readAsBytes()) : 'missing'}',
      );
    }
    final templates = repository.templates.directory;
    if (await templates.exists()) {
      await for (final file in templates.list()) {
        if (file is! File || !file.path.endsWith('.template')) continue;
        final stat = await file.stat();
        parts.add(
          '${p.basename(file.path)}:${stat.size}:${stat.modified.microsecondsSinceEpoch}:${stat.changed.microsecondsSinceEpoch}',
        );
      }
    }
    parts.sort();
    return sha256
        .convert(
          utf8.encode('$syncSettings:$syncPdfPages\n${parts.join('\n')}'),
        )
        .toString();
  }

  Future<SyncReport> _run({required bool onlyIfChanged}) async {
    onProgress?.call(
      syncSettings
          ? 'Checking quick to-dos, templates and preferences …'
          : syncPdfPages
          ? 'Checking quick to-dos, templates, library organization and PDF pages …'
          : 'Checking quick to-dos, templates and library organization …',
    );
    await repository.catalog.load();
    await repository.catalog.readingPositions.load();
    await repository.flush();
    await repository.catalog.readingPositions.flush();
    final staging = LocalNotebookRepository(
      Directory(p.join(repository.directory.path, '.sync-extras')),
      clock: () => _epoch,
    );
    final before = <String, Uint8List?>{};
    for (final name in _files) {
      final file = File(p.join(repository.directory.path, name));
      before[name] = await file.exists() ? await file.readAsBytes() : null;
    }
    final knowledge = KnowledgeStore(repository);
    await knowledge.load();
    await repository.catalog.load();
    // A recovered catalog holds placeholder folders/presets, not user intent.
    // Treat it like a missing file so it is never uploaded as deletions or
    // default presets; incoming records may still restore it locally. This
    // also covers a catalog rewritten from placeholders before that restore.
    final catalogRecovering = repository.catalog.needsSyncRestore;
    final foldersRecovering = repository.catalog.needsFolderSyncRestore;
    final hasCatalog = before['.library.json'] != null && !foldersRecovering;
    final sessionRemote = remote is SyncSessionRemote
        ? remote
        : SyncSessionRemote(remote);
    final account = await sessionRemote.accountId();
    final fingerprintFile = _fingerprintFile(account);
    if (onlyIfChanged &&
        !catalogRecovering &&
        cachedAccountId == null &&
        await _unchanged(account)) {
      return SyncReport(skipped: true);
    }
    final remoteIds = (await sessionRemote.list()).map((r) => r.noteId).toSet();
    final expected = <String>{};
    final old = {for (final note in await staging.list()) note.id: note};
    // Last synced value of a record, used while local folder IDs are lost.
    Future<Object?> synced(String id) async {
      if (!old.containsKey(id)) return null;
      final snapshot = await staging.snapshotForSync(id);
      if (snapshot == null) return null;
      final (_, bytes) = await LocalNotebookRepository.decodeValidated(
        snapshot.archive,
      );
      return jsonDecode((await decodeMarkdownAsync(bytes)).source);
    }

    Future<void> stage(
      String kind,
      String key,
      String title,
      Uint8List bytes, {
      InkDocument? ink,
      String paper = 'markdown',
      bool preferRemote = false,
    }) async {
      if (!_includes(kind, key)) return;
      Notebook? conflict;
      if (kind == 'view') {
        conflict = old.values
            .where(
              (note) =>
                  note.id.startsWith('extra_conflict_') &&
                  note.title == key &&
                  (jsonDecode(note.tags.single) as Map)['kind'] == kind,
            )
            .firstOrNull;
      } else if (kind == 'markdown' || kind.startsWith('pdf.')) {
        final previous = old[key];
        if (previous != null &&
            key.startsWith('extra_conflict_') &&
            (jsonDecode(previous.tags.single) as Map)['kind'] == kind) {
          conflict = previous;
        }
      }
      final id = conflict?.id ?? _id(kind, key);
      expected.add(id);
      if (preferRemote && !old.containsKey(id) && remoteIds.contains(id)) {
        return;
      }
      final note = Notebook(
        id: id,
        title: kind == 'view' ? conflict?.title ?? title : title,
        created: _epoch,
        modified: _epoch,
        paper: paper,
        tags:
            conflict?.tags ??
            [
              jsonEncode({'kind': kind, 'key': key}),
            ],
      );
      final archive = await LocalNotebookRepository.encodeAsync(
        note,
        bytes,
        ink: ink,
      );
      final existing = old[id] == null
          ? null
          : await staging.snapshotForSync(id);
      if (existing != null &&
          await archiveDigestAsync(existing.archive) ==
              await archiveDigestAsync(archive)) {
        return;
      }
      if (ink == null) {
        await staging.save(note, bytes);
      } else {
        await staging.saveWithInk(note, bytes, ink);
      }
    }

    Future<void> value(
      String kind,
      String key,
      Object? data, {
      String? title,
      bool preferRemote = false,
    }) => stage(
      kind,
      key,
      title ?? '$kind: $key',
      MarkdownDocument(jsonEncode(data)).encode(),
      preferRemote: preferRemote,
    );
    if (before['.knowledge.json'] != null) {
      for (final template in knowledge.templates) {
        await stage(
          'markdown',
          template.id,
          template.name,
          MarkdownDocument(template.source).encode(),
          preferRemote:
              template.id == 'daily' &&
              template.source ==
                  KnowledgeStore(repository).templates.single.source,
        );
      }
      for (final view in knowledge.views) {
        final data = Map<String, dynamic>.from(view.toJson());
        if (view.folder.isNotEmpty) {
          data['folderName'] = repository.catalog.folderName(view.folder);
          data['folder'] = '';
          if (data['folderName'] == null) {
            final previous = foldersRecovering
                ? await synced(_id('view', view.name))
                : null;
            if (previous is Map) {
              // Keep the synced folder instead of publishing a lost local ID.
              data['folderName'] = previous['folderName'];
              data['folder'] = previous['folder'] ?? '';
            } else {
              data['folder'] = view.folder;
            }
          }
        }
        await value('view', view.name, data);
      }
      await value(
        'knowledge',
        'journalTemplate',
        knowledge.journalTemplate,
        preferRemote: knowledge.journalTemplate == 'daily',
      );
      await value(
        'knowledge',
        'automaticBackups',
        knowledge.automaticBackups,
        preferRemote: knowledge.automaticBackups,
      );
    }
    final quickTodos = QuickTodoStore(repository.directory);
    for (final todo in QuickTodoStore.decode(
      before[QuickTodoStore.fileName],
    ).values) {
      var project = repository.catalog.folderName(todo.project);
      if (project == null && todo.project != null && foldersRecovering) {
        // The folder ID is unknown only because the catalog was lost.
        final previous = await synced(_id('quick-todo', todo.id));
        if (previous is Map && previous['project'] is String) {
          project = previous['project'] as String;
        }
      }
      await value(
        'quick-todo',
        todo.id,
        todo.withProject(project).toJson(),
        title: 'Quick to-do',
      );
    }
    if (hasCatalog) {
      for (final folder in repository.catalog.folders) {
        await value('folder', folder.name.toLowerCase(), folder.name);
      }
    }
    if (syncSettings && !catalogRecovering && before['.library.json'] != null) {
      for (var i = 0; i < repository.catalog.presets.length; i++) {
        await value(
          'preset',
          '$i',
          repository.catalog.presets[i].toJson(),
          preferRemote:
              i < 3 &&
              jsonEncode(repository.catalog.presets[i].toJson()) ==
                  jsonEncode(
                    LibraryCatalog(File('unused')).presets[i].toJson(),
                  ),
        );
      }
    }
    final shortcutSettings = _readShortcutSettings(
      before[KeyboardShortcuts.fileName],
    );
    for (final name in _preferenceFiles) {
      final bytes = before[name];
      if (bytes == null ||
          (name == KeyboardShortcuts.fileName && shortcutSettings == null)) {
        continue;
      }
      final json = switch (name) {
        KeyboardShortcuts.fileName => {
          'version': 1,
          'values': shortcutSettings,
        },

        '.drawing-preferences.json' =>
          repository.catalog.drawingPreferences.toJson(),
        '.reading-positions.json' =>
          repository.catalog.readingPositions.toJson(),
        _ => repository.catalog.displayPreferences.toJson(),
      };
      if (json['version'] != 1) {
        throw const FormatException('Unsupported preference version.');
      }
      for (final section in json.entries.where(
        (entry) => entry.key != 'version',
      )) {
        final values = section.value as Map;
        for (final entry in values.entries) {
          if (section.key == 'values' && entry.key == 'pressureSensitive') {
            for (final pressure in (entry.value as Map).entries) {
              await value(
                name,
                'pressureSensitive.${pressure.key}',
                pressure.value,
              );
            }
          } else {
            await value(name, '${section.key}.${entry.key}', entry.value);
          }
        }
      }
    }
    final pdfBefore = <String, Uint8List>{};
    for (final template in (await repository.templates.list()).where(
      (t) => !t.builtIn,
    )) {
      final snapshot = await repository.templates.syncSnapshot(template.id);
      pdfBefore[template.id] = snapshot.$4;
      await stage(
        'pdf.${template.kind.name}',
        template.id,
        template.name,
        snapshot.$2,
        paper: 'pdf',
        ink: snapshot.$3,
      );
    }
    if (repository.templates.readErrors.isNotEmpty) {
      throw const SyncFailure(
        'Some templates are unreadable. Sync stopped without deleting them.',
      );
    }
    for (final note in old.values.where(
      (note) => !expected.contains(note.id),
    )) {
      final kind = _kindOf(note);
      if (!_includesExtra(note)) continue;
      // Unset optional values are not deletions. In-app resets explicitly write
      // their defaults; corrupt/missing device files must not erase other devices.
      if (kind.startsWith('.') ||
          kind == 'quick-todo' ||
          kind == 'preset' ||
          ((kind == 'markdown' || kind == 'knowledge' || kind == 'view') &&
              before['.knowledge.json'] == null) ||
          (kind == 'folder' && !hasCatalog)) {
        continue;
      }
      await staging.delete(note.id);
    }
    final report = await NotebookSync(
      staging,
      sessionRemote,
      extras: true,
      onProgress: onProgress,
      includeNote: syncSettings && syncPdfPages
          ? null
          : (id, remoteNote) async {
              // Extra IDs hash the record type. For an unseen record, inspect its
              // metadata before allowing its revisions into the local baseline.
              if (expected.contains(id)) return true;
              final note = old[id] ?? await remoteNote();
              return note != null && _includesExtra(note);
            },
    ).run();
    // All incoming records are validated before applying any preference.
    final records =
        <
          ({
            Notebook note,
            String kind,
            String key,
            Uint8List bytes,
            InkDocument? ink,
          })
        >[];
    for (final note in await staging.list()) {
      final metadata = jsonDecode(note.tags.single) as Map;
      final kind = metadata['kind'] as String, key = metadata['key'] as String;
      if (!_includes(kind, key)) continue;
      final snapshot = await staging.snapshotForSync(note.id);
      final (_, bytes, ink) = await LocalNotebookRepository.decodeInkValidated(
        snapshot!.archive,
      );
      if (kind.startsWith('pdf.')) {
        if (!note.isPdf || !['pdf.page', 'pdf.notebook'].contains(kind)) {
          throw const FormatException('Invalid synced template.');
        }
        templateName(note.title);
        if (!RegExp(r'^[a-zA-Z0-9_-]{1,100}$').hasMatch(key) ||
            key.startsWith('starter_')) {
          throw const FormatException('Invalid template identity.');
        }
      } else {
        if (!note.isMarkdown) {
          throw const FormatException('Invalid synced setting.');
        }
        final doc = await decodeMarkdownAsync(bytes);
        if (kind == 'markdown' && key.isEmpty) {
          throw const FormatException('Invalid Markdown template identity.');
        }
        if (kind != 'markdown') _validate(kind, key, jsonDecode(doc.source));
      }
      records.add((note: note, kind: kind, key: key, bytes: bytes, ink: ink));
    }
    // Remote I/O must not overwrite an external writer's changes.
    await repository.flush();
    for (final name in _files) {
      final file = File(p.join(repository.directory.path, name));
      final current = await file.exists() ? await file.readAsBytes() : null;
      if (!listEquals(current, before[name])) {
        throw const SyncFailure(
          'Preferences changed during sync. Sync again to preserve both edits.',
        );
      }
    }
    final changes = _ExtrasChanges();
    try {
      final nextTemplates = <MarkdownTemplate>[];
      final nextViews = <KnowledgeView>[];
      final remoteTodos = <String, QuickTodo>{};
      final readingPositions = repository.catalog.readingPositions.toJson();
      final settings = <String, Map<String, dynamic>>{
        for (final name in _preferenceFiles)
          if (before[name] != null &&
              (name != KeyboardShortcuts.fileName || shortcutSettings != null))
            name: name == _readingPositionsFile
                ? {
                    'version': 1,
                    'pages': Map<String, dynamic>.from(
                      readingPositions['pages'] as Map,
                    ),
                    'markdown': Map<String, dynamic>.from(
                      readingPositions['markdown'] as Map,
                    ),
                  }
                : {
                    'version': 1,
                    'values': <String, dynamic>{
                      if (name == '.display-preferences.json')
                        ...repository.catalog.displayPreferences.localValues,
                    },
                  },
      };
      final livePdf = <String>{};
      final folderNames = <String>{};
      bool hasKnowledge = before['.knowledge.json'] != null;
      for (final record in records.where(
        (r) => r.kind == 'folder' && r.note.id == _id(r.kind, r.key),
      )) {
        final name =
            jsonDecode((await decodeMarkdownAsync(record.bytes)).source)
                as String;
        folderNames.add(name.toLowerCase());
        final existing = repository.catalog.projectFolder(null, name);
        if (existing?.name == name) continue;
        final folder = await changes.track(
          repository.catalog.file,
          () => repository.catalog.ensureFolder(name),
          expected: () => before['.library.json'],
        );
        if (folder.name != name) {
          await changes.track(
            repository.catalog.file,
            () => repository.catalog.renameFolder(folder.id, name),
          );
        }
      }
      for (final record in records) {
        final conflict = record.note.id != _id(record.kind, record.key);
        if (record.kind.startsWith('pdf.')) {
          final id = conflict ? record.note.id : record.key;
          livePdf.add(id);
          await changes.track(_templateFile(id), () async {
            await repository.templates.applySynced(
              id,
              record.note.title,
              TemplateKind.values.byName(record.kind.substring(4)),
              record.bytes,
              record.ink,
              pdfBefore[id],
            );
          }, expected: () => pdfBefore[id]);
          continue;
        }
        final document = await decodeMarkdownAsync(record.bytes);
        if (record.kind == 'markdown') {
          hasKnowledge = true;
          nextTemplates.add(
            MarkdownTemplate(
              conflict ? record.note.id : record.key,
              record.note.title,
              document.source,
            ),
          );
          continue;
        }
        final data = jsonDecode(document.source);
        if (record.kind == 'quick-todo') {
          final todo = QuickTodo.fromJson(record.key, data);
          final current = remoteTodos[todo.id];
          if (current == null || todo.supersedes(current)) {
            remoteTodos[todo.id] = todo;
          }
        } else if (record.kind == 'view') {
          hasKnowledge = true;
          final map = Map<String, dynamic>.from(data as Map);
          map['name'] = conflict ? record.note.title : record.key;
          final folderName = map.remove('folderName');
          if (folderName is String) {
            final normalized = folderName.toLowerCase();
            final folder = folderNames.contains(normalized)
                ? repository.catalog.projectFolder(null, folderName)
                : null;
            map['folder'] =
                folder?.id ??
                'missing:${sha256.convert(utf8.encode(normalized))}';
          }
          nextViews.add(KnowledgeView.fromJson(map));
        } else if (!conflict) {
          if (record.kind == 'knowledge') {
            hasKnowledge = true;
            if (record.key == 'journalTemplate') {
              knowledge.journalTemplate = data as String?;
            }
            if (record.key == 'automaticBackups') {
              knowledge.automaticBackups = data as bool;
            }
          } else if (record.kind == 'preset') {
            final index = int.parse(record.key);
            if (index < repository.catalog.presets.length) {
              final preset = PenPreset.fromJson(
                Map<String, dynamic>.from(data as Map),
              );
              if (jsonEncode(repository.catalog.presets[index].toJson()) !=
                  jsonEncode(preset.toJson())) {
                await changes.track(
                  repository.catalog.file,
                  () => repository.catalog.setPreset(index, preset),
                  expected: () => before['.library.json'],
                );
              }
            }
          } else if (record.kind.startsWith('.')) {
            final target = settings.putIfAbsent(
              record.kind,
              () => record.kind == '.reading-positions.json'
                  ? {
                      'version': 1,
                      'pages': <String, dynamic>{},
                      'markdown': <String, dynamic>{},
                    }
                  : {'version': 1},
            );
            final split = record.key.indexOf('.');
            var section = record.key.substring(0, split);
            var key = record.key.substring(split + 1);
            if (section == 'pressureSensitive') {
              final values =
                  target.putIfAbsent('values', () => <String, dynamic>{})
                      as Map;
              (values.putIfAbsent(
                        'pressureSensitive',
                        () => <String, dynamic>{},
                      )
                      as Map)[key] =
                  data;
            } else {
              (target.putIfAbsent(section, () => <String, dynamic>{})
                      as Map)[key] =
                  data;
            }
          }
        } else if (record.kind != 'folder') {
          // Keep concurrent setting values visible and portable for manual review.
          final conflictId = 'settings_${record.note.id}';
          final marker = File(p.join(staging.directory.path, '.$conflictId'));
          if (await marker.exists()) continue;
          final current = await repository.snapshotForSync(conflictId);
          final trashed = await File(
            p.join(repository.directory.path, '.trash', '$conflictId.noter'),
          ).exists();
          if (current == null && !trashed) {
            final now = DateTime.now();
            final archive = await LocalNotebookRepository.encodeAsync(
              Notebook(
                id: conflictId,
                title:
                    'Settings conflict · ${_settingName(record.kind, record.key)}',
                created: now,
                modified: now,
                paper: 'markdown',
                tags: const ['Sync conflict'],
              ),
              MarkdownDocument(
                '# Sync setting conflict\n\nBoth versions were preserved. Review this alternative before changing the current setting.\n\n```json\n${const JsonEncoder.withIndent('  ').convert({'setting': record.kind, 'key': record.key, 'value': data})}\n```\n',
              ).encode(),
            );
            await changes.track(
              File(p.join(repository.directory.path, '$conflictId.noter')),
              () => repository.applySync(conflictId, null, archive),
              expected: () => null,
            );
          }
          await changes.replace(marker, null, Uint8List(0));
        }
      }
      for (final id in pdfBefore.keys.where((id) => !livePdf.contains(id))) {
        await changes.track(_templateFile(id), () async {
          await repository.templates.applySynced(
            id,
            '',
            TemplateKind.page,
            null,
            null,
            pdfBefore[id],
          );
        }, expected: () => pdfBefore[id]);
      }
      // Remove only folders which existed in this snapshot; note sync maps names.
      for (final folder
          in repository.catalog.folders
              .where((f) => !folderNames.contains(f.name.toLowerCase()))
              .toList()) {
        if (hasCatalog) {
          await changes.track(
            repository.catalog.file,
            () => repository.catalog.removeFolder(folder.id),
            expected: () => before['.library.json'],
          );
        }
      }
      final localTodos = <String, QuickTodo>{};
      for (final todo in remoteTodos.values) {
        final project = todo.project?.toLowerCase();
        final folder = repository.catalog.folders
            .where((folder) => folder.name.toLowerCase() == project)
            .firstOrNull;
        localTodos[todo.id] = todo.withProject(folder?.id);
      }
      await changes.track(
        File(p.join(repository.directory.path, QuickTodoStore.fileName)),
        () => quickTodos.applySync(before[QuickTodoStore.fileName], localTodos),
        expected: () => before[QuickTodoStore.fileName],
      );
      if (hasKnowledge) {
        knowledge.templates = nextTemplates;
        knowledge.views = nextViews;
        if (syncSettings &&
            !nextTemplates.any((t) => t.id == knowledge.journalTemplate)) {
          knowledge.journalTemplate = null;
        }
        await changes.track(
          knowledge.file,
          knowledge.save,
          expected: () => before['.knowledge.json'],
        );
      }
      for (final entry in settings.entries) {
        final file = File(p.join(repository.directory.path, entry.key));
        final data = entry.key == KeyboardShortcuts.fileName
            ? _shortcutSettings(entry.value['values'] as Map)
            : entry.value;
        final encoded = Uint8List.fromList(utf8.encode(jsonEncode(data)));
        await changes.replace(file, before[entry.key], encoded);
      }
      // Finish restoring the catalog once both folders and presets are applied.
      if (catalogRecovering && (syncSettings || foldersRecovering)) {
        await changes.track(
          File('${repository.catalog.file.path}.recovered'),
          () => repository.catalog.markSyncRestored(foldersOnly: !syncSettings),
        );
      }
      await repository.catalog.reload();
      await changes.replace(
        fingerprintFile,
        await _readLocalFile(fingerprintFile),
        Uint8List.fromList(utf8.encode(await _fingerprint())),
      );
    } catch (_) {
      try {
        await changes.rollback();
      } finally {
        await repository.catalog.reload();
      }
      rethrow;
    }
    return report;
  }

  File _templateFile(String id) =>
      File(p.join(repository.templates.directory.path, '$id.template'));

  static Map<String, dynamic>? _readShortcutSettings(Uint8List? bytes) {
    if (bytes == null) return null;
    try {
      final json = jsonDecode(utf8.decode(bytes));
      if (json is! Map) return null;
      final version = json['defaultsVersion'];
      final active =
          version is! int || version < KeyboardShortcuts.defaultsVersion
          ? KeyboardShortcuts.decodeBindings(json)
          : null;
      return {
        for (final action in AppShortcut.values)
          if (json.containsKey(action.name) &&
              KeyboardShortcuts.validSyncBinding(
                action.name,
                json[action.name],
              ))
            action.name: active == null || json[action.name] == null
                ? json[action.name]
                : active[action]?.toJson(),
      };
    } on FormatException {
      return null;
    }
  }

  static Map<String, dynamic> _shortcutSettings(Map data) => {
    'defaultsVersion': KeyboardShortcuts.defaultsVersion,
    for (final entry in data.entries)
      if (entry.key is String &&
          KeyboardShortcuts.validSyncBinding(entry.key as String, entry.value))
        entry.key as String: entry.value,
  };

  static String _settingName(String kind, String key) {
    final name = key.split('.').last;
    final readable = name.replaceAllMapped(
      RegExp(r'[A-Z]'),
      (match) => ' ${match[0]!.toLowerCase()}',
    );
    return switch (kind) {
      KeyboardShortcuts.fileName =>
        AppShortcut.values.where((action) => action.name == name).first.label,
      'preset' => 'Pen preset ${int.parse(name) + 1}',
      'knowledge' =>
        name == 'journalTemplate' ? 'Journal template' : 'Automatic backups',
      '.drawing-preferences.json' => 'Drawing · $readable',
      '.display-preferences.json' => 'Display · $readable',
      '.reading-positions.json' => 'Reading position',
      _ => readable,
    };
  }

  static void _validate(String kind, String key, dynamic data) {
    if (kind == 'folder') {
      if (data is! String || data.trim().isEmpty || data.length > 1024) {
        throw const FormatException('Invalid folder.');
      }
    } else if (kind == 'quick-todo') {
      QuickTodo.fromJson(key, data);
    } else if (kind == 'view') {
      KnowledgeView.fromJson(Map<String, dynamic>.from(data as Map));
    } else if (kind == 'preset') {
      if (int.tryParse(key) == null ||
          int.parse(key) < 0 ||
          int.parse(key) > 20) {
        throw const FormatException('Invalid preset.');
      }
      PenPreset.fromJson(Map<String, dynamic>.from(data as Map));
    } else if (kind == 'knowledge') {
      if (!(key == 'journalTemplate' && (data == null || data is String) ||
          key == 'automaticBackups' && data is bool)) {
        throw const FormatException('Invalid knowledge setting.');
      }
    } else if (kind == KeyboardShortcuts.fileName) {
      if (!key.startsWith('values.') ||
          !KeyboardShortcuts.validSyncBinding(
            key.substring('values.'.length),
            data,
          )) {
        throw const FormatException('Invalid keyboard shortcut.');
      }
    } else if (kind == '.drawing-preferences.json') {
      if (key == 'values.lastTool') {
        DrawingToolChoice.fromJson(Map<String, dynamic>.from(data as Map));
      } else if (![
            'values.wholeStrokeEraser',
            'values.straightStrokes',
            'values.straightStrokesInk',
            'values.straightStrokesHighlight',
            'pressureSensitive.ink',
            'pressureSensitive.highlight',
          ].contains(key) ||
          data is! bool) {
        throw const FormatException('Invalid drawing setting.');
      }
    } else if (kind == '.reading-positions.json') {
      if (!(key.startsWith('pages.') && data is int && data >= 0 ||
          key.startsWith('markdown.') &&
              data is num &&
              data.isFinite &&
              data >= 0)) {
        throw const FormatException('Invalid reading position.');
      }
    } else if (kind == '.display-preferences.json') {
      if (!key.startsWith('values.') ||
          (data is! bool &&
              (data is! num || !data.isFinite || data < .7 || data > 2.5))) {
        throw const FormatException('Invalid display setting.');
      }
    } else {
      throw const FormatException('Unknown synced preference.');
    }
  }
}

Future<Uint8List?> _readLocalFile(File file) async =>
    await file.exists() ? await file.readAsBytes() : null;

Future<String> _digestBytes(Uint8List bytes) {
  if (bytes.length < 128 * 1024) {
    return Future.value(sha256.convert(bytes).toString());
  }
  final transfer = TransferableTypedData.fromList([bytes]);
  return Isolate.run(
    () => sha256.convert(transfer.materialize().asUint8List()).toString(),
  );
}

Future<String?> _localDigest(String path) => Isolate.run(() async {
  final file = File(path);
  if (!await file.exists()) return null;
  return (await sha256.bind(file.openRead()).first).toString();
});

/// Captures only files changed by this commit, and rolls them back in reverse
/// order. A file edited while the commit was running remains the user's copy.
class _ExtrasChanges {
  final _writes = <String, ({Uint8List? before, String? digest})>{};

  Future<T> track<T>(
    File file,
    Future<T> Function() write, {
    Uint8List? Function()? expected,
  }) async {
    final previous = _writes[file.path];
    final current = previous == null
        ? await _readLocalFile(file)
        : previous.before;
    final before = expected == null ? current : expected();
    if (expected != null && !listEquals(current, before)) {
      throw const SyncFailure('Local data changed during sync. Please retry.');
    }
    final digest = previous == null
        ? (before == null ? null : await _digestBytes(before))
        : previous.digest;
    if (previous != null && await _localDigest(file.path) != digest) {
      throw const SyncFailure('Local data changed during sync. Please retry.');
    }
    final result = await write();
    final after = await _localDigest(file.path);
    if (digest != after) {
      _writes[file.path] = (before: before, digest: after);
    }
    return result;
  }

  Future<void> replace(File file, Uint8List? expected, Uint8List value) =>
      track(file, () async {
        if (!listEquals(expected, value)) {
          await _replaceLocalFile(file, value);
        }
      }, expected: () => expected);

  Future<void> rollback() async {
    var failed = false;
    for (final entry in _writes.entries.toList().reversed) {
      try {
        if (await _localDigest(entry.key) != entry.value.digest) {
          failed = true;
          continue;
        }
        await _replaceLocalFile(File(entry.key), entry.value.before);
      } on FileSystemException {
        failed = true;
      }
    }
    if (failed) {
      throw const SyncFailure(
        'Sync failed and some local changes could not be rolled back. Review local data before retrying.',
      );
    }
  }
}

Future<void> _replaceLocalFile(File file, Uint8List? bytes) async {
  if (bytes == null) {
    if (await file.exists()) await file.delete();
    return;
  }
  final temporary = File('${file.path}.${LocalNotebookRepository.newId()}.tmp');
  try {
    await file.parent.create(recursive: true);
    await temporary.writeAsBytes(bytes, flush: true);
    await temporary.rename(file.path);
  } finally {
    if (await temporary.exists()) await temporary.delete();
  }
}
