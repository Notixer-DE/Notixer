import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:isolate';
import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'markdown_document.dart';
import 'notebook.dart';
import 'quick_todos.dart';
import 'knowledge.dart';
import 'templates.dart';
import 'catalog.dart';
import 'document_task.dart';
import 'ink.dart';
import 'drawing_preferences.dart';
import 'display_preferences.dart';
import 'keyboard_shortcuts.dart';
import 'flashcard_deck.dart';

/// Complete, checksummed snapshots, separate from bounded per-note history.
/// Restore creates a namespaced collection of copies, never overwrites notes.
class LibraryBackup {
  LibraryBackup(this.repository);
  final LocalNotebookRepository repository;
  Directory get directory =>
      Directory(p.join(repository.directory.path, '.backups'));
  static const maxBytes = 512 * 1024 * 1024;
  static const _preferences = [
    KeyboardShortcuts.fileName,
    '.drawing-preferences.json',
    '.display-preferences.json',
  ];

  Future<Uint8List> snapshot() async {
    await repository.flush();
    await repository.templates.flush();
    final files = <String, Uint8List>{};
    var total = 0;
    final notes = await repository.list();
    if (repository.readErrors.isNotEmpty) {
      throw const FormatException(
        'Backup aborted: some library files could not be read. Previous snapshots are preserved.',
      );
    }
    for (final note in notes) {
      final bytes = await repository.exportArchive(note);
      total += bytes.length;
      if (total > maxBytes) {
        throw const FormatException(
          'Backup exceeds 512 MB. Export collections separately.',
        );
      }
      files['notes/${note.id}.noter'] = bytes;
    }
    for (final name in [
      '.knowledge.json',
      '.library.json',
      QuickTodoStore.fileName,
      ..._preferences,
    ]) {
      final file = File(p.join(repository.directory.path, name));
      if (await file.exists()) {
        files['settings/$name'] = await file.readAsBytes();
      }
    }
    final templates = Directory(
      p.join(repository.directory.path, '.templates'),
    );
    if (await templates.exists()) {
      await for (final file in templates.list(
        recursive: true,
        followLinks: false,
      )) {
        if (file is! File) continue;
        final relative = p
            .relative(file.path, from: templates.path)
            .split(p.separator)
            .join('/');
        files['templates/$relative'] = await file.readAsBytes();
      }
    }
    total = files.values.fold(0, (sum, bytes) => sum + bytes.length);
    if (total > maxBytes) throw const FormatException('Backup exceeds 512 MB.');
    return _encodeSnapshot(files);
  }

  Future<File> create() async {
    final bytes = await snapshot();
    await directory.create(recursive: true);
    final file = File(
      p.join(
        directory.path,
        'library-${DateTime.now().toUtc().toIso8601String().replaceAll(':', '-')}.zip',
      ),
    );
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsBytes(bytes, flush: true);
    await temporary.rename(file.path);
    await _prune(DateTime.now().toUtc());
    return file;
  }

  Future<void> _prune(DateTime now) async {
    final daily = <int>{}, weekly = <int>{};
    final today = now.millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;
    var recent = 0;
    for (final file in await list()) {
      if (!RegExp(
        r'^library-\d{4}-\d{2}-\d{2}T\d{2}-\d{2}-\d{2}\.\d+Z\.zip$',
      ).hasMatch(p.basename(file.path))) {
        continue;
      }
      final modified = (await file.lastModified()).toUtc();
      final day =
          modified.millisecondsSinceEpoch ~/ Duration.millisecondsPerDay;
      final age = today - day;
      final week = (day + 3) ~/ 7; // UTC weeks start on Monday.
      final keepDaily = age < 7 && daily.add(day);
      final keepWeekly = age >= 7 && age < 56 && weekly.add(week);
      if (recent++ >= 8 && !keepDaily && !keepWeekly) await file.delete();
    }
  }

  Future<List<File>> list() async {
    if (!await directory.exists()) return [];
    final files = await directory
        .list(followLinks: false)
        .where((file) => file is File && file.path.endsWith('.zip'))
        .cast<File>()
        .toList();
    final dated = [
      for (final file in files) (file, (await file.stat()).modified),
    ];
    dated.sort((a, b) {
      final order = b.$2.compareTo(a.$2);
      return order == 0 ? b.$1.path.compareTo(a.$1.path) : order;
    });
    return dated.map((entry) => entry.$1).toList();
  }

