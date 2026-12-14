import 'flashcard_deck.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:dart_pdf_editor/dart_pdf_editor.dart' show PdfDocument;
import 'package:path/path.dart' as p;
import '../sync/disk_sync_files.dart';
import '../sync/sync_storage.dart';
import 'catalog.dart';
import 'templates.dart';
import 'learning.dart';
import 'markdown_document.dart';
import 'ink.dart';
import 'media.dart';

// Keep the original 64 KB bound for titles/folders/tags; allow a bounded,
// lossless assessment log instead of silently truncating learning history.
const maxNotebookMetadataBytes = 8 * 1024 * 1024 + 65536;
final _notebookId = RegExp(r'^[a-zA-Z0-9_-]{1,100}$');

List<int> _metadataBytes(Notebook note) {
  final json = note.toJson();
  final basic = Map<String, Object?>.of(json)..remove('learning');
  if (utf8.encode(jsonEncode(basic)).length > 65536) {
    throw const FormatException(
      'Titles, folders and tags may use at most 64 KB in total.',
    );
  }
  final bytes = utf8.encode(jsonEncode(json));
  if (bytes.length > maxNotebookMetadataBytes) {
    throw const FormatException(
      'Study history is too large (maximum 8 MB). Please export a backup.',
    );
  }
  return bytes;
}

class Notebook {
  // The immediate parent survives archive import, sync conflicts and restore.
  static const todoListDirectory = 'notixer-todo-lists';
  static const flashcardDeckDirectory = 'notixer-flashcard-decks';

  const Notebook({
    required this.id,
    required this.title,
    required this.created,
    required this.modified,
    this.paper = 'blank',
    this.lineColor = 0xDCE4EC,
    this.folderId,
    this.folderName,
    this.tags = const [],
    this.learning = const LearningProgress.empty(),
    this.linkPath,
    this.conflictSourceId,
    this.fileConflictResolved = false,
  });
  final String id, title, paper;
  final int lineColor;
  final DateTime created, modified;
  final String? folderId, folderName;
  final List<String> tags;
  final LearningProgress learning;
  final String? linkPath, conflictSourceId;
  final bool fileConflictResolved;
  bool get isUnresolvedFileConflict =>
      id.startsWith('conflict_') && !fileConflictResolved;
  bool get isMarkdown => paper == 'markdown';
  bool get isTodoList =>
      isMarkdown &&
      linkPath != null &&
      p.posix.basename(p.posix.dirname(linkPath!)) == todoListDirectory;
  bool get isFlashcardDeck =>
      isMarkdown &&
      linkPath != null &&
      p.posix.basename(p.posix.dirname(linkPath!)) == flashcardDeckDirectory;
  MediaFormat? get mediaFormat =>
      paper.startsWith('media:') ? MediaFormat.of(paper.substring(6)) : null;
  bool get isMedia => mediaFormat != null;
  bool get isPdf => !isMarkdown && !isMedia;
  String get extension => mediaFormat?.extension ?? (isMarkdown ? 'md' : 'pdf');
  String get payloadName => isMedia
      ? 'document.media'
      : isMarkdown
      ? 'document.markdown.zip'
      : 'document.pdf';
  String get documentPath => linkPath ?? '$id.$extension';
  Notebook copy({
    String? title,
    int? lineColor,
    DateTime? modified,
    String? folderId,
    String? folderName,
    List<String>? tags,
    LearningProgress? learning,
    bool clearFolder = false,
    bool? fileConflictResolved,
  }) => Notebook(
    id: id,
    title: title ?? this.title,
    created: created,
    modified: modified ?? this.modified,
    paper: paper,
    lineColor: lineColor ?? this.lineColor,
    folderId: clearFolder ? null : folderId ?? this.folderId,
    folderName: clearFolder ? null : folderName ?? this.folderName,
    tags: List.unmodifiable(tags ?? this.tags),
    learning: learning ?? this.learning,
    linkPath: linkPath,
    conflictSourceId: conflictSourceId,
    fileConflictResolved: fileConflictResolved ?? this.fileConflictResolved,
  );
  Map<String, Object?> toJson() => {
    'version': isMedia
        ? 5
        : isMarkdown || linkPath != null
        ? 4
        : learning.isEmpty
        ? 2
        : 3,
    if (linkPath != null) 'linkPath': linkPath,
    if (conflictSourceId != null) 'conflictSourceId': conflictSourceId,
    if (fileConflictResolved) 'fileConflictResolved': true,
    if (!learning.isEmpty) 'learning': learning.toJson(),
    'folderId': folderId,
    'folderName': folderName,
    'tags': tags,
    'id': id,
    'title': title,
    'created': created.toUtc().toIso8601String(),
    'modified': modified.toUtc().toIso8601String(),
    'paper': paper,
    if (lineColor != 0xDCE4EC) 'lineColor': lineColor,
  };
  factory Notebook.fromJson(Map<String, dynamic> json) {
    final basic = Map<String, dynamic>.of(json)..remove('learning');
    if (utf8.encode(jsonEncode(basic)).length > 65536) {
      throw const FormatException(
        'Titles, folders and tags may use at most 64 KB in total.',
      );
    }
    if (![1, 2, 3, 4, 5].contains(json['version']) ||
        (json.containsKey('learning') &&
            json['learning'] is! Map<String, dynamic>) ||
        (json['version'] == 3 && json['learning'] is! Map<String, dynamic>) ||
        (json['version'] != 3 &&
            json['version'] != 4 &&
            json['version'] != 5 &&
            json.containsKey('learning')) ||
        (json['linkPath'] != null &&
            ((json['version'] != 4 && json['version'] != 5) ||
                json['linkPath'] is! String ||
                !MarkdownDocument.safePath(json['linkPath'] as String) ||
                !((json['linkPath'] as String).toLowerCase().endsWith(
                  json['paper'] == 'markdown'
                      ? '.md'
                      : json['version'] == 5 &&
                            json['paper'] is String &&
                            (json['paper'] as String).startsWith('media:')
                      ? '.${(json['paper'] as String).substring(6)}'
                      : '.pdf',
                )))) ||
        (json['folderId'] != null && json['folderId'] is! String) ||
        (json['folderName'] != null && json['folderName'] is! String) ||
        (json['tags'] != null &&
            (json['tags'] is! List ||
                (json['tags'] as List).any((t) => t is! String))) ||
        (json['lineColor'] != null &&
            (json['lineColor'] is! int ||
                json['lineColor'] < 0 ||
                json['lineColor'] > 0xFFFFFF)) ||
        (json['conflictSourceId'] != null &&
            (json['conflictSourceId'] is! String ||
                !_notebookId.hasMatch(json['conflictSourceId'] as String))) ||
        (json['fileConflictResolved'] != null &&
            json['fileConflictResolved'] is! bool) ||
        json['id'] is! String ||
        !_notebookId.hasMatch(json['id'] as String) ||
        json['created'] is! String ||
        json['modified'] is! String ||
        json['title'] is! String ||
        (json['title'] as String).trim().isEmpty ||
        ![
          'blank',
          'lined',
          'grid',
          'pdf',
          if (json['version'] == 4) 'markdown',
          if (json['version'] == 5)
            ...MediaFormat.formats.map((f) => 'media:${f.extension}'),
        ].contains(json['paper'])) {
      throw const FormatException('Invalid or unsupported note file.');
    }
    final LearningProgress learning;
    try {
      learning = json.containsKey('learning')
          ? LearningProgress.fromJson(json['learning'] as Map<String, dynamic>)
          : const LearningProgress.empty();
    } on TypeError {
      throw const FormatException('Invalid note learning progress.');
    }
    return Notebook(
      id: json['id'],
      title: json['title'],
      paper: json['paper'],
      lineColor: json['lineColor'] as int? ?? 0xDCE4EC,
      created: DateTime.parse(json['created']),
      modified: DateTime.parse(json['modified']),
      folderId: json['folderId'],
      folderName: json['folderName'],
      tags: List.unmodifiable(
        (json['tags'] as List? ?? const []).cast<String>(),
      ),
      linkPath: json['linkPath'],
      conflictSourceId: json['conflictSourceId'],
      fileConflictResolved: json['fileConflictResolved'] == true,
      learning: learning,
    );
  }
}

