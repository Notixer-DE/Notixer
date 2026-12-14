import "dart:typed_data";
import 'dart:io';
import 'dart:convert';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart' show SingleActivator;
import 'package:flutter_test/flutter_test.dart';
import 'package:noter/data/catalog.dart';
import 'package:noter/data/drawing_preferences.dart';
import 'package:noter/data/document_task.dart';
import 'package:noter/data/file_date_filter.dart';
import 'package:noter/data/keyboard_shortcuts.dart';
import 'package:noter/data/knowledge.dart';
import 'package:noter/data/library_backup.dart';
import 'package:noter/data/markdown_document.dart';
import 'package:noter/data/notebook.dart';
import 'package:noter/data/paper.dart';
import 'package:noter/data/quick_todos.dart';
import 'package:noter/sync/library_extras_sync.dart';
import 'package:noter/sync/notebook_sync.dart';
import 'package:noter/sync/sync_revision.dart';
import 'sync_scenarios.dart';

class CountingRemote extends MemoryRemote {
  int downloads = 0, discoveries = 0, connections = 0;
  @override
  Future<String> accountId() async {
    connections++;
    return super.accountId();
  }

  @override
  Future<List<SyncRevision>> list() {
    discoveries++;
    return super.list();
  }

  @override
  Future<Uint8List> download(SyncRevision revision) {
    downloads++;
    return super.download(revision);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late LocalNotebookRepository a, b;
  late CountingRemote remote;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('notixer-extras-');
    a = LocalNotebookRepository(Directory('${root.path}/a'));
    b = LocalNotebookRepository(Directory('${root.path}/b'));
    remote = CountingRemote();
  });
  tearDown(() async {
    await a.flush();
    await b.flush();
    await root.delete(recursive: true);
  });
  Future<SyncReport> sync(
    LocalNotebookRepository repo, {
    bool syncSettings = true,
    bool? syncPdfPages,
  }) async {
    final session = SyncSessionRemote(remote);
    await NotebookSync(
      repo,
      session,
      includeSettingsConflicts: syncSettings,
    ).run();
    return LibraryExtrasSync(
      repo,
      session,
      syncSettings: syncSettings,
      syncPdfPages: syncPdfPages,
    ).run();
  }

  test('PDF pages and other preferences can sync independently', () async {
    final left = a.catalog.readingPositions;
    final right = b.catalog.readingPositions;
    await left.save({'pdf': 4});
    await left.saveMarkdown('markdown', 180);
    await a.catalog.drawingPreferences.setWholeStrokeEraser(true);
    await right.saveMarkdown('local-markdown', 27);

    // Check downloads from a device that already publishes full settings too.
    await sync(a);
    await sync(b, syncSettings: false, syncPdfPages: true);
    expect(right.pageFor('pdf', 10), 4);
    expect(right.markdownOffset('markdown'), 0);
    expect(right.markdownOffset('local-markdown'), 27);
    expect(b.catalog.drawingPreferences.wholeStrokeEraser, isFalse);

    await right.save({'pdf': 6});
    await sync(b, syncSettings: false, syncPdfPages: true);
    await sync(a);
    expect(left.pageFor('pdf', 10), 6);
    expect(left.markdownOffset('local-markdown'), 0);

    await left.save({'pdf': 8});
    await sync(a);
    await sync(b, syncSettings: true, syncPdfPages: false);
    expect(right.pageFor('pdf', 10), 6);
    expect(right.markdownOffset('markdown'), 180);
    expect(b.catalog.drawingPreferences.wholeStrokeEraser, isTrue);

    await sync(b, syncSettings: false, syncPdfPages: true);
    expect(right.pageFor('pdf', 10), 8);
    expect(right.markdownOffset('markdown'), 180);
  });

  test('board status survives sync conflicts and backup restore', () async {
    final left = KnowledgeStore(a);
    final right = KnowledgeStore(b);
    final task = await left.addQuickTodo('Prepare agenda');
    final running = await left.changeQuickTodoTimer(
      task.id,
      timer: TodoTimerAction.start,
    );
    final note = await left.capture(
      'Agenda notes',
      updateDocumentTask('- [ ] Gather notes', 3, stage: TodoStage.doing),
    );
    await sync(a);
    await sync(b);
    final offline = (await right.quickTodos.read())[task.id]!;
    expect(offline.stage, TodoStage.doing);
    await left.changeTaskStatus(running, true);
    await right.changeTask(
      KnowledgeTask.fromQuickTodo(offline).withTimer(stage: TodoStage.doing),
    );
    await sync(a);
    await sync(b);
    await sync(a);
    for (final store in [left, right]) {
      final merged = (await store.quickTodos.read())[task.id]!;
      expect(merged.stage, TodoStage.done);
      expect(merged.timerStartedAt, isNull);
    }

    final destination = LocalNotebookRepository(
      Directory('${root.path}/restored'),
    );
    final snapshot = await LibraryBackup(b).snapshot();
    final notes = await LibraryBackup(destination).restore(snapshot);
    final restored = notes.singleWhere(
      (restored) => restored.title == note.title,
    );
    final source = MarkdownDocument.decode(
      await destination.load(restored.id),
    ).source;
    expect(
      documentTask(source, 3, '', fallback: restored.modified).stage,
      TodoStage.doing,
    );
    expect(
      (await KnowledgeStore(destination).quickTodos.read())[task.id]!.stage,
      TodoStage.done,
    );
    await destination.flush();
  });

  test(
    'sync preserves local toolbar layout and page counts without exporting them',
    () async {
      final display = a.catalog.displayPreferences;
      await display.update({
        'readingZoom': 1.4,
        'pages.note': 2,
        'toolOrder': ['Undo', 'Pen'],
        'accent': 0xff246789,
      });
      await sync(a);
      await sync(b);
      await sync(a);
      await display.reload();
      expect(display.strings('toolOrder'), ['Undo', 'Pen']);
      expect(display.number('pages.note'), 2);
      expect(display.number('accent'), 0xff246789);
      expect(b.catalog.displayPreferences.number('pages.note'), 0);
      expect(b.catalog.displayPreferences.zoom('readingZoom'), 1.4);
    },
  );

  test('paused settings stay local while library items still sync', () async {
    await a.catalog.displayPreferences.set('readingZoom', 1.4);
    await b.catalog.displayPreferences.set('readingZoom', 1.6);
    await a.catalog.readingPositions.save({'note': 4});
    await a.catalog.setPreset(
      0,
      const PenPreset('Fine', 'ink', 0xff123456, 1.5, .8),
    );
    final store = KnowledgeStore(a);
    await store.updateSettings((settings) {
      settings.templates.add(const MarkdownTemplate('plan', 'Plan', 'Plan'));
      settings.journalTemplate = 'plan';
      settings.automaticBackups = false;
    });
    final task = await store.addQuickTodo('Prepare the slides');
    final now = DateTime(2026);
    final settingsNotice = Notebook(
      id: 'settings_extra_conflict_${'a' * 40}',
      title: 'Settings conflict',
      paper: 'markdown',
      created: now,
      modified: now,
      tags: const ['Sync conflict'],
    );
    final noteConflict = Notebook(
      id: 'conflict_${'b' * 40}',
      title: 'Note conflict',
      paper: 'markdown',
      created: now,
      modified: now,
      tags: const ['Sync conflict'],
    );
    for (final note in [settingsNotice, noteConflict]) {
      await a.save(note, MarkdownDocument('A conflict copy').encode());
    }
    await sync(a);
    final revisionCount = remote.revisions.length;
    await sync(b, syncSettings: false);
    expect(remote.revisions.length, revisionCount);
    expect((await b.list()).map((n) => n.id), [noteConflict.id]);
    expect(b.catalog.displayPreferences.zoom('readingZoom'), 1.6);
    expect(b.catalog.readingPositions.pageFor('note', 20), isNot(4));
    expect(b.catalog.presets.map((p) => p.name), isNot(contains('Fine')));
    final copy = KnowledgeStore(b);
    await copy.load();
    expect(copy.templates.map((t) => t.id), contains('plan'));
    expect(copy.journalTemplate, 'daily');
    expect(copy.automaticBackups, isTrue);
    expect(await copy.quickTodos.read(), contains(task.id));

    await sync(b);
    expect((await b.list()).map((n) => n.id), contains(settingsNotice.id));
    expect(b.catalog.readingPositions.pageFor('note', 20), 4);
    expect(b.catalog.presets.first.name, 'Fine');
    await copy.reload();
    expect(copy.journalTemplate, 'plan');
    expect(copy.automaticBackups, isFalse);
  });

  test(
    'pausing preserves the baseline for concurrent settings edits',
    () async {
      await a.catalog.displayPreferences.set('readingZoom', 1.4);
      await sync(a);
      await sync(b);
      await a.catalog.displayPreferences.set('readingZoom', 1.2);
      await b.catalog.displayPreferences.set('readingZoom', 1.6);
      await sync(a);

      final paused = await sync(b, syncSettings: false);
      expect(paused.conflicts, 0);
      expect(await b.list(), isEmpty);
      expect(b.catalog.displayPreferences.zoom('readingZoom'), 1.6);
      await sync(a);
      expect(a.catalog.displayPreferences.zoom('readingZoom'), 1.2);

      await sync(b);
      expect((await b.list()).where((n) => n.isSettingsConflict), hasLength(1));
    },
  );

  test('stale settings editors preserve each other’s changes', () async {
    final views = KnowledgeStore(a), templates = KnowledgeStore(a);
    await views.load();
    await templates.load();
    await Future.wait([
      templates.updateSettings((settings) {
        settings.templates.add(const MarkdownTemplate('test', 'Plan', 'Plan'));
      }),
      views.updateSettings((settings) {
        settings.views.add(const KnowledgeView('Open', openTasks: true));
      }),
    ]);
    final result = KnowledgeStore(a);
    await result.load();
    expect(result.templates.map((entry) => entry.id), contains('test'));
    expect(result.views.single.name, 'Open');
  });

  test(
    'full sync includes templates, empty folders, views, tool state, reading and display choices',
    () async {
      final folder = await a.catalog.ensureFolder('Empty folder');
      await a.catalog.setPreset(
        0,
        const PenPreset('Fine', 'ink', 0xff123456, 1.5, .8),
      );
      await a.catalog.drawingPreferences.setWholeStrokeEraser(true);
      a.catalog.drawingPreferences.rememberTool(
        const DrawingToolChoice('ink', 0xff123456, 3, .7),
      );
      await a.catalog.readingPositions.save({'some-note': 5});
      await a.catalog.displayPreferences.set('readingZoom', 1.4);
      final store = KnowledgeStore(a);
      await store.load();
      store.templates.add(
        const MarkdownTemplate('meeting', 'Meeting', '## Agenda\n- [ ] Talk'),
      );
      store.journalTemplate = 'meeting';
      final dateFilter = FileDateFilter(
        FileDateField.modified,
        DateTime(2026, 11, 12),
        DateTime(2026, 11, 18),
      );
      store.views.add(
        KnowledgeView('Folder view', folder: folder.id, dateFilter: dateFilter),
      );
      await store.save();
      final pdf = await a.templates.save(
        'PDF page',
        await createPaper('blank'),
        page: 0,
      );
      await sync(a);
      await sync(b);
      final copy = KnowledgeStore(b);
      await copy.load();
      expect(copy.templates.map((t) => t.id), contains('meeting'));
      expect(copy.journalTemplate, 'meeting');
      expect(b.catalog.folderName(copy.views.single.folder), 'Empty folder');
      expect(copy.views.single.dateFilter, dateFilter);
      expect(b.catalog.presets.first.name, 'Fine');
      expect(b.catalog.drawingPreferences.wholeStrokeEraser, true);
      expect(b.catalog.drawingPreferences.lastTool!.width, 3);
      expect(b.catalog.readingPositions.pageFor('some-note', 20), 5);
      expect(b.catalog.displayPreferences.zoom('readingZoom'), 1.4);
      expect(
        (await b.templates.list()).where((t) => !t.builtIn).single.id,
        pdf.id,
      );
      expect(
        await b.list(),
        isEmpty,
        reason: 'Staging records are not library documents',
      );
      await Future<void>.delayed(const Duration(milliseconds: 2100));
      remote.downloads = 0;
      remote.discoveries = 0;
      final result = await sync(b);
      expect(result.uploaded, 0);
      expect(result.downloaded, 0);
      expect(remote.downloads, 0);
      expect(remote.discoveries, 1);
    },
  );
  test(
    'independent settings merge and template deletions reach the other device',
    () async {
      final store = KnowledgeStore(a);
      await store.load();
      store.templates.add(const MarkdownTemplate('custom', 'Custom', 'Hello'));
      await store.save();
      await sync(a);
      await sync(b);
      await a.catalog.drawingPreferences.setWholeStrokeEraser(true);
      await b.catalog.drawingPreferences.setStraightStrokes(true);
      await sync(a);
      await sync(b);
      await sync(a);
      expect(a.catalog.drawingPreferences.straightStrokes, true);
      expect(b.catalog.drawingPreferences.wholeStrokeEraser, true);
      await store.reload();
      store.templates.removeWhere((t) => t.id == 'custom');
      await store.save();
      await sync(a);
      await sync(b);
      final copy = KnowledgeStore(b);
      await copy.load();
      expect(copy.templates.any((t) => t.id == 'custom'), false);
    },
  );
  test(
    'concurrent template edits preserve both variants without exposing staging notes',
    () async {
      final initial = KnowledgeStore(a);
      await initial.load();
      initial.templates = [const MarkdownTemplate('x', 'Shared', 'Original')];
      await initial.save();
      await sync(a);
      await sync(b);
      final aa = KnowledgeStore(a), bb = KnowledgeStore(b);
      await aa.load();
      await bb.load();
      aa.templates = [const MarkdownTemplate('x', 'Shared', 'From A')];
      bb.templates = [const MarkdownTemplate('x', 'Shared', 'From B')];
      await aa.save();
      await bb.save();
      await sync(a);
      await sync(b);
      await sync(a);
      await sync(b);
      await aa.reload();
      await bb.reload();
      expect(aa.templates.map((t) => t.source).toSet(), {'From A', 'From B'});
      expect(bb.templates.map((t) => t.source).toSet(), {'From A', 'From B'});
      expect(await a.list(), isEmpty);
      expect(await b.list(), isEmpty);
    },
  );
  test(
    'unchanged preferences use the cached identity without a server request',
    () async {
      await a.catalog.displayPreferences.set('readingZoom', 1.4);
      final account = await remote.accountId();
      await LibraryExtrasSync(a, remote, cachedAccountId: account).run();
      final previous = (remote.connections, remote.discoveries);
      final skipped = await LibraryExtrasSync(
        a,
        remote,
        cachedAccountId: account,
      ).run(onlyIfChanged: true);
      expect(skipped.skipped, isTrue);
      expect((remote.connections, remote.discoveries), previous);
      await a.catalog.displayPreferences.set('readingZoom', 1.6);
      final applied = await LibraryExtrasSync(
        a,
        remote,
        cachedAccountId: account,
      ).run(onlyIfChanged: true);
      expect(applied.skipped, isFalse);
      expect(remote.connections, greaterThan(previous.$1));
    },
  );

  test('keyboard shortcuts sync between devices only when enabled', () async {
    File file(LocalNotebookRepository repo) =>
        File('${repo.directory.path}/${KeyboardShortcuts.fileName}');
    final source = KeyboardShortcuts(file(a));
    final target = KeyboardShortcuts(file(b));
    addTearDown(source.dispose);
    addTearDown(target.dispose);
    const shortcut = AppShortcut.searchLibrary;
    const custom = SingleActivator(
      LogicalKeyboardKey.keyY,
      control: true,
      alt: true,
    );
    await source.assign(shortcut, custom);
    await sync(a);
    await sync(b, syncSettings: false);
    expect(await file(b).exists(), isFalse);
    await sync(b);
    await target.load();
    expect(target[shortcut]?.keys, custom.keys);
    final next = await sync(b);
    expect(next.uploaded, 0);
  });

  test(
    'settings-only automatic sync skips discovery when the local fingerprint is unchanged',
    () async {
      await a.catalog.readingPositions.saveMarkdown('a', 125);
      await LibraryExtrasSync(a, remote).run();
      remote.discoveries = 0;
      await LibraryExtrasSync(a, remote).run(onlyIfChanged: true);
      expect(remote.discoveries, 0);
      await a.catalog.readingPositions.saveMarkdown('a', 250);
      await LibraryExtrasSync(a, remote).run(onlyIfChanged: true);
      expect(remote.discoveries, 1);
      await LibraryExtrasSync(b, remote).run();
      expect(b.catalog.readingPositions.markdownOffset('a'), 250);
    },
  );
  test(
    'concurrent setting values remain visible as conflict notes and retries settle',
    () async {
      a.catalog.drawingPreferences.rememberTool(
        const DrawingToolChoice('ink', 0xff000000, 1, 1),
      );
      await sync(a);
      await sync(b);
      a.catalog.drawingPreferences.rememberTool(
        const DrawingToolChoice('ink', 0xff000000, 2, 1),
      );
      b.catalog.drawingPreferences.rememberTool(
        const DrawingToolChoice('ink', 0xff000000, 3, 1),
      );
      await sync(a);
      await sync(b);
      await sync(a);
      await sync(b);
      expect(
        a.catalog.drawingPreferences.lastTool,
        b.catalog.drawingPreferences.lastTool,
      );
      expect(
        (await a.list()).where((n) => n.tags.contains('Sync conflict')),
        isNotEmpty,
      );
      final result = await sync(b);
      expect(result.uploaded, 0);
      expect(result.conflicts, 0);
      final conflicts = (await a.list()).where(
        (note) => note.isSettingsConflict,
      );
      for (final conflict in conflicts) {
        await a.delete(conflict.id);
      }
      await sync(a);
      expect(
        (await a.list()).where((note) => note.isSettingsConflict),
        isEmpty,
      );
    },
  );
  for (final accept in [true, false]) {
    test(
      'resolving a setting conflict (accept: $accept) archives it on both devices',
      () async {
        void chooseWidth(LocalNotebookRepository repo, double width) => repo
            .catalog
            .drawingPreferences
            .rememberTool(DrawingToolChoice('ink', 0xff000000, width, 1));
        chooseWidth(a, 1);
        await sync(a);
        await sync(b);
        chooseWidth(a, 2);
        chooseWidth(b, 3);
        await sync(a);
        await sync(b);
        await sync(a);
        final conflict = (await b.list()).single;
        expect(conflict.tags, ['Sync conflict']);
        final currentWidth = b.catalog.drawingPreferences.lastTool!.width;
        final wantedWidth = accept ? (currentWidth == 2 ? 3 : 2) : currentWidth;
        await LibraryExtrasSync.resolveSettingConflict(
          b,
          conflict.id,
          accept: accept,
        );
        await sync(b);
        await sync(a);
        await sync(b);
        for (final repo in [a, b]) {
          expect(repo.catalog.drawingPreferences.lastTool!.width, wantedWidth);
          final archived = (await repo.list()).single;
          expect(archived.id, conflict.id);
          expect(archived.isArchivedSettingsConflict, isTrue);
          expect(archived.folderName, 'Archived settings conflicts');
        }
      },
    );
  }
  test('apply failure rolls back downloaded folders and templates', () async {
    await a.catalog.ensureFolder('Remote project');
    await a.templates.save('Remote worksheet', await createPaper('blank'));
    final knowledge = KnowledgeStore(a);
    await knowledge.load();
    await knowledge.save();
    await sync(a);

    await b.directory.create(recursive: true);
    final blocked = await Directory(
      '${b.directory.path}/.knowledge.json.tmp',
    ).create();
    await expectLater(
      LibraryExtrasSync(b, remote).run(),
      throwsA(isA<FileSystemException>()),
    );
    expect(b.catalog.folders, isEmpty);
    expect(
      (await b.templates.list()).where((template) => !template.builtIn),
      isEmpty,
    );
    expect(await b.catalog.file.exists(), isFalse);

    await blocked.delete();
    await sync(b);
    expect(b.catalog.folders.single.name, 'Remote project');
    expect(
      (await b.templates.list())
          .where((template) => !template.builtIn)
          .single
          .name,
      'Remote worksheet',
    );
  });

  test(
    'paused settings restore folders without publishing default presets',
    () async {
      await a.catalog.ensureFolder('Remote project');
      await a.catalog.setPreset(
        0,
        const PenPreset('Custom', 'ink', 0xff224466, 2, 1),
      );
      await sync(a);

      await b.directory.create(recursive: true);
      await b.catalog.file.writeAsString('invalid catalog');
      await sync(b, syncSettings: false);
      expect(b.catalog.needsFolderSyncRestore, isFalse);
      expect(b.catalog.needsSyncRestore, isTrue);
      await b.catalog.ensureFolder('New local project');
      await sync(b, syncSettings: false);
      await sync(a);
      expect(
        a.catalog.folders.map((folder) => folder.name),
        contains('New local project'),
      );
      expect(a.catalog.presets.first.name, 'Custom');
      await sync(b);
      expect(b.catalog.presets.first.name, 'Custom');
      expect(b.catalog.needsSyncRestore, isFalse);
    },
  );

  test(
    'sync keeps a missing-folder view scoped after remote deletion',
    () async {
      final folder = await a.catalog.ensureFolder('Remote project');
      final knowledge = KnowledgeStore(a);
      await knowledge.load();
      knowledge.views = [KnowledgeView('Scoped', folder: folder.id)];
      await knowledge.save();
      await sync(a);
      await sync(b);

      await a.catalog.removeFolder(folder.id);
      // Send only the folder tombstone, as when an older device deleted the
      // folder before uploading a refreshed view.
      final staging = LocalNotebookRepository(
        Directory('${a.directory.path}/.sync-extras'),
      );
      await staging.delete(libraryExtraId('folder', 'remote project'));
      await NotebookSync(staging, remote, extras: true).run();
      await sync(b);
      expect(b.catalog.folders, isEmpty);
      final local = KnowledgeStore(b);
      await local.load();
      expect(local.views.single.folder, startsWith('missing:'));
    },
  );

  test(
    'an external settings write aborts application and a retry retains both template edits',
    () async {
      final aa = KnowledgeStore(a);
      await aa.load();
      aa.templates = [const MarkdownTemplate('x', 'Shared', 'Original')];
      await aa.save();
      await sync(a);
      await sync(b);
      aa.templates = [const MarkdownTemplate('x', 'Shared', 'Remote edit')];
      await aa.save();
      await sync(a);
      final bb = KnowledgeStore(b);
      await bb.load();
      remote.beforeDownload = () async {
        remote.beforeDownload = null;
        bb.templates = [
          const MarkdownTemplate('x', 'Shared', 'External local edit'),
        ];
        await bb.save();
      };
      await expectLater(
        LibraryExtrasSync(b, remote).run(),
        throwsA(isA<SyncFailure>()),
      );
      expect(
        jsonDecode(await bb.file.readAsString())['templates'][0]['source'],
        'External local edit',
      );
      await sync(b);
      await sync(a);
      await aa.reload();
      await bb.reload();
      expect(bb.templates.map((t) => t.source).toSet(), {
        'External local edit',
        'Remote edit',
      });
      expect(aa.templates.map((t) => t.source).toSet(), {
        'External local edit',
        'Remote edit',
      });
    },
  );
  test(
    'unchanged document sync reuses the local winner and transfers no payload',
    () async {
      await a.create('PDF', await createPaper('blank'));
      await NotebookSync(a, remote).run();
      expect(
        remote.downloads,
        0,
        reason: 'Do not download a document just uploaded by this device',
      );
      await NotebookSync(b, remote).run();
      remote.downloads = 0;
      await NotebookSync(a, remote).run();
      await NotebookSync(b, remote).run();
      expect(remote.downloads, 0);
    },
  );
  test(
    'corrupt or missing optional preferences never delete synced choices or folders',
    () async {
      await a.catalog.ensureFolder('Keep this folder');
      await a.catalog.displayPreferences.set('readingZoom', 1.5);
      await a.catalog.drawingPreferences.setWholeStrokeEraser(true);
      await a.catalog.readingPositions.saveMarkdown('note', 180);
      await sync(a);
      await sync(b);
      await File(
        '${b.directory.path}/.display-preferences.json',
      ).writeAsString('{broken');
      await File(
        '${b.directory.path}/.drawing-preferences.json',
      ).writeAsString('{broken');
      await File(
        '${b.directory.path}/.reading-positions.json',
      ).writeAsString('{broken');
      b = LocalNotebookRepository(b.directory);
      await sync(b);
      await sync(a);
      expect(b.catalog.folders.single.name, 'Keep this folder');
      expect(b.catalog.displayPreferences.zoom('readingZoom'), 1.5);
      expect(b.catalog.drawingPreferences.wholeStrokeEraser, true);
      expect(b.catalog.readingPositions.markdownOffset('note'), 180);
      expect(
        await File(
          '${b.directory.path}/.display-preferences.json.invalid',
        ).exists(),
        true,
      );
      expect(a.catalog.displayPreferences.zoom('readingZoom'), 1.5);
    },
  );
  test(
    'folder casing converges and does not generate repeated preference revisions',
    () async {
      await a.catalog.ensureFolder('Studies');
      await b.catalog.ensureFolder('studies');
      await sync(a);
      await sync(b);
      await sync(a);
      await sync(b);
      await sync(a);
      expect(a.catalog.folders.single.name, b.catalog.folders.single.name);
      final report = await sync(b);
      expect(report.uploaded, 0);
      expect(report.conflicts, 0);
    },
  );
  test(
    'a corrupt library catalog neither deletes synced folders nor resets presets elsewhere',
    () async {
      await a.catalog.ensureFolder('Work');
      await a.catalog.setPreset(
        0,
        const PenPreset('Fine', 'ink', 0xff123456, 1.5, .8),
      );
      await sync(a);
      await sync(b);
      expect(b.catalog.folderName(b.catalog.folders.single.id), 'Work');
      await a.flush();
      await File('${a.directory.path}/.library.json').writeAsString('{broken');
      a = LocalNotebookRepository(Directory('${root.path}/a'));
      await a.catalog.load();
      expect(a.catalog.loadWarning, isNotNull);
      final report = await LibraryExtrasSync(
        a,
        SyncSessionRemote(remote),
      ).run();
      expect(report.uploaded, 0);
      await sync(b);
      expect(b.catalog.folders.map((f) => f.name), ['Work']);
      expect(b.catalog.presets.first.name, 'Fine');
      // The intact remote catalog restores the corrupt device locally.
      expect(a.catalog.folders.map((f) => f.name), ['Work']);
      expect(a.catalog.presets.first.name, 'Fine');
      expect(
        await File('${a.directory.path}/.library.json.invalid').exists(),
        true,
      );
    },
  );
  test(
    'a corrupt library catalog keeps folders of notes, quick to-dos and views',
    () async {
      final work = await a.catalog.ensureFolder('Work');
      // Without documents, this folder's local ID is lost with the catalog.
      final empty = await a.catalog.ensureFolder('Empty');
      final created = await a.create('Plan', await createPaper('blank'));
      await a.save(
        created.copy(folderId: work.id, folderName: work.name),
        await a.load(created.id),
      );
      final store = KnowledgeStore(a);
      await store.load();
      final todo = await store.addQuickTodo('Call', projectId: empty.id);
      store.views.add(KnowledgeView('Empty view', folder: empty.id));
      await store.save();
      await sync(a);
      await sync(b);
      await a.flush();
      await File('${a.directory.path}/.library.json').writeAsString('{broken');
      a = LocalNotebookRepository(Directory('${root.path}/a'));
      await a.catalog.load();
      expect(a.catalog.needsSyncRestore, true);
      // Folder identities referenced by documents survive the recovery.
      expect(a.catalog.folderName(work.id), 'Work');
      final report = await sync(a);
      expect(report.uploaded, 0);
      expect(a.catalog.needsSyncRestore, false);
      expect(a.catalog.loadWarning, isNull);
      expect(a.catalog.folders.map((f) => f.name).toSet(), {'Work', 'Empty'});
      expect(a.catalog.folderName(work.id), 'Work');
      expect((await a.list()).single.folderId, work.id);
      final localTodo = (await QuickTodoStore(a.directory).read())[todo.id]!;
      expect(a.catalog.folderName(localTodo.project), 'Empty');
      final localViews = KnowledgeStore(a);
      await localViews.load();
      expect(a.catalog.folderName(localViews.views.single.folder), 'Empty');
      await sync(b);
      expect(b.catalog.folders.map((f) => f.name).toSet(), {'Work', 'Empty'});
      expect(b.catalog.folderName((await b.list()).single.folderId), 'Work');
      final remoteTodo = (await QuickTodoStore(b.directory).read())[todo.id]!;
      expect(b.catalog.folderName(remoteTodo.project), 'Empty');
      final remoteViews = KnowledgeStore(b);
      await remoteViews.load();
      expect(b.catalog.folderName(remoteViews.views.single.folder), 'Empty');
      // Once restored, the device syncs normally again without churn.
      expect((await sync(a)).uploaded, 0);
    },
  );
}