  Future<List<Notebook>> restore(Uint8List bytes) async {
    if (bytes.length > maxBytes) {
      throw const FormatException('Backup exceeds 512 MB.');
    }
    final transfer = TransferableTypedData.fromList([bytes]);
    final files = await Isolate.run(
      () => _decodeSnapshot(transfer.materialize().asUint8List()),
      debugName: 'noter:backup-restore',
    );
    // Validate the entire collection before writing the first restored note.
    final linkIds = <String, String>{};
    final decoded = [
      for (final entry in files.entries.where(
        (entry) => entry.key.startsWith('notes/'),
      ))
        await _decodeNote(entry.value, linkIds),
    ];
    final namespace = 'restored-${LocalNotebookRepository.newId()}';
    final noteIds = <String, String>{};
    final paths = <String>{};
    for (final (note, _, _) in decoded) {
      if (!MarkdownDocument.safePath('$namespace/${note.documentPath}')) {
        throw const FormatException('The restored document path is too long.');
      }
      if (!paths.add(note.documentPath)) {
        throw const FormatException('Ambiguous document paths in backup.');
      }
      if (noteIds.containsKey(note.id)) {
        throw const FormatException('Ambiguous document IDs in backup.');
      }
      noteIds[note.id] = LocalNotebookRepository.newId();
    }
    for (final (index, (note, payload, ink)) in decoded.indexed) {
      if (note.isFlashcardDeck) {
        decoded[index] = (
          note,
          await remapFlashcardSources(payload, noteIds),
          ink,
        );
      }
    }
    Map<String, dynamic>? settings;
    final knowledge = files['settings/.knowledge.json'];
    if (knowledge != null) {
      settings = jsonDecode(utf8.decode(knowledge)) as Map<String, dynamic>;
      validateKnowledgeSettings(settings);
    }
    final backupTodos = QuickTodoStore.decode(
      files['settings/${QuickTodoStore.fileName}'],
    );
    final pdfTemplates = [
      for (final entry in files.entries.where(
        (entry) =>
            entry.key.startsWith('templates/') &&
            entry.key.endsWith('.template'),
      ))
        await TemplateRepository.decodeArchive(entry.value),
    ];
    final backupFolders = <NoteFolder>[];
    final backupPresets = <PenPreset>[];
    final catalogBytes = files['settings/.library.json'];
    if (catalogBytes != null) {
      final catalog =
          jsonDecode(utf8.decode(catalogBytes)) as Map<String, dynamic>;
      if (catalog['version'] != 1 ||
          catalog['folders'] is! List ||
          catalog['presets'] is! List) {
        throw const FormatException('Invalid backup catalog.');
      }
      for (final row in catalog['folders']) {
        if (row is! Map ||
            row['id'] is! String ||
            row['name'] is! String ||
            (row['name'] as String).trim().isEmpty) {
          throw const FormatException('Invalid backup folder.');
        }
        backupFolders.add(
          NoteFolder(row['id'] as String, row['name'] as String),
        );
      }
      for (final row in catalog['presets']) {
        backupPresets.add(PenPreset.fromJson(Map<String, dynamic>.from(row)));
      }
    }
    final preferences = <String, Uint8List>{};
    for (final name in _preferences) {
      final bytes = files['settings/$name'];
      if (bytes == null) continue;
      final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      switch (name) {
        case '.drawing-preferences.json':
          DrawingPreferences.decodeValues(json);
        case '.display-preferences.json':
          DisplayPreferences.decodeValues(json);
        case KeyboardShortcuts.fileName:
          KeyboardShortcuts.decodeBindings(json);
      }
      preferences[name] = bytes;
    }
    final wasEmpty = (await repository.list()).isEmpty;
    final catalog = repository.catalog;
    await repository.flush();
    await catalog.load();
    final restorePresets =
        !await catalog.file.exists() || catalog.needsSyncRestore;
    final store = KnowledgeStore(repository);
    await store.load();
    final result = <Notebook>[];
    final folderIds = <String, String>{};
    for (final folder in backupFolders) {
      folderIds[folder.id] = (await repository.catalog.ensureFolder(
        folder.name,
      )).id;
    }
    for (final (note, payload, ink) in decoded) {
      final folder = note.folderName == null
          ? null
          : await repository.catalog.ensureFolder(note.folderName!);
      if (note.folderId != null && folder != null) {
        folderIds[note.folderId!] = folder.id;
      }
      final copy = Notebook(
        id: noteIds[note.id]!,
        title: note.title,
        created: note.created,
        modified: note.modified,
        paper: note.paper,
        lineColor: note.lineColor,
        folderId: folder?.id,
        folderName: folder?.name,
        tags: note.tags,
        learning: note.learning,
        linkPath: '$namespace/${note.documentPath}',
      );
      result.add(
        ink == null
            ? await repository.save(copy, payload)
            : await repository.saveWithInk(copy, payload, ink),
      );
    }
    if (restorePresets && backupPresets.isNotEmpty) {
      await catalog.restorePresets(backupPresets);
    }
    if (backupTodos.isNotEmpty) {
      await QuickTodoStore(repository.directory).change((tasks) {
        for (final todo in backupTodos.values) {
          final current = tasks[todo.id];
          if (current == null || todo.supersedes(current)) {
            tasks[todo.id] = todo.withProject(folderIds[todo.project]);
          }
        }
      });
    }
    if (settings != null) {
      final templateIds = <String, String>{};
      for (final row in settings['templates']) {
        final identical = store.templates.where(
          (t) => t.name == row['name'] && t.source == row['source'],
        );
        if (identical.isNotEmpty) {
          templateIds[row['id'] as String] = identical.first.id;
          continue;
        }
        final id = LocalNotebookRepository.newId();
        templateIds[row['id'] as String] = id;
        store.templates.add(
          MarkdownTemplate(id, row['name'] as String, row['source'] as String),
        );
      }
      for (final row in settings['views']) {
        final view = KnowledgeView.fromJson(Map<String, dynamic>.from(row));
        final folder =
            view.folder.isEmpty || view.folder == KnowledgeView.unfiled
            ? view.folder
            : folderIds[view.folder] ??
                  'missing:${sha256.convert(utf8.encode(view.folder))}';
        final restoredName = RegExp(
          '^${RegExp.escape(view.name)} '
          r'\(restored(?: [0-9]+)?\)$',
        );
        final duplicate = store.views.any(
          (existing) =>
              (existing.name == view.name ||
                  restoredName.hasMatch(existing.name)) &&
              existing.query == view.query &&
              existing.tag.toLowerCase() == view.tag.toLowerCase() &&
              existing.folder == folder &&
              existing.kind == view.kind &&
              existing.openTasks == view.openTasks &&
              existing.dateFilter == view.dateFilter &&
              existing.completedTasks == view.completedTasks,
        );
        if (duplicate) continue;
        var name = view.name;
        for (
          var suffix = 1;
          store.views.any((existing) => existing.name == name);
          suffix++
        ) {
          name = '${view.name} (restored${suffix == 1 ? '' : ' $suffix'})';
        }
        store.views.add(
          KnowledgeView(
            name,
            query: view.query,
            tag: view.tag,
            folder: folder,
            kind: view.kind,
            openTasks: view.openTasks,
            completedTasks: view.completedTasks,
            dateFilter: view.dateFilter,
          ),
        );
      }
      if (wasEmpty) {
        store.journalTemplate = templateIds[settings['journalTemplate']];
        store.automaticBackups = settings['automaticBackups'] as bool? ?? true;
      } else {
        store.journalTemplate ??= templateIds[settings['journalTemplate']];
      }
      await store.save();
    }
    for (final (template, bytes, ink) in pdfTemplates) {
      await repository.templates.restore(template, bytes, ink);
    }
    var restoredPreferences = false;
    for (final entry in preferences.entries) {
      final file = File(p.join(repository.directory.path, entry.key));
      if (await file.exists()) continue;
      await file.parent.create(recursive: true);
      final temporary = File(
        '${file.path}.${LocalNotebookRepository.newId()}.tmp',
      );
      try {
        await temporary.writeAsBytes(entry.value, flush: true);
        if (!await file.exists()) {
          await temporary.rename(file.path);
          restoredPreferences = true;
        }
      } finally {
        if (await temporary.exists()) await temporary.delete();
      }
    }
    if (restoredPreferences) await catalog.reload();
    return result;
  }
}