PdfDocument validatePdf(Uint8List bytes) {
  if (bytes.length < 8 ||
      !String.fromCharCodes(bytes.take(1024)).contains('%PDF-')) {
    throw const FormatException('The file is not a valid PDF.');
  }
  try {
    final pdf = PdfDocument.open(bytes);
    if (pdf.cos.isEncrypted) {
      throw const FormatException(
        'Password-protected PDFs are not supported yet.',
      );
    }
    if (pdf.pageCount < 1) {
      throw const FormatException('The PDF has no pages.');
    }
    for (var i = 0; i < pdf.pageCount; i++) {
      pdf.page(i);
    }
    return pdf;
  } on FormatException {
    rethrow;
  } catch (_) {
    throw const FormatException('The PDF is corrupted or password-protected.');
  }
}

void validateNotebookContent(Notebook note, Uint8List bytes) {
  if (note.isMarkdown) {
    final document = MarkdownDocument.decode(bytes);
    if (note.isFlashcardDeck) FlashcardDeck.fromDocument(document);
  } else if (note.isMedia) {
    note.mediaFormat!.validate(bytes);
  } else {
    validatePdf(bytes);
  }
}

typedef NotebookSearchEntry = ({Notebook note, int? checksum});

const knowledgeIndexFolderName = '.knowledge-index';

class NotebookPlacement {
  const NotebookPlacement({this.overrideFolder = false, this.folder, this.tag});

  final bool overrideFolder;
  final NoteFolder? folder;
  final String? tag;

  Notebook apply(Notebook note) {
    if (!overrideFolder && tag == null) return note;
    final label = tag;
    final tags =
        label != null &&
            !note.tags.any(
              (value) => value.toLowerCase() == label.toLowerCase(),
            )
        ? [...note.tags, label]
        : note.tags;
    return note.copy(
      folderId: overrideFolder ? folder?.id : null,
      folderName: overrideFolder ? folder?.name : null,
      clearFolder: overrideFolder && folder == null,
      tags: tags,
    );
  }
}

abstract class NotebookRepository {
  LibraryCatalog get catalog;
  TemplateRepository get templates;
  Future<void> flush();
  Future<List<Notebook>> list();
  Future<Uint8List> load(String id);
  Future<Notebook> create(
    String title,
    Uint8List pdf, {
    String paper = 'pdf',
    int lineColor = 0xDCE4EC,
  });
  Future<Notebook> save(Notebook note, Uint8List pdf);
  Future<void> delete(String id);
  Future<Uint8List> exportArchive(Notebook note);
  Future<Notebook> importArchive(Uint8List bytes);
}

/// A local recovery archive. [revision] is null for the current trash entry.
class RecoveryEntry {
  const RecoveryEntry(this.note, this.recorded, this.size, {this.revision});
  final Notebook note;
  final DateTime recorded;
  final int size;
  final String? revision;
}

class OpenDuringSync implements Exception {}

