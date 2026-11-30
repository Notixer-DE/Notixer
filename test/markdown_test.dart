import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noter/data/document_task.dart';
import 'package:noter/data/file_gateway.dart';
import 'package:noter/data/markdown_document.dart';
import 'package:noter/data/markdown_library.dart';
import 'package:noter/data/markdown_session.dart';
import 'package:noter/data/notebook.dart';
import 'package:noter/data/paper.dart';
import 'package:noter/data/quick_todos.dart';
import 'package:noter/data/todo_items.dart';
import 'package:noter/sync/notebook_sync.dart';

import 'media_test.dart' show samplePng;
import 'sync_scenarios.dart' show MemoryRemote;

Uint8List textBytes(String text) => Uint8List.fromList(utf8.encode(text));
Uint8List zipFiles(Map<String, Uint8List> files) {
  final archive = Archive();
  for (final entry in files.entries) {
    archive.addFile(ArchiveFile(entry.key, entry.value.length, entry.value));
  }
  return ZipEncoder().encodeBytes(archive);
}

void main() {
  test('heading targets share renderer slugs, labels and duplicate suffixes', () {
    final targets = markdownHeadingTargets(
      '## **Grüße** & Code\n\n## Grüße & Code\n\n```\n# Ignored\n```\n\nSetext\n------',
    );
    expect(targets, [
      (title: 'Grüße & Code', slug: 'grüße--code', level: 2),
      (title: 'Grüße & Code', slug: 'grüße--code-1', level: 2),
      (title: 'Setext', slug: 'setext', level: 2),
    ]);
    expect(
      targets.map((h) => h.slug),
      markdownHeadings(
        '## **Grüße** & Code\n\n## Grüße & Code\n\n```\n# Ignored\n```\n\nSetext\n------',
      ),
    );
  });

  test('symbol-only headings have stable nonempty link targets', () {
    final targets = markdownHeadingTargets('# 📘\n\n# !!!\n\n# 📘');
    expect(targets.map((heading) => heading.slug).toSet(), hasLength(3));
    expect(targets.every((heading) => heading.slug.isNotEmpty), isTrue);
    final links = markdownLinks('[[#📘]] [[#!!!]] [[C#]]');
    expect(Uri.parse(links[0].href).fragment, targets[0].slug);
    expect(Uri.parse(links[1].href).fragment, targets[1].slug);
    expect(Uri.parse(links[2].href).pathSegments.single, 'C#');
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late LocalNotebookRepository repo;
  late MarkdownLibrary library;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('noter-markdown-');
    repo = LocalNotebookRepository(Directory('${root.path}/notes'));
    library = MarkdownLibrary(repo);
  });
  tearDown(() => root.delete(recursive: true));

  test(
    'wiki links resolve spaces, Unicode, slashes and literal percent escapes',
    () async {
      final target = await library.create('München / 100% %20');
      final origin = await library.create('Origin');
      const source = '[[München / 100% %20#Eintrag|Open]]';
      await repo.save(origin, MarkdownDocument(source).encode());
      final link = markdownLinks(source).single;
      expect(
        MarkdownLibrary.target([target, origin], origin, link.href)?.id,
        target.id,
      );
      expect((await library.backlinks(target)).map((note) => note.id), [
        origin.id,
      ]);
    },
  );

  test(
    'an unreadable Markdown payload does not blank other backlinks',
    () async {
      final target = await library.create('Target');
      final origin = await library.create('Origin');
      final broken = await library.create('Broken');
      await repo.save(origin, MarkdownDocument('[[Target]]').encode());
      await File('${repo.directory.path}/${broken.id}.noter').writeAsBytes(
        zipFiles({
          'manifest.json': textBytes(jsonEncode(broken.toJson())),
          broken.payloadName: textBytes('invalid payload'),
        }),
      );
      expect((await library.backlinks(target)).map((note) => note.id), [
        origin.id,
      ]);
    },
  );

  test(
    'Markdown, unknown syntax and binary images round trip losslessly',
    () async {
      const source =
          '# Grüße\n\n**Bold** and *italic*\n\n- [ ] Task\n\n'
          '[Link][ref]\n\n[ref]: https://example.org\n\n'
          '<custom data-value="keep">Unbekannt</custom>\n\n![Bild](assets/a.png)\n';
      final document = MarkdownDocument(source, {
        'assets/a.png': Uint8List.fromList([1, 2, 3]),
      });
      final decoded = MarkdownDocument.decode(document.encode());
      expect(decoded.source, source);
      expect(decoded.assets['assets/a.png'], [1, 2, 3]);
      final note = await repo.create(
        'Note',
        document.encode(),
        paper: 'markdown',
      );
      final (imported, bytes) = await LocalNotebookRepository.decodeValidated(
        await repo.exportArchive(note),
      );
      expect(imported.isMarkdown, true);
      expect(imported.toJson()['version'], 4);
      expect(MarkdownDocument.decode(bytes).source, source);
      expect((await repo.list()).single.title, 'Note');
      expect(MarkdownDocument.decode(await repo.load(note.id)).source, source);
    },
  );

  test(
    'task offsets exclude code and handle nested, quoted and ordered tasks',
    () {
      const source =
          '- [ ] oben\n'
          '  - [x] Child\n'
          '> - [ ] Quote\n\n'
          '1. [X] Nummer\n\n'
          '```\n- [ ] kein Task\n```\n\n'
          '    - [ ] auch Code\n\n'
          '- [ ]\n';
      final offsets = markdownTaskOffsets(source);
      expect(offsets.map((i) => source[i]).toList(), [' ', 'x', ' ', 'X', ' ']);
      for (final i in offsets) {
        expect(source[i - 1], '[');
        expect(source[i + 1], ']');
      }
    },
  );

  test('task tracking comments are hidden in preview and literal in code', () {
    const comment = '<!-- notixer-task eyJ3b3JrTWlsbGlzZWNvbmRzIjo2MDB9 -->';
    const source =
        '- [ ] Tracked task $comment\n\n'
        '`$comment`\n\n'
        '```text\n$comment\n```\n';
    final preview = parseMarkdownForPreview(source);
    expect(preview.first.textContent, 'Tracked task');
    expect(preview[1].textContent, comment);
    expect(preview[2].textContent.trim(), comment);
    expect(markdownTaskOffsets(source), [3]);
  });

  test(
    'parser discovers reference links, not fenced examples; headings are stable',
    () {
      const source =
          '# Grüße!\n\n# Grüße!\n\n[Note][n]\n\n[n]: other.md#section\n\n'
          '```\n[kein Link](code.md)\n```\n![Bild](assets/p.png)';
      expect(markdownLinks(source).map((l) => l.href), [
        'other.md#section',
        'assets/p.png',
      ]);
      expect(markdownHeadings(source), ['grüße', 'grüße-1']);
      expect(
        resolveMarkdownPath('gruppe/note.md', '../other.md#section'),
        'other.md',
      );
      expect(resolveMarkdownPath('note.md', '../../secret'), isNull);
      expect(resolveMarkdownPath('note.md', 'file:///secret'), isNull);
      expect(resolveMarkdownPath('note.md', 'https://example.org'), isNull);
      expect(
        resolveMarkdownPath('kurs/a.md', 'andere%20notiz.md'),
        'kurs/andere notiz.md',
      );
    },
  );

  test(
    'malicious paths, malformed UTF-8 and oversized Markdown are rejected',
    () async {
      for (final path in [
        '../escape',
        '/absolute',
        r'assets\escape',
        'assets/../bad',
      ]) {
        expect(
          () => MarkdownDocument('x', {path: Uint8List(1)}).encode(),
          throwsFormatException,
        );
      }
      expect(
        () => MarkdownDocument.decode(
          zipFiles({
            'document.md': Uint8List.fromList([255]),
          }),
        ),
        throwsFormatException,
      );
      expect(
        () => MarkdownDocument(
          'x' * (MarkdownDocument.maxTextBytes + 1),
        ).encode(),
        throwsFormatException,
      );
      await expectLater(
        library.importBundle(zipFiles({'../escape.md': textBytes('x')})),
        throwsFormatException,
      );
      expect(await repo.list(), isEmpty);
    },
  );

  test(
    'rename and organization preserve relative links and backlinks',
    () async {
      final a = await library.create('A');
      final b = await library.create('B');
      final source = '[B](<${MarkdownLibrary.linkTo(a, b)}>)';
      await repo.save(a, MarkdownDocument(source).encode());
      final folder = await repo.catalog.ensureFolder('Studies');
      final renamed = await repo.save(
        b.copy(title: 'Neuer Title', folderId: folder.id),
        await repo.load(b.id),
      );
      final notes = await repo.list();
      expect(
        MarkdownLibrary.target(notes, a, MarkdownLibrary.linkTo(a, b))?.title,
        'Neuer Title',
      );
      expect((await library.backlinks(renamed)).single.id, a.id);
    },
  );

  test(
    'cyclic bundle with PDFs and local images reimports without link rewrites',
    () async {
      final image = samplePng;
      final notes = await library.importBundle(
        zipFiles({
          'kurs/a.md': textBytes(
            '# A\n\n[B](b.md#grundlagen)\n![Bild](assets/p.png)\n[PDF](skript.pdf)',
          ),
          'kurs/b.md': textBytes('# B\n\n## Grundlagen\n\n[Back](a.md)'),
          'kurs/assets/p.png': image,
          'kurs/skript.pdf': await createPaper('blank'),
        }),
      );
      final a = notes.firstWhere((n) => n.title == 'A');
      final b = notes.firstWhere((n) => n.title == 'B');
      expect(MarkdownLibrary.target(await repo.list(), a, 'b.md')?.id, b.id);
      final exported = await library.exportBundle(a);
      final other = LocalNotebookRepository(Directory('${root.path}/other'));
      final imported = await MarkdownLibrary(other).importBundle(exported);
      final newA = imported.firstWhere((n) => n.title == 'A');
      final newB = imported.firstWhere((n) => n.title == 'B');
      expect(newA.id, isNot(a.id));
      expect(
        MarkdownLibrary.target(imported, newA, 'b.md#grundlagen')?.id,
        newB.id,
      );
      final document = MarkdownDocument.decode(await other.load(newA.id));
      expect(document.source, contains('[B](b.md#grundlagen)'));
      expect(document.assets['assets/p.png'], image);
      expect(imported.where((n) => !n.isMarkdown).length, 1);
      // The same import twice uses a new namespace, never ambiguous live paths.
      await MarkdownLibrary(other).importBundle(exported);
      expect(
        MarkdownLibrary.target(await other.list(), newA, 'b.md')?.id,
        newB.id,
      );
    },
  );

  test(
    'missing links survive import/export; unsupported bundle files fail before saving',
    () async {
      final note = await library.importText(
        'a.md',
        textBytes('[Fehlt](missing.md)\n'),
      );
      final exported = ZipDecoder().decodeBytes(
        await library.exportBundle(note),
      );
      expect(
        utf8.decode(exported.find(note.documentPath)!.content),
        '[Fehlt](missing.md)\n',
      );
      await expectLater(
        library.importBundle(
          zipFiles({'ok.md': textBytes('ok'), 'unknown.bin': Uint8List(4)}),
        ),
        throwsFormatException,
      );
      expect((await repo.list()).length, 1);
    },
  );

  test(
    'ZIP import accepts OS metadata and BOM but validates linked media',
    () async {
      final plain = await library.importText(
        'raw.md',
        textBytes('\uFEFF# Plain'),
      );
      expect(plain.title, 'Plain');
      final imported = await library.importBundle(
        zipFiles({
          'folder/main.md': textBytes(
            '\uFEFF# Report\n\n![Image](assets/a.png)',
          ),
          'folder/assets/a.png': samplePng,
          'folder/.DS_Store': textBytes('macOS metadata'),
          'folder/Thumbs.db': textBytes('Windows metadata'),
          '__MACOSX/folder/._main.md': textBytes('resource fork'),
        }),
      );
      expect(imported.single.title, 'Report');
      expect(
        MarkdownDocument.decode(await repo.load(imported.single.id)).assets,
        {'assets/a.png': samplePng},
      );
      await expectLater(
        library.importBundle(
          zipFiles({
            'broken.md': textBytes('![Broken](assets/a.png)'),
            'assets/a.png': textBytes('not an image'),
          }),
        ),
        throwsFormatException,
      );
      expect((await repo.list()).length, 2);
    },
  );

  test(
    'removed attachments leave saved notes and can be restored by undo',
    () async {
      const source = '![Image](assets/a.png)';
      final document = MarkdownDocument(source, {'assets/a.png': samplePng});
      final note = await repo.create(
        'Diagram',
        document.encode(),
        paper: 'markdown',
      );
      final session = MarkdownSession(note, document, repo);
      addTearDown(session.dispose);
      session.update(document.copy(source: 'Removed image'));
      expect(await session.save(), isTrue);
      expect(MarkdownDocument.decode(await repo.load(note.id)).assets, isEmpty);
      session.update(session.document.copy(source: source));
      expect(await session.save(), isTrue);
      expect(MarkdownDocument.decode(await repo.load(note.id)).assets, {
        'assets/a.png': samplePng,
      });
    },
  );

  test('text imports and relative attachment paths stay portable', () async {
    for (final extension in ['txt', 'markdown', 'MD']) {
      final note = await library.importText(
        'handout.$extension',
        textBytes('Text'),
      );
      expect(note.documentPath.toLowerCase(), endsWith('/handout.md'));
      expect(MarkdownDocument.decode(await repo.load(note.id)).source, 'Text');
    }
    expect(MarkdownDocument.safePath('.'), isFalse);
    final original = await repo.create(
      'Drawing',
      MarkdownDocument('![Drawing](./assets/drawing.png)', {
        'assets/drawing.png': samplePng,
      }).encode(),
      paper: 'markdown',
    );
    final exported = await library.exportBundle(original);
    final other = LocalNotebookRepository(Directory('${root.path}/portable'));
    final copy = (await MarkdownLibrary(other).importBundle(exported)).single;
    final document = MarkdownDocument.decode(await other.load(copy.id));
    expect(document.assets['assets/drawing.png'], samplePng);
  });

  test('export names are portable and truncate by UTF-8 bytes', () {
    expect(FileGateway.exportName('.Notes', 'pdf'), 'Notes.pdf');
    expect(FileGateway.exportName('CON.report', 'pdf'), '_CON.report.pdf');
    expect(FileGateway.exportName('NUL.pdf', 'pdf'), '_NUL.pdf');
    expect(FileGateway.exportName('...', 'pdf'), 'Notixer.pdf');
    final name = FileGateway.exportName('📝' * 100, 'pdf');
    expect(utf8.encode(name).length, lessThanOrEqualTo(255));
    expect(name, '📝' * 62 + '.pdf');
  });

  test(
    'unused attachments do not make exported bundles unimportable',
    () async {
      final note = await repo.create(
        'Ohne Bild',
        MarkdownDocument('Text', {
          'assets/unused.png': Uint8List.fromList([1, 2]),
        }).encode(),
        paper: 'markdown',
      );
      final bundle = await library.exportBundle(note);
      final other = LocalNotebookRepository(Directory('${root.path}/clean'));
      final imported = await MarkdownLibrary(other).importBundle(bundle);
      expect(
        MarkdownDocument.decode(await other.load(imported.single.id)).source,
        'Text',
      );
    },
  );

  test(
    'history and trash restore Markdown and attachments as new identities',
    () async {
      final note = await library.create('Historie');
      await repo.save(note, MarkdownDocument('Neuer Stand').encode());
      final history = await repo.recovery(id: note.id);
      expect(history, isNotEmpty);
      final old = await repo.restore(history.first);
      expect(MarkdownDocument.decode(await repo.load(old.id)).source, '');
      await repo.delete(note.id);
      final trash = (await repo.recovery()).single;
      final restored = await repo.restore(trash);
      expect(restored.id, isNot(note.id));
      expect(
        MarkdownDocument.decode(await repo.load(restored.id)).source,
        'Neuer Stand',
      );
    },
  );

  test('Markdown sync and offline conflicts preserve each source', () async {
    final remote = MemoryRemote();
    final b = LocalNotebookRepository(Directory('${root.path}/b'));
    final note = await library.create('Synchronisiert');
    await NotebookSync(repo, remote).run();
    await NotebookSync(b, remote).run();
    expect((await b.list()).single.isMarkdown, true);
    await repo.save(note, MarkdownDocument('Stand A').encode());
    await b.save((await b.list()).single, MarkdownDocument('Stand B').encode());
    await NotebookSync(repo, remote).run();
    await NotebookSync(b, remote).run();
    await NotebookSync(repo, remote).run();
    final sources = <String>{};
    for (final n in await repo.list()) {
      sources.add(MarkdownDocument.decode(await repo.load(n.id)).source);
    }
    expect(sources, {'Stand A', 'Stand B'});
  });

  test(
    'autosave drains edits made during a write and retries without losing source',
    () async {
      final note = await library.create('Save');
      final delayed = _DelayedRepository(repo);
      final session = MarkdownSession(note, MarkdownDocument(''), delayed);
      session.update(MarkdownDocument('Erster Stand'));
      final saving = session.save();
      await delayed.started.future;
      session.update(MarkdownDocument('Secondr Stand'));
      delayed.release.complete();
      expect(await saving, true);
      expect(session.dirty, false);
      expect(
        MarkdownDocument.decode(await repo.load(note.id)).source,
        'Secondr Stand',
      );
      delayed.fail = true;
      session.update(MarkdownDocument('Bleibt erhalten'));
      expect(await session.save(), false);
      expect(session.document.source, 'Bleibt erhalten');
      expect(session.dirty, true);
      delayed.fail = false;
      expect(await session.save(), true);
      session.dispose();
    },
  );
  test('a save persists revisions made during the repository flush', () async {
    final note = await library.create('Save');
    final delayed = _DelayedRepository(repo)..first = false;
    final flushStarted = Completer<void>();
    final releaseFlush = Completer<void>();
    delayed.beforeFlush = () async {
      if (flushStarted.isCompleted) return;
      flushStarted.complete();
      await releaseFlush.future;
    };
    final session = MarkdownSession(note, MarkdownDocument(''), delayed);
    addTearDown(session.dispose);
    final saving = session.save();
    await flushStarted.future;
    session.update(MarkdownDocument('Edited during flush'));
    final closing = session.save();
    releaseFlush.complete();
    expect(await saving, isTrue);
    expect(await closing, isTrue);
    expect(session.dirty, isFalse);
    expect(
      MarkdownDocument.decode(await repo.load(note.id)).source,
      'Edited during flush',
    );
  });

  test('a failed immediate task edit preserves prior unsaved text', () async {
    final note = await library.create('Save');
    final delayed = _DelayedRepository(repo)
      ..first = false
      ..fail = true;
    final session = MarkdownSession(note, MarkdownDocument(''), delayed);
    addTearDown(session.dispose);
    session.update(MarkdownDocument('- [ ] Prior unsaved task'));
    expect(
      await session.saveDocument(MarkdownDocument('- [x] Prior unsaved task')),
      isFalse,
    );
    expect(session.document.source, '- [ ] Prior unsaved task');
    expect(session.dirty, isTrue);
    delayed.fail = false;
    expect(await session.save(), isTrue);
    expect(
      MarkdownDocument.decode(await repo.load(note.id)).source,
      '- [ ] Prior unsaved task',
    );
  });

  test('pasting a copied task retains a shared link and checked state', () {
    final original = copyLinkedDocumentTask(
      r'- [x] Buy \[tea\]',
      3,
      generateId: () => 'common-task',
    );
    final source = appendTodoItem('- [ ] Existing\r\n', original.clipboard);
    final item = todoListItems(source).last;
    expect(item.text, 'Buy [tea]');
    expect(item.done, isTrue);
    expect(documentTaskLinkId(source, item.offset), original.linkId);
    expect(source.endsWith('\r\n'), isTrue);
    final ordinary = appendTodoItem('', '- [ ] Plain label');
    expect(todoListItems(ordinary).single.text, '- [ ] Plain label');
  });

  test('stopping a countdown clears its target and preserves elapsed time', () {
    final now = DateTime.utc(2026, 1, 1);
    final starting = updateDocumentTask(
      '- [ ] Focus',
      3,
      timer: TodoTimerAction.start,
      countdown: const Duration(minutes: 1),
      now: now,
    );
    final stopped = updateDocumentTask(
      starting,
      3,
      timer: TodoTimerAction.stop,
      now: now.add(const Duration(minutes: 2)),
    );
    final restarted = updateDocumentTask(
      stopped,
      3,
      timer: TodoTimerAction.start,
      now: now.add(const Duration(minutes: 3)),
    );
    final todo = documentTask(restarted, 3, 'Focus', fallback: now);
    expect(todo.countdownMilliseconds, isNull);
    expect(todo.countdownEndAtWorkMilliseconds, isNull);
    expect(todo.workMilliseconds, const Duration(minutes: 2).inMilliseconds);
  });

  test('close drains an edit made by a save-completion listener', () async {
    final note = await library.create('Save');
    final session = MarkdownSession(note, MarkdownDocument(''), repo);
    addTearDown(session.dispose);
    session.update(MarkdownDocument('Initial edit'));
    Future<bool>? close;
    var edited = false;
    session.addListener(() {
      if (session.saving || edited) return;
      edited = true;
      session.update(MarkdownDocument('Final edit'));
      close = session.save();
    });
    final saving = session.save();
    expect(await saving, isTrue);
    expect(await close, isTrue);
    expect(
      MarkdownDocument.decode(await repo.load(note.id)).source,
      'Final edit',
    );
  });
}

class _DelayedRepository implements NotebookRepository {
  _DelayedRepository(this.delegate);
  final NotebookRepository delegate;
  final started = Completer<void>(), release = Completer<void>();
  bool fail = false, first = true;
  @override
  Future<Notebook> save(Notebook note, Uint8List bytes) async {
    if (first) {
      first = false;
      started.complete();
      await release.future;
    }
    if (fail) throw const FileSystemException('Disk full');
    return delegate.save(note, bytes);
  }

  Future<void> Function()? beforeFlush;
  @override
  Future<void> flush() async {
    await beforeFlush?.call();
    await delegate.flush();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