Future<(Notebook, Uint8List, InkDocument?)> _decodeNote(
  Uint8List entry,
  Map<String, String> linkIds,
) async {
  final (note, payload, ink) = await LocalNotebookRepository.decodeInkValidated(
    entry,
  );
  if (!note.isMarkdown) return (note, payload, ink);
  final document = await decodeMarkdownAsync(payload);
  if (!document.source.contains('<!-- notixer-task ')) {
    return (note, payload, ink);
  }
  final edits = await Isolate.run(() {
    final source = document.source;
    return [
      for (final offset in markdownTaskOffsets(source))
        if (documentTaskLinkId(source, offset) case final id?) (offset, id),
    ];
  }, debugName: 'noter:backup-task-links');
  if (edits.isEmpty) return (note, payload, ink);
  final replacements = [
    for (final (offset, id) in edits)
      (offset, linkIds.putIfAbsent(id, LocalNotebookRepository.newId)),
  ];
  final restored = await Isolate.run(() {
    var source = document.source;
    for (final (offset, id) in replacements.reversed) {
      source = setDocumentTaskLinkId(source, offset, id);
    }
    return document.copy(source: source).encode();
  }, debugName: 'noter:backup-task-remap');
  return (note, restored, ink);
}

/// Runs only while the app is alive; no unsupported background-service promise.
class AutomaticBackupScheduler {
  AutomaticBackupScheduler(this.repository, {this.prepare, this.isForeground});
  final LocalNotebookRepository repository;
  final Future<bool> Function()? prepare;
  final bool Function()? isForeground;
  Timer? _initial, _periodic;
  bool _running = false, _disposed = false;
  String? _fingerprint;
  void start() {
    _initial = Timer(const Duration(seconds: 30), check);
    _periodic = Timer.periodic(const Duration(minutes: 15), (_) => check());
  }