/// One atomically replaced archive per document keeps metadata and PDF together.
class LocalNotebookRepository
    implements NotebookRepository, SyncNotebookRepository {
  LocalNotebookRepository(this.directory, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now,
      templates = TemplateRepository(
        Directory(p.join(directory.path, '.templates')),
      ),
      catalog = LibraryCatalog(File(p.join(directory.path, '.library.json'))) {
    catalog.recoverFolders = _referencedFolders;
  }

  /// Folder identities stored in documents, newest first. Bypasses the queue:
  /// the catalog may be loaded from inside a serialized operation.
  Future<List<NoteFolder>> _referencedFolders() async {
    final notes = [
      for (final entry in (await _listNotebooks(directory.path)).entries)
        entry.note,
    ]..sort((a, b) => b.modified.compareTo(a.modified));
    return [
      for (final note in notes)
        if (note.folderId != null && note.folderName != null)
          NoteFolder(note.folderId!, note.folderName!),
    ];
  }

  @override
  final LibraryCatalog catalog;
  @override
  final TemplateRepository templates;
  final Directory directory;
  final DateTime Function() _clock;
  static const historyInterval = Duration(minutes: 5);
  static const historyLimit = 20;
  static const historyByteLimit = 512 * 1024 * 1024;
  Future<void> _queue = Future.value();
  Future<void> _writes = Future.value();
  final List<String> readErrors = [];
  final List<String> recoveryReadErrors = [];
  final _loadedInk = <String, (InkDocument, String, int)>{};
  (InkDocument, String, int)? cachedInk(String id) => _loadedInk.remove(id);
  void _cacheInk(String id, (InkDocument, String, int) value) {
    _loadedInk.remove(id);
    _loadedInk[id] = value;
    while (_loadedInk.length > 4) {
      _loadedInk.remove(_loadedInk.keys.first);
    }
  }

  File _file(String id) {
    if (!_notebookId.hasMatch(id)) {
      throw const FormatException('Invalid document ID.');
    }
    return File(p.join(directory.path, '$id.noter'));
  }

  Future<T> _serialize<T>(Future<T> Function() work, {bool snapshot = false}) {
    final result = _queue.then((_) => work());
    _queue = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    if (!snapshot) _writes = _queue;
    return result;
  }

  static String newId() =>
      '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-${Random.secure().nextInt(0x7fffffff).toRadixString(36)}';
  static Uint8List encode(Notebook note, Uint8List pdf, {InkDocument? ink}) {
    final metadata = _metadataBytes(note);
    final manifest = ArchiveFile('manifest.json', metadata.length, metadata);
    final payload = ArchiveFile(note.payloadName, pdf.length, pdf)
      ..compression = CompressionType.none;
    // Keep the deck at a fixed offset across changes to the manifest. The
    // encrypted sync cache can then reuse the blocks with unchanged media.
    final archive = Archive()
      ..addFile(note.isFlashcardDeck ? payload : manifest)
      ..addFile(note.isFlashcardDeck ? manifest : payload);
    if (ink != null) {
      final bytes = ink.encode();
      if (bytes.length > InkDocument.maxBytes || !note.isPdf) {
        throw const FormatException('Invalid or oversized ink layer.');
      }
      archive.addFile(ArchiveFile('ink.json', bytes.length, bytes));
    }
    return ZipEncoder().encodeBytes(archive);
  }

  static (Notebook, Uint8List) decode(Uint8List bytes) {
    final decoded = decodeWithInk(bytes);
    return (decoded.$1, decoded.$2);
  }

  static (Notebook, Uint8List, InkDocument?) decodeWithInk(Uint8List bytes) {
    if (bytes.length > 256 * 1024 * 1024) {
      throw const FormatException(
        'The note file is too large (maximum 256 MB).',
      );
    }
    final archive = ZipDecoder().decodeBytes(bytes, verify: true);
    if (archive.files.length != 2 && archive.files.length != 3) {
      throw const FormatException('Invalid note archive.');
    }
    final manifest = archive.find('manifest.json');
    if (manifest == null || manifest.size > maxNotebookMetadataBytes) {
      throw const FormatException('Invalid note archive.');
    }
    final note = Notebook.fromJson(
      jsonDecode(utf8.decode(manifest.content)) as Map<String, dynamic>,
    );
    final pdf = archive.find(note.payloadName);
    if (pdf == null || pdf.size > 256 * 1024 * 1024) {
      throw const FormatException('Invalid note archive.');
    }
    final ink = archive.find('ink.json');
    if (archive.files.any((f) => !f.isFile) ||
        archive.files.map((f) => f.name).toSet().length !=
            archive.files.length ||
        (archive.files.length == 3 && (ink == null || !note.isPdf)) ||
        (ink != null && ink.size > InkDocument.maxBytes)) {
      throw const FormatException('Invalid note archive.');
    }
    return (
      note,
      pdf.content,
      ink == null ? null : InkDocument.decode(ink.content),
    );
  }

  @override
  SyncFiles get syncState => DiskSyncFiles(directory);

  @override
  Future<List<String>> syncIds() => _serialize(() async {
    await directory.create(recursive: true);
    final ids = <String>[];
    await for (final entry in directory.list()) {
      if (entry is File && entry.path.endsWith('.noter')) {
        final id = p.basenameWithoutExtension(entry.path);
        if (_notebookId.hasMatch(id)) ids.add(id);
      }
    }
    return ids;
  });

  /// Read one note at a time, so a large library is not held twice in memory.
  /// Raw bytes guard replacement; the archive carries portable folder metadata.
  @override
  Future<({Uint8List raw, Uint8List archive})?> snapshotForSync(String id) =>
      _serialize(() async {
        await catalog.load();
        return _snapshotNotebook(_file(id).path, {
          for (final folder in catalog.folders) folder.id: folder.name,
        });
      });

  static Future<Uint8List> encodeAsync(
    Notebook note,
    Uint8List pdf, {
    InkDocument? ink,
  }) {
    final snapshot = TransferableTypedData.fromList([pdf]);
    return _encodeTransferred(note, snapshot, ink);
  }

  static Future<(Notebook, Uint8List, InkDocument?)> decodeInkValidated(
    Uint8List bytes,
  ) => _decodeInkTransferred(TransferableTypedData.fromList([bytes]));

  static Future<(Notebook, Uint8List)> decodeValidated(Uint8List bytes) =>
      _decodeValidated(bytes);

  /// A remote operation cannot overwrite edits made while the network was busy.
  @override
  Future<void> applySync(
    String id,
    Uint8List? expected,
    Uint8List? archive, {
    bool Function(String)? isOpen,
  }) {
    final expectedSnapshot = expected == null
        ? null
        : TransferableTypedData.fromList([expected]);
    // Freeze caller-owned bytes now; decode inside the serialized operation.
    final incoming = archive == null
        ? null
        : TransferableTypedData.fromList([archive]);
    return _serialize(() async {
      final target = _file(id);
      final decoded = incoming == null
          ? null
          : await _decodeInkTransferred(incoming);
      Notebook? mapped;
      TransferableTypedData? pdf;
      InkDocument? ink;
      if (decoded != null) {
        final note = decoded.$1;
        if (note.id != id) {
          throw const FormatException('Incorrect sync note ID.');
        }
        final folder = note.folderName == null
            ? null
            : await catalog.ensureFolder(note.folderName!);
        mapped = note.copy(
          folderId: folder?.id,
          folderName: folder?.name,
          clearFolder: folder == null,
        );
        pdf = TransferableTypedData.fromList([decoded.$2]);
        ink = decoded.$3;
      }
      // Opening and replacing share the repository queue. Check again here
      // because the user may have opened this note during download.
      if (isOpen?.call(id) ?? false) throw OpenDuringSync();
      await _applySyncNotebook(
        target.path,
        expectedSnapshot,
        mapped,
        pdf,
        _clock(),
        ink,
      );
      if (incoming == null) await _forgetSearchIndex(id);
      _loadedInk.remove(id);
      _failedInkJournals.remove(id);
    });
  }

  @override
  Future<void> flush() async {
    await _writes;
    await catalog.flush();
    await templates.flush();
  }

  @override
  Future<List<Notebook>> list() async {
    final listing = await listForSearch();
    return [for (final entry in listing.entries) entry.note];
  }

  /// Read the payload checksum with the manifest, without inflating the payload.
  Future<({List<NotebookSearchEntry> entries, List<String> errors})>
  listForSearch() async {
    await _writes;
    final listing = await _listNotebooks(directory.path);
    readErrors
      ..clear()
      ..addAll(listing.errors);
    return listing;
  }

  @override
  Future<Uint8List> load(String id) async => (await _loadWithInk(id)).$1;

  Future<(Uint8List, (InkDocument, String, int))> _loadWithInk(String id) =>
      _serialize(() async {
        final loaded = await _loadNotebookWithInk(
          _file(id).path,
          _inkJournal(id).path,
        );
        _cacheInk(id, loaded.$2);
        return loaded;
      }, snapshot: true);

  /// Interchange/preview PDF, not the editor's unchanged base document.
  Future<Uint8List> loadPdf(String id) async {
    final (bytes, (ink, _, _)) = await _loadWithInk(id);
    return ink.strokes.isEmpty ? bytes : _renderInkPdf(bytes, ink);
  }

  File _inkJournal(String id) => _inkJournalFor(_file(id).path);

  /// A backup fingerprint must include ink that has reached the journal but
  /// has not yet been checkpointed into the notebook archive.
  Future<Map<String, DateTime>> pendingInkTimes() => _serialize(() async {
    final journals = Directory(p.join(directory.path, '.ink'));
    final result = <String, DateTime>{};
    if (!await journals.exists()) return result;
    await for (final entry in journals.list(followLinks: false)) {
      if (entry is! File || p.extension(entry.path) != '.jsonl') continue;
      if (await entry.length() > 0) {
        result[p.basenameWithoutExtension(entry.path)] = await entry
            .lastModified();
      }
    }
    return result;
  });

  Future<(InkDocument, String, int)> openInk(String id) => _serialize(() {
    final path = _file(id).path, journal = _inkJournal(id).path;
    return _loadInkNotebook(path, journal);
  });

  /// Encode/write only the new operation, never a PDF or full stroke list.
  final _failedInkJournals = <String>{};
  Future<void> appendInk(
    String id,
    String base,
    String generation,
    int sequence,
    InkEdit edit,
  ) => _serialize(() async {
    if (_failedInkJournals.contains(id)) {
      throw StateError('The ink journal needs a checkpoint.');
    }
    try {
      final file = _inkJournal(id);
      await file.parent.create(recursive: true);
      if (!await file.exists() || await file.length() == 0) {
        await file.writeAsString(
          '${jsonEncode({'base': base, 'generation': generation})}\n',
          flush: true,
        );
      }
      await file.writeAsString(
        '${jsonEncode({'sequence': sequence, ...edit.toJson()})}\n',
        mode: FileMode.append,
        flush: true,
      );
    } catch (_) {
      // No later operation may append N + 1 after a failed/partial N.
      // Only an atomic snapshot can make this journal writable again.
      _failedInkJournals.add(id);
      rethrow;
    }
  });

  Future<Notebook> saveWithInk(Notebook note, Uint8List pdf, InkDocument ink) {
    final snapshot = TransferableTypedData.fromList([pdf]);
    return _serialize(() async {
      await catalog.load();
      final updated = note.copy(
        modified: _clock(),
        folderName: catalog.folderName(note.folderId),
        clearFolder: note.folderId == null,
      );
      await _saveNotebook(_file(note.id).path, updated, snapshot, ink: ink);
      _cacheInk(note.id, (ink, '', ink.sequence));
      // Earlier appends precede this checkpoint; newer edits are queued behind
      // it and recreate the header after the atomic archive replacement.
      final journal = _inkJournal(note.id);
      if (await journal.exists()) await journal.delete();
      _failedInkJournals.remove(note.id);
      return updated;
    });
  }

  /// Ink-only checkpoints read the unchanged PDF on the storage isolate:
  /// no large PDF copy/transfer on the UI thread.
  Future<Notebook> checkpointInk(Notebook note, InkDocument ink) =>
      _serialize(() async {
        await catalog.load();
        final updated = note.copy(
          modified: _clock(),
          folderName: catalog.folderName(note.folderId),
          clearFolder: note.folderId == null,
        );
        await _saveInkOnly(_file(note.id).path, updated, ink);
        _cacheInk(note.id, (ink, '', ink.sequence));
        final journal = _inkJournal(note.id);
        if (await journal.exists()) await journal.delete();
        _failedInkJournals.remove(note.id);
        return updated;
      });

  @override
  Future<Notebook> create(
    String title,
    Uint8List pdf, {
    String paper = 'pdf',
    int lineColor = 0xDCE4EC,
    NotebookPlacement placement = const NotebookPlacement(),
    InkDocument? ink,
  }) async {
    if (paper == 'markdown') {
      MarkdownDocument.decode(pdf);
    } else if (paper.startsWith('media:') &&
        MediaFormat.of(paper.substring(6)) != null) {
      MediaFormat.of(paper.substring(6))!.validate(pdf);
    } else {
      await _validatePdfOffThread(pdf);
    }
    final now = DateTime.now();
    final note = placement.apply(
      Notebook(
        id: newId(),
        title: title.trim().isEmpty ? 'New note' : title.trim(),
        created: now,
        modified: now,
        paper: paper,
        lineColor: lineColor,
      ),
    );
    return ink == null ? save(note, pdf) : saveWithInk(note, pdf, ink);
  }

  @override
  Future<Notebook> save(Notebook note, Uint8List pdf) => _save(note, pdf);

  Future<Notebook> saveFlashcardDeck(
    Notebook note,
    Uint8List bytes, {
    required Uint8List previous,
  }) => _save(
    note,
    bytes,
    previousDeck: TransferableTypedData.fromList([previous]),
  );

  Future<Notebook> _save(
    Notebook note,
    Uint8List pdf, {
    TransferableTypedData? previousDeck,
  }) {
    // One isolated snapshot, even when a caller mutates its buffer immediately.
    final snapshot = TransferableTypedData.fromList([pdf]);
    final frozen = note.copy(tags: note.tags);
    return _serialize(() async {
      await catalog.load();
      final updated = frozen.copy(
        modified: _clock(),
        folderName: catalog.folderName(frozen.folderId),
        clearFolder: frozen.folderId == null,
      );
      final path = _file(note.id).path;
      final isNew = !await File(path).exists();
      if (previousDeck != null) {
        final sameDeck =
            !isNew &&
            await _matchesSavedDeck(path, frozen.modified, previousDeck);
        if (!sameDeck) {
          throw const FormatException(
            'This deck changed. Reload it before saving.',
          );
        }
      }
      if (!isNew) {
        await _checkpointInkJournalAsync(path);
        _loadedInk.remove(note.id);
      }
      final base = await _saveNotebook(
        path,
        updated,
        snapshot,
        hashPayload: isNew && note.isPdf,
      );
      if (isNew && note.isPdf) {
        _cacheInk(note.id, (
          InkDocument(generation: _legacyInkGeneration(updated)),
          base,
          0,
        ));
      }
      _failedInkJournals.remove(note.id);
      return updated;
    });
  }

  Future<Notebook> saveMediaMetadata(Notebook note) => _serialize(() async {
    await catalog.load();
    final updated = note.copy(
      modified: _clock(),
      folderName: catalog.folderName(note.folderId),
      clearFolder: note.folderId == null,
    );
    return _updateMediaArchive(_file(note.id).path, note.modified, updated);
  });

  @override
  Future<void> delete(String id) => _serialize(() async {
    await _trashNotebook(_file(id).path);
    await _forgetSearchIndex(id);
    _loadedInk.remove(id);
    _failedInkJournals.remove(id);
  });

  /// Keep an independent copy or replace the original while preserving its ID
  /// and links. The original can be recovered from Version history.
  Future<Notebook> resolveFileConflict(String id, {String? replaceId}) =>
      _serialize(() async {
        final source = _file(id).path;
        final target = replaceId == null ? null : _file(replaceId).path;
        final resolved = await _resolveFileConflict(source, target, _clock());
        _loadedInk.remove(resolved.id);
        _failedInkJournals.remove(resolved.id);
        if (replaceId != null) {
          await _forgetSearchIndex(id);
          _loadedInk.remove(id);
          _failedInkJournals.remove(id);
        }
        return resolved;
      });

  Future<void> _forgetSearchIndex(String id) async {
    try {
      await File(
        p.join(directory.path, knowledgeIndexFolderName, '$id.json'),
      ).delete();
    } on FileSystemException {
      // Search prunes any stale entry left in the derived index.
    }
  }

  File _recoveryFile(String id, String? revision) {
    _file(id); // Use the same strict ID validation for every recovery path.
    if (revision == null) {
      return File(p.join(directory.path, '.trash', '$id.noter'));
    }
    _file(revision);
    return File(p.join(directory.path, '.history', id, '$revision.noter'));
  }

  Future<List<RecoveryEntry>> recovery({String? id}) => _serialize(() async {
    if (id != null) _file(id);
    final path = id == null
        ? p.join(directory.path, '.trash')
        : p.join(directory.path, '.history', id);
    final (entries, errors) = await _listRecovery(path, id);
    recoveryReadErrors
      ..clear()
      ..addAll(errors);
    return entries;
  });

  Future<Uint8List> recoveryPdf(RecoveryEntry entry) => _serialize(() async {
    final path = _recoveryFile(entry.note.id, entry.revision).path;
    return _loadRecovery(path, entry.note.id);
  });

  /// Always create a new identity: an old synchronized deletion stays deleted.
  /// A finished trash restore can remove the source without purging history.
  Future<Notebook> restore(
    RecoveryEntry entry, {
    bool removeFromTrash = false,
  }) async {
    final file = _recoveryFile(entry.note.id, entry.revision);
    final (archive, recorded) = await _serialize(() async {
      final stat = await file.stat();
      return (await file.readAsBytes(), stat);
    });
    final (note, pdf, ink) = await decodeInkValidated(archive);
    if (note.id != entry.note.id) {
      throw const FormatException('Incorrect recovery ID.');
    }
    await catalog.load();
    final folderName = catalog.folderName(note.folderId) ?? note.folderName;
    final folder = folderName == null
        ? null
        : await catalog.ensureFolder(folderName);
    final now = _clock();
    final restored = Notebook(
      id: newId(),
      title: '${note.title} (Restored)',
      created: now,
      modified: now,
      paper: note.paper,
      lineColor: note.lineColor,
      folderId: folder?.id,
      folderName: folder?.name,
      tags: note.tags,
      learning: note.learning,
      linkPath: note.linkPath == null
          ? null
          : p.posix.normalize(
              p.posix.join(
                p.posix.dirname(note.documentPath),
                '${newId()}.${note.extension}',
              ),
            ),
    );
    if (!removeFromTrash || entry.revision != null) {
      return ink == null
          ? save(restored, pdf)
          : saveWithInk(restored, pdf, ink);
    }
    return _serialize(() async {
      final current = await file.stat();
      if (current.type != FileSystemEntityType.file ||
          current.modified != recorded.modified ||
          current.size != recorded.size) {
        throw const FormatException(
          'This trash entry changed. Reload Trash before restoring it.',
        );
      }
      final destination = _file(restored.id);
      await _saveNotebook(
        destination.path,
        restored,
        TransferableTypedData.fromList([pdf]),
        ink: ink,
      );
      try {
        await file.delete();
      } catch (_) {
        await destination.delete();
        rethrow;
      }
      if (ink != null) _cacheInk(restored.id, (ink, '', ink.sequence));
      return restored;
    });
  }

  /// Purging a trash item also removes its local history, never server revisions.
  Future<void> purgeTrash(String id) => purgeTrashItems([id]);

  /// Delete only the entries already shown when the user confirmed the purge.
  Future<void> purgeTrashItems(Iterable<String> ids) async {
    final entries = {for (final id in ids) id: _recoveryFile(id, null)};
    return _serialize(() async {
      for (final entry in entries.entries) {
        if (!await entry.value.exists()) continue;
        // A remote change may have brought this document back since deletion.
        if (!await _file(entry.key).exists()) {
          final history = Directory(
            p.join(directory.path, '.history', entry.key),
          );
          if (await history.exists()) await history.delete(recursive: true);
        }
        await entry.value.delete();
      }
    });
  }

  Future<void> clearHistory(String id) => _serialize(() async {
    _file(id);
    final history = Directory(p.join(directory.path, '.history', id));
    if (await history.exists()) await history.delete(recursive: true);
  });

  @override
  Future<Uint8List> exportArchive(Notebook note) => _serialize(() async {
    await catalog.load();
    return _exportNotebook(_file(note.id).path, {
      for (final folder in catalog.folders) folder.id: folder.name,
    });
  });

  @override
  Future<Notebook> importArchive(
    Uint8List bytes, {
    NotebookPlacement placement = const NotebookPlacement(),
  }) async {
    final (note, pdf, ink) = await decodeInkValidated(bytes);
    // Import is a copy, never overwrite a possibly newer local document.
    await catalog.load();
    final folder = placement.overrideFolder || note.folderName == null
        ? null
        : await catalog.ensureFolder(note.folderName!);
    final now = DateTime.now();
    final imported = Notebook(
      id: newId(),
      title: note.title,
      created: now,
      modified: now,
      paper: note.paper,
      lineColor: note.lineColor,
      folderId: folder?.id,
      folderName: folder?.name,
      tags: note.tags,
      learning: note.learning,
      linkPath: note.linkPath == null
          ? null
          : p.posix.normalize(
              p.posix.join(
                p.posix.dirname(note.documentPath),
                '${newId()}.${note.extension}',
              ),
            ),
    );
    final placed = placement.apply(imported);
    return ink == null ? save(placed, pdf) : saveWithInk(placed, pdf, ink);
  }
}

// These top-level isolate entry helpers capture only explicit data, never a
// repository, controller, widget tree or platform channel.
Future<Notebook> _resolveFileConflict(
  String source,
  String? target,
  DateTime now,
) => Isolate.run(() {
  final conflict = _readNotebookMetadata(File(source)).note;
  if (!conflict.isUnresolvedFileConflict ||
      conflict.id != p.basenameWithoutExtension(source)) {
    throw const FormatException('This file conflict is already resolved.');
  }
  final original = target == null
      ? null
      : _readNotebookMetadata(File(target)).note;
  if (original != null &&
      (original.id != p.basenameWithoutExtension(target!) ||
          original.id == conflict.id ||
          original.isUnresolvedFileConflict ||
          original.extension != conflict.extension ||
          original.isTodoList != conflict.isTodoList ||
          (conflict.conflictSourceId != null &&
              original.id != conflict.conflictSourceId))) {
    throw const FormatException(
      'The selected note cannot resolve this conflict.',
    );
  }
  _checkpointInkJournal(source);
  final (saved, bytes, ink) = LocalNotebookRepository.decodeWithInk(
    File(source).readAsBytesSync(),
  );
  validateNotebookContent(saved, bytes);
  final destination = target ?? source;
  if (target != null) _checkpointInkJournal(target);
  final resolved = original == null
      ? saved.copy(modified: now, fileConflictResolved: true)
      : original.copy(
          modified: now,
          lineColor: saved.lineColor,
          learning: original.learning.merge(saved.learning),
        );
  _checkpoint(destination, now, force: target != null);
  _writeNotebook(destination, resolved, bytes, ink: ink, preserveInk: false);
  _pruneHistory(destination);
  if (target != null) _moveToTrash(source);
  return resolved;
}, debugName: 'noter:resolve-file-conflict');

Future<void> _trashNotebook(String path) =>
    Isolate.run(() => _moveToTrash(path), debugName: 'noter:trash');

Future<(List<RecoveryEntry>, List<String>)> _listRecovery(
  String path,
  String? id,
) => Isolate.run(() {
  final dir = Directory(path);
  if (!dir.existsSync()) return (<RecoveryEntry>[], <String>[]);
  final entries = <RecoveryEntry>[];
  final errors = <String>[];
  for (final file in dir.listSync().whereType<File>()) {
    if (!file.path.endsWith('.noter')) continue;
    try {
      final key = p.basenameWithoutExtension(file.path);
      if (!_notebookId.hasMatch(key)) {
        throw const FormatException('Invalid recovery file.');
      }
      final note = _readNotebookMetadata(file).note;
      if (note.id != (id ?? key)) {
        throw const FormatException('Incorrect recovery ID.');
      }
      entries.add(
        RecoveryEntry(
          note,
          file.lastModifiedSync(),
          file.lengthSync(),
          revision: id == null ? null : key,
        ),
      );
    } catch (_) {
      errors.add(p.basename(file.path));
    }
  }
  entries.sort((a, b) => b.recorded.compareTo(a.recorded));
  return (entries, errors);
}, debugName: 'noter:recovery-list');

Future<({List<NotebookSearchEntry> entries, List<String> errors})>
_listNotebooks(String directory) => Isolate.run(() {
  Directory(directory).createSync(recursive: true);
  final notes = <NotebookSearchEntry>[], errors = <String>[];
  for (final entry in Directory(directory).listSync()) {
    if (entry is! File || !entry.path.endsWith('.noter')) continue;
    try {
      final metadata = _readNotebookMetadata(entry);
      if (p.basenameWithoutExtension(entry.path) != metadata.note.id) {
        throw const FormatException('Incorrect ID');
      }
      notes.add(metadata);
    } catch (_) {
      errors.add(p.basename(entry.path));
    }
  }
  notes.sort((a, b) => b.note.modified.compareTo(a.note.modified));
  return (entries: notes, errors: errors);
}, debugName: 'noter:library-metadata');

NotebookSearchEntry _readNotebookMetadata(File file) {
  if (file.lengthSync() > 256 * 1024 * 1024) {
    throw const FormatException('The note is too large.');
  }
  final input = InputFileStream(file.path, bufferSize: 64 * 1024);
  try {
    final archive = ZipDecoder().decodeStream(input, verify: true);
    final manifest = archive.find('manifest.json');
    final note = manifest == null || manifest.size > maxNotebookMetadataBytes
        ? null
        : Notebook.fromJson(
            jsonDecode(utf8.decode(manifest.content)) as Map<String, dynamic>,
          );
    final pdf = archive.find(note?.payloadName ?? 'document.pdf');
    if ((archive.files.length != 2 &&
            !(archive.files.length == 3 &&
                archive.find('ink.json') != null &&
                note?.isPdf == true)) ||
        manifest == null ||
        pdf == null ||
        manifest.size > maxNotebookMetadataBytes ||
        pdf.size > 256 * 1024 * 1024) {
      throw const FormatException('Invalid note archive.');
    }
    // ZIP entries are lazy: never read the PDF while listing metadata.
    return (note: note!, checksum: pdf.crc32);
  } finally {
    input.closeSync();
  }
}

Future<Uint8List> _loadRecovery(String path, String id) => Isolate.run(() {
  final (note, pdf, ink) = LocalNotebookRepository.decodeWithInk(
    File(path).readAsBytesSync(),
  );
  if (note.id != id) {
    throw const FormatException('Incorrect recovery ID.');
  }
  validateNotebookContent(note, pdf);
  return ink == null ? pdf : pdfWithInk(pdf, ink);
}, debugName: 'noter:recovery-preview');

Future<(Uint8List, (InkDocument, String, int))> _loadNotebookWithInk(
  String path,
  String journal,
) => Isolate.run(() {
  final content = LocalNotebookRepository.decodeWithInk(
    File(path).readAsBytesSync(),
  );
  final (note, pdf, _) = content;
  validateNotebookContent(note, pdf);
  if (p.basenameWithoutExtension(path) != note.id) {
    throw const FormatException('Incorrect note ID.');
  }
  return (pdf, _readInk(path, journal, content: content));
}, debugName: 'noter:load-document');

Future<Uint8List> _renderInkPdf(Uint8List bytes, InkDocument ink) =>
    Isolate.run(
      () => pdfWithInk(bytes, ink),
      debugName: 'noter:render-ink-pdf',
    );

Future<void> _validatePdfOffThread(Uint8List bytes) {
  final snapshot = TransferableTypedData.fromList([bytes]);
  return _validateTransferred(snapshot);
}

Future<void> _validateTransferred(TransferableTypedData bytes) =>
    Isolate.run(() {
      validatePdf(bytes.materialize().asUint8List());
    }, debugName: 'noter:validate-pdf');

Future<(Notebook, Uint8List)> _decodeValidated(Uint8List bytes) {
  final snapshot = TransferableTypedData.fromList([bytes]);
  return _decodeTransferred(snapshot);
}

Future<(Notebook, Uint8List)> _decodeTransferred(TransferableTypedData bytes) =>
    Isolate.run(() {
      final result = LocalNotebookRepository.decode(
        bytes.materialize().asUint8List(),
      );
      validateNotebookContent(result.$1, result.$2);
      return result;
    }, debugName: 'noter:import-archive');

Future<(Notebook, Uint8List, InkDocument?)> _decodeInkTransferred(
  TransferableTypedData bytes,
) => Isolate.run(() {
  final result = LocalNotebookRepository.decodeWithInk(
    bytes.materialize().asUint8List(),
  );
  validateNotebookContent(result.$1, result.$2);
  return result;
}, debugName: 'noter:decode-ink-archive');

Future<String> _saveNotebook(
  String path,
  Notebook note,
  TransferableTypedData snapshot, {
  InkDocument? ink,
  bool hashPayload = false,
}) => Isolate.run(() {
  final pdf = snapshot.materialize().asUint8List();
  _checkpoint(path, note.modified);
  _writeNotebook(path, note, pdf, ink: ink);
  _pruneHistory(path);
  return hashPayload ? sha256.convert(pdf).toString() : '';
}, debugName: 'noter:atomic-save');

Directory _historyDirectory(String path) => Directory(
  p.join(p.dirname(path), '.history', p.basenameWithoutExtension(path)),
);

/// Copy the previous complete archive before replacing it. Failed checkpoint
/// writes abort the save; a failed save never destroys the previous live file.
void _checkpoint(
  String path,
  DateTime now, {
  bool force = false,
  File? previous,
}) {
  final source = previous ?? File(path);
  if (!source.existsSync()) return;
  final history = _historyDirectory(path);
  history.createSync(recursive: true);
  final files =
      history
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.noter'))
          .toList()
        ..sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
  if (!force &&
      files.isNotEmpty &&
      now.difference(files.first.lastModifiedSync()) <
          LocalNotebookRepository.historyInterval) {
    return;
  }
  final destination = File(
    p.join(history.path, '${LocalNotebookRepository.newId()}.noter'),
  );
  final temporary = File('${destination.path}.tmp');
  try {
    source.copySync(temporary.path);
    final handle = temporary.openSync(mode: FileMode.append);
    try {
      handle.flushSync();
    } finally {
      handle.closeSync();
    }
    temporary.setLastModifiedSync(now);
    temporary.renameSync(destination.path);
  } finally {
    if (temporary.existsSync()) temporary.deleteSync();
  }
}

void _pruneHistory(String path) {
  final history = _historyDirectory(path);
  if (!history.existsSync()) return;
  final files =
      history
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.noter'))
          .toList()
        ..sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
  var bytes = 0;
  for (var i = 0; i < files.length; i++) {
    bytes += files[i].lengthSync();
    if (i > 0 &&
        (i >= LocalNotebookRepository.historyLimit ||
            bytes > LocalNotebookRepository.historyByteLimit)) {
      files[i].deleteSync();
    }
  }
}

void _moveToTrash(String path) {
  final source = File(path);
  final destination = File(p.join(p.dirname(path), '.trash', p.basename(path)));
  destination.parent.createSync(recursive: true);
  // A previous trash item with the same identity must never be overwritten.
  if (destination.existsSync()) {
    _checkpoint(path, DateTime.now(), force: true, previous: destination);
  }
  final journal = _inkJournalFor(path);
  File? quarantinedJournal;
  _checkpointInkJournal(
    path,
    onInvalidJournal: () {
      quarantinedJournal = journal.renameSync(
        '${journal.path}.invalid-${LocalNotebookRepository.newId()}',
      );
    },
  );
  try {
    source.renameSync(destination.path);
  } on FileSystemException {
    quarantinedJournal?.renameSync(journal.path);
    rethrow;
  }
}

void _writeNotebook(
  String path,
  Notebook note,
  Uint8List pdf, {
  InkDocument? ink,
  bool preserveInk = true,
}) {
  final metadata = _metadataBytes(note);
  if (pdf.length > 256 * 1024 * 1024) {
    throw const FormatException('The note file is too large (maximum 256 MB).');
  }
  if (note.isMarkdown) MarkdownDocument.decode(pdf);
  if (note.isMedia) note.mediaFormat!.validate(pdf);
  if (ink == null && preserveInk && note.isPdf && File(path).existsSync()) {
    ink = LocalNotebookRepository.decodeWithInk(
      File(path).readAsBytesSync(),
    ).$3;
  }
  final archive = Archive()
    ..addFile(ArchiveFile('manifest.json', metadata.length, metadata))
    ..addFile(
      ArchiveFile(note.payloadName, pdf.length, pdf)
        ..compression = CompressionType.none,
    );
  if (ink != null) {
    final bytes = ink.encode();
    if (bytes.length > InkDocument.maxBytes || !note.isPdf) {
      throw const FormatException('Invalid or oversized ink layer.');
    }
    archive.addFile(ArchiveFile('ink.json', bytes.length, bytes));
  }
  _replaceNotebookArchive(path, (output) {
    ZipEncoder().encodeStream(archive, output);
  });
}

Future<bool> _matchesSavedDeck(
  String path,
  DateTime modified,
  TransferableTypedData expected,
) => Isolate.run(() {
  final (note, payload) = LocalNotebookRepository.decode(
    File(path).readAsBytesSync(),
  );
  return note.isFlashcardDeck &&
      note.modified.isAtSameMomentAs(modified) &&
      listEquals(payload, expected.materialize().asUint8List());
}, debugName: 'noter:match-flashcard-revision');

Future<Notebook> _updateMediaArchive(
  String path,
  DateTime expectedModified,
  Notebook updated,
) => Isolate.run(() {
  final file = File(path);
  final metadata = _readNotebookMetadata(file).note;
  if (!metadata.isMedia ||
      metadata.id != updated.id ||
      metadata.paper != updated.paper ||
      !metadata.modified.isAtSameMomentAs(expectedModified)) {
    throw const FormatException(
      'The media file changed. Reopen it before editing its details.',
    );
  }
  if (metadata.title == updated.title &&
      metadata.folderId == updated.folderId &&
      metadata.folderName == updated.folderName &&
      listEquals(metadata.tags, updated.tags)) {
    return metadata;
  }
  _replaceNotebookArchive(path, (output) {
    final input = InputFileStream(path, bufferSize: 64 * 1024);
    try {
      final original = ZipDecoder().decodeStream(input, verify: true);
      final payload = original.find(metadata.payloadName);
      if (payload == null ||
          !payload.isFile ||
          payload.isSymbolicLink ||
          payload.size < 1 ||
          payload.size > MediaFormat.maxBytes) {
        throw const FormatException('Invalid media archive.');
      }
      final manifest = _metadataBytes(updated);
      final archive = Archive()
        ..addFile(ArchiveFile('manifest.json', manifest.length, manifest))
        ..addFile(payload);
      ZipEncoder().encodeStream(archive, output);
    } finally {
      input.closeSync();
    }
  }, beforeReplace: () => _checkpoint(path, updated.modified));
  _pruneHistory(path);
  return updated;
}, debugName: 'noter:media-metadata');

void _replaceNotebookArchive(
  String path,
  void Function(OutputFileStream output) encode, {
  void Function()? beforeReplace,
}) {
  final file = File(path), temporary = File('$path.tmp');
  file.parent.createSync(recursive: true);
  try {
    final output = OutputFileStream(temporary.path);
    try {
      encode(output);
    } finally {
      output.closeSync();
    }
    if (temporary.lengthSync() > 256 * 1024 * 1024) {
      throw const FormatException(
        'The note file is too large (maximum 256 MB).',
      );
    }
    final handle = temporary.openSync(mode: FileMode.append);
    try {
      handle.flushSync();
    } finally {
      handle.closeSync();
    }
    beforeReplace?.call();
    temporary.renameSync(file.path);
  } finally {
    if (temporary.existsSync()) temporary.deleteSync();
  }
}

Future<Uint8List> _exportNotebook(String path, Map<String, String> folders) =>
    Isolate.run(() {
      _checkpointInkJournal(path);
      final (note, pdf, ink) = LocalNotebookRepository.decodeWithInk(
        File(path).readAsBytesSync(),
      );
      return LocalNotebookRepository.encode(
        note.copy(
          folderName: folders[note.folderId],
          clearFolder: note.folderId == null,
        ),
        pdf,
        ink: ink,
      );
    }, debugName: 'noter:export-archive');

Future<({Uint8List raw, Uint8List archive})?> _snapshotNotebook(
  String path,
  Map<String, String> folders,
) => Isolate.run(() {
  _checkpointInkJournal(path);
  final file = File(path);
  if (!file.existsSync()) return null;
  final raw = file.readAsBytesSync();
  final (note, pdf, ink) = LocalNotebookRepository.decodeWithInk(raw);
  if (note.id != p.basenameWithoutExtension(path)) {
    throw const FormatException('Incorrect note ID.');
  }
  return (
    raw: raw,
    archive: LocalNotebookRepository.encode(
      note.copy(
        folderName: folders[note.folderId],
        clearFolder: note.folderId == null,
      ),
      pdf,
      ink: ink,
    ),
  );
}, debugName: 'noter:sync-snapshot');

Future<void> _applySyncNotebook(
  String path,
  TransferableTypedData? expected,
  Notebook? note,
  TransferableTypedData? bytes,
  DateTime now,
  InkDocument? ink,
) => Isolate.run(() {
  final file = File(path);
  final current = file.existsSync() ? file.readAsBytesSync() : null;
  final journal = _inkJournalFor(path);
  // The snapshot checkpoints the journal. A new journal means ink can
  // have changed since the snapshot, even when the archive is byte-identical.
  if ((journal.existsSync() && journal.lengthSync() > 0) ||
      !listEquals(current, expected?.materialize().asUint8List())) {
    throw StateError('The note changed during sync. Please sync again.');
  }
  if (note == null) {
    if (current != null) _moveToTrash(path);
  } else {
    _checkpoint(path, now, force: true);
    _writeNotebook(
      path,
      note,
      bytes!.materialize().asUint8List(),
      ink: ink,
      preserveInk: false,
    );
    _pruneHistory(path);
  }
  if (journal.existsSync()) journal.deleteSync();
}, debugName: 'noter:sync-apply');

File _inkJournalFor(String path) => File(
  p.join(p.dirname(path), '.ink', '${p.basenameWithoutExtension(path)}.jsonl'),
);

Future<Uint8List> _encodeTransferred(
  Notebook note,
  TransferableTypedData bytes,
  InkDocument? ink,
) => Isolate.run(
  () => LocalNotebookRepository.encode(
    note,
    bytes.materialize().asUint8List(),
    ink: ink,
  ),
  debugName: 'noter:encode-archive',
);

Future<(InkDocument, String, int)> _loadInkNotebook(
  String path,
  String journal,
) => Isolate.run(() => _readInk(path, journal), debugName: 'noter:recover-ink');

(InkDocument, String, int) _readInk(
  String path,
  String journalPath, {
  (Notebook, Uint8List, InkDocument?)? content,
}) {
  final file = File(path);
  final decoded =
      content ??
      (file.existsSync()
          ? LocalNotebookRepository.decodeWithInk(file.readAsBytesSync())
          : null);
  // Legacy archives need a payload identity that survives metadata changes.
  final base = decoded != null && decoded.$1.isPdf && decoded.$3 == null
      ? sha256.convert(decoded.$2).toString()
      : '';
  var ink =
      decoded?.$3 ??
      InkDocument(
        generation: decoded == null
            ? newInkId()
            : _legacyInkGeneration(decoded.$1),
      );
  final saved = ink.sequence;
  final journal = File(journalPath);
  if (!journal.existsSync() || journal.lengthSync() == 0) {
    return (ink, base, saved);
  }
  if (journal.lengthSync() > InkDocument.maxBytes) {
    throw const FormatException('The ink journal is too large.');
  }
  final bytes = journal.readAsBytesSync();
  final completeLength = bytes.lastIndexOf(0x0a) + 1;
  if (completeLength == 0) {
    journal.deleteSync();
    return (ink, base, saved);
  }
  // Decode only complete records: a partial write can split a UTF-8 character.
  final complete = Uint8List.sublistView(bytes, 0, completeLength);
  final text = utf8.decode(complete);
  if (completeLength != bytes.length) {
    final temporary = File('${journal.path}.repair');
    try {
      temporary.writeAsBytesSync(complete, flush: true);
      temporary.setLastModifiedSync(journal.lastModifiedSync());
      temporary.renameSync(journal.path);
    } finally {
      if (temporary.existsSync()) temporary.deleteSync();
    }
  }
  final lines = text.split('\n')
    ..removeLast(); // Ignore an incomplete final write.
  if (lines.isEmpty) throw const FormatException('Corrupted ink journal.');
  final header = jsonDecode(lines.first) as Map<String, dynamic>;
  if (header['generation'] != ink.generation) {
    if (base.isEmpty || header['base'] != base) {
      throw const FormatException(
        'The ink journal belongs to a different document version.',
      );
    }
    ink = InkDocument(generation: header['generation'] as String);
  }
  final controller = InkController(ink);
  try {
    for (final line in lines.skip(1)) {
      final json = jsonDecode(line) as Map<String, dynamic>;
      final sequence = json['sequence'] as int;
      if (sequence <= controller.sequence) continue;
      if (sequence != controller.sequence + 1) {
        throw const FormatException('Incomplete ink journal.');
      }
      final add = [
        for (final s in json['add'] as List)
          InkStroke.fromJson(s as Map<String, dynamic>),
      ];
      final remove = [
        for (final id in json['remove'] as List)
          controller.index[id as String] ??
              (throw const FormatException('Invalid ink journal.')),
      ];
      controller.apply(InkEdit(add: add, remove: remove));
    }
    final snapshot = controller.snapshot();
    return (snapshot, base, saved);
  } finally {
    controller.dispose();
  }
}

String _legacyInkGeneration(Notebook note) =>
    'legacy-${note.id}-${note.modified.microsecondsSinceEpoch}';

Future<void> _saveInkOnly(String path, Notebook note, InkDocument ink) =>
    Isolate.run(() {
      final (_, pdf, _) = LocalNotebookRepository.decodeWithInk(
        File(path).readAsBytesSync(),
      );
      _checkpoint(path, note.modified);
      _writeNotebook(path, note, pdf, ink: ink, preserveInk: false);
      _pruneHistory(path);
    }, debugName: 'noter:checkpoint-ink');

/// Close/recovery paths include already-flushed journal edits even when the
/// process died before its next archive checkpoint.
Future<void> _checkpointInkJournalAsync(String path) => Isolate.run(
  () => _checkpointInkJournal(path),
  debugName: 'noter:save-ink-checkpoint',
);

void _checkpointInkJournal(String path, {void Function()? onInvalidJournal}) {
  final file = File(path);
  final journal = _inkJournalFor(path);
  if (!file.existsSync() || !journal.existsSync()) return;
  final content = LocalNotebookRepository.decodeWithInk(file.readAsBytesSync());
  final InkDocument ink;
  try {
    (ink, _, _) = _readInk(path, journal.path, content: content);
  } catch (error) {
    if (onInvalidJournal == null ||
        (error is! FormatException &&
            error is! TypeError &&
            error is! StateError)) {
      rethrow;
    }
    onInvalidJournal();
    return;
  }
  if (!journal.existsSync()) return;
  final (note, pdf, _) = content;
  _writeNotebook(
    path,
    note.copy(modified: journal.lastModifiedSync()),
    pdf,
    ink: ink,
    preserveInk: false,
  );
  journal.deleteSync();
}