  Future<void> check() async {
    if (_disposed || _running || isForeground?.call() == false) return;
    _running = true;
    final backup = LibraryBackup(repository);
    try {
      final store = KnowledgeStore(repository);
      await store.load();
      if (!store.automaticBackups || _disposed) return;
      if (await prepare?.call() == false) {
        throw const FormatException(
          'Could not save open documents for backup.',
        );
      }
      await repository.flush();
      final inkTimes = await repository.pendingInkTimes();
      final notes = (await repository.list())
        ..sort((a, b) => a.id.compareTo(b.id));
      if (repository.readErrors.isNotEmpty) {
        throw const FormatException(
          'Some library files could not be read; automatic backup was not replaced.',
        );
      }
      final settings = await store.file.exists()
          ? await store.file.readAsString()
          : '';
      final catalogFile = repository.catalog.file;
      final catalog = await catalogFile.exists()
          ? await catalogFile.readAsString()
          : '';
      final templates = jsonEncode(
        (await repository.templates.list())
            .map((template) => template.toJson())
            .toList(),
      );
      final todosFile = File(
        p.join(repository.directory.path, QuickTodoStore.fileName),
      );
      final todos = await todosFile.exists()
          ? await todosFile.readAsString()
          : '';
      final preferences = [
        for (final name in LibraryBackup._preferences)
          File(p.join(repository.directory.path, name)),
      ];
      final fingerprint = sha256
          .convert(
            utf8.encode(
              jsonEncode([
                for (final note in notes)
                  [
                    note.id,
                    (inkTimes[note.id] ?? note.modified)
                        .toUtc()
                        .toIso8601String(),
                  ],
                settings,
                catalog,
                templates,
                todos,
                for (final preference in preferences)
                  if (await preference.exists())
                    await preference.readAsString()
                  else
                    null,
              ]),
            ),
          )
          .toString();
      final status = await _readStatus(backup.directory);
      final savedFile = status['file'];
      final savedExists =
          savedFile is String &&
          p.basename(savedFile) == savedFile &&
          await File(p.join(backup.directory.path, savedFile)).exists();
      if ((_fingerprint == fingerprint ||
              status['fingerprint'] == fingerprint) &&
          savedExists) {
        if (status.containsKey('error')) {
          status.remove('error');
          status.remove('attempted');
          await _writeStatus(backup.directory, status);
        }
        return;
      }
      if (_disposed || isForeground?.call() == false) return;
      final file = await backup.create();
      _fingerprint = fingerprint;
      await _writeStatus(backup.directory, {
        'fingerprint': fingerprint,
        'lastSuccess': DateTime.now().toUtc().toIso8601String(),
        'file': p.basename(file.path),
      });
    } catch (error) {
      try {
        await backup.directory.create(recursive: true);
        await _writeStatus(backup.directory, {
          ...await _readStatus(backup.directory),
          'error': '$error',
          'attempted': DateTime.now().toUtc().toIso8601String(),
        });
      } catch (_) {
        /* Storage failures must not crash or prevent note editing. */
      }
    } finally {
      _running = false;
    }
  }

  void dispose() {
    _disposed = true;
    _initial?.cancel();
    _periodic?.cancel();
  }
}

Map<String, Uint8List> _decodeSnapshot(Uint8List bytes) {
  if (bytes.length > LibraryBackup.maxBytes) {
    throw const FormatException('Backup exceeds 512 MB.');
  }
  final paths = <String>{};
  var total = 0;
  final archive = ZipDecoder().decodeBytes(
    bytes,
    verify: true,
    callback: (file) {
      if (!paths.add(file.name) || paths.length > 10000) {
        throw const FormatException('Too many or duplicate backup entries.');
      }
      if (!file.isFile) return;
      if (file.isSymbolicLink || !MarkdownDocument.safePath(file.name)) {
        throw const FormatException('Unsafe backup path.');
      }
      total += file.size;
      if (file.size < 0 || total > LibraryBackup.maxBytes) {
        throw const FormatException('Extracted backup exceeds 512 MB.');
      }
    },
  );
  final files = <String, Uint8List>{};
  for (final file in archive.files) {
    if (!file.isFile) continue;
    final content = file.content;
    if (content.length != file.size) {
      throw const FormatException('Backup entry size mismatch.');
    }
    files[file.name] = content;
  }
  final manifestBytes = files.remove('backup.json');
  if (manifestBytes == null) {
    throw const FormatException('Not a Notixer library backup.');
  }
  final manifest =
      jsonDecode(utf8.decode(manifestBytes)) as Map<String, dynamic>;
  if (manifest['version'] != 1) {
    throw const FormatException('Unsupported backup version.');
  }
  final hashes = manifest['files'] as Map<String, dynamic>;
  if (hashes.length != files.length ||
      files.entries.any(
        (entry) => hashes[entry.key] != sha256.convert(entry.value).toString(),
      )) {
    throw const FormatException('Backup checksum mismatch.');
  }
  return files;
}

Future<Uint8List> _encodeSnapshot(Map<String, Uint8List> files) =>
    Isolate.run(() {
      final archive = Archive();
      for (final entry in files.entries) {
        archive.addFile(
          ArchiveFile(entry.key, entry.value.length, entry.value)
            ..compression = CompressionType.none,
        );
      }
      final manifest = utf8.encode(
        jsonEncode({
          'version': 1,
          'created': DateTime.now().toUtc().toIso8601String(),
          'files': {
            for (final entry in files.entries)
              entry.key: sha256.convert(entry.value).toString(),
          },
        }),
      );
      archive.addFile(ArchiveFile('backup.json', manifest.length, manifest));
      return Uint8List.fromList(ZipEncoder().encode(archive));
    });

Future<Map<String, dynamic>> _readStatus(Directory directory) async {
  try {
    return jsonDecode(
          await File(p.join(directory.path, 'status.json')).readAsString(),
        )
        as Map<String, dynamic>;
  } on Object {
    return {};
  }
}

Future<void> _writeStatus(
  Directory directory,
  Map<String, dynamic> value,
) async {
  await directory.create(recursive: true);
  final file = File(p.join(directory.path, 'status.json'));
  final temporary = File('${file.path}.tmp');
  await temporary.writeAsString(jsonEncode(value), flush: true);
  await temporary.rename(file.path);
}
