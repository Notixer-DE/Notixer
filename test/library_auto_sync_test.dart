import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noter/data/file_gateway.dart';
import 'package:noter/data/markdown_document.dart';
import 'package:noter/data/markdown_library.dart';
import 'package:noter/data/notebook.dart';
import 'package:noter/sync/sync_controller.dart';
import 'package:noter/ui/document_tab.dart';
import 'package:noter/ui/library.dart';
import 'package:noter/ui/markdown_editor.dart';
import 'package:noter/ui/noter_theme.dart';

import 'markdown_widget_test.dart' show markdownIo;

class _RecordingSync extends SyncController {
  _RecordingSync(super.repository);
  @override
  bool busy = false;

  final calls = <String?>[];

  void report(String message, {required bool working}) {
    busy = working;
    status = message;
    notifyListeners();
  }

  @override
  Future<void> load() async {
    enabled = true;
    automatic = true;
  }

  @override
  Future<void> synchronize({
    String? noteId,
    bool onlyIfChanged = false,
  }) async => calls.add(noteId);
}

void main() {
  testWidgets('paused settings hide notices and preserve file conflicts', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final root = Directory.systemTemp.createTempSync('noter-sync-conflicts-');
    final repository = LocalNotebookRepository(root);
    final sync = _RecordingSync(repository);
    final workspace = LibraryWorkspaceController();
    addTearDown(() async {
      workspace.conflicts.dispose();
      sync.dispose();
      await root.delete(recursive: true);
    });
    final now = DateTime(2026);
    await tester.runAsync(() async {
      for (final (id, title) in [
        ('settings_extra_conflict_${'a' * 40}', 'Settings conflict'),
        ('conflict_${'b' * 40}', 'File conflict'),
      ]) {
        await repository.save(
          Notebook(
            id: id,
            title: title,
            paper: 'markdown',
            created: now,
            modified: now,
          ),
          MarkdownDocument('Conflict copy').encode(),
        );
      }
    });
    await tester.pumpWidget(
      MaterialApp(
        home: LibraryPage(
          repository: repository,
          syncController: sync,
          workspaceController: workspace,
        ),
      ),
    );
    await markdownIo(tester, () => sync.calls.isNotEmpty);
    expect(workspace.conflicts.value, 2);
    expect(find.text('Settings conflict'), findsOneWidget);

    await tester.runAsync(() => sync.setSettingsSync(false));
    await tester.pump();
    expect(workspace.conflicts.value, 1);
    expect(find.text('Settings conflict'), findsNothing);
    expect(find.text('File conflict'), findsOneWidget);

    await tester.runAsync(() => sync.setSettingsSync(true));
    await tester.pump();
    expect(workspace.conflicts.value, 2);
    expect(find.text('Settings conflict'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'sync progress updates the banner without rebuilding the file list',
    (tester) async {
      final root = Directory.systemTemp.createTempSync('noter-sync-progress-');
      final repository = LocalNotebookRepository(root);
      final sync = _RecordingSync(repository);
      addTearDown(() async {
        sync.dispose();
        await root.delete(recursive: true);
      });
      await tester.pumpWidget(
        MaterialApp(
          home: LibraryPage(repository: repository, syncController: sync),
        ),
      );
      await markdownIo(tester, () => sync.calls.isNotEmpty);
      sync.report('Uploading 1 of 100', working: true);
      await tester.pump();
      final scroll = find.byType(CustomScrollView);
      final list = tester.widget<CustomScrollView>(scroll);
      expect(find.text('Uploading 1 of 100'), findsOneWidget);

      sync.report('Uploading 2 of 100', working: true);
      await tester.pump();
      expect(find.text('Uploading 2 of 100'), findsOneWidget);
      expect(tester.widget<CustomScrollView>(scroll), same(list));

      sync.report('Finished', working: false);
      await tester.pump();
      expect(tester.widget<CustomScrollView>(scroll), isNot(same(list)));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('closing an editor syncs only saved changes, not viewed notes', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final root = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('noter-library-sync-'),
    ))!;
    final repository = LocalNotebookRepository(root);
    final sync = _RecordingSync(repository);
    addTearDown(() async {
      FileGateway.beforeClose = null;
      sync.dispose();
      await root.delete(recursive: true);
    });
    final a = await tester.runAsync(
      () => MarkdownLibrary(repository).create('Edit this note'),
    );
    await tester.runAsync(
      () => MarkdownLibrary(repository).create('Leave this note alone'),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: NoterTheme.light,
        home: LibraryPage(repository: repository, syncController: sync),
      ),
    );
    await markdownIo(tester, () => sync.calls.isNotEmpty);
    expect(sync.calls, [null]); // Startup still performs a full sync.
    sync.calls.clear();

    Future<void> open() async {
      await tester.tap(find.text('Edit this note'));
      await markdownIo(
        tester,
        () => find.byType(MarkdownEditorPage).evaluate().isNotEmpty,
      );
    }

    Future<void> close() async {
      await tester.tap(find.byTooltip('Back to library'));
      await markdownIo(
        tester,
        () => find.byType(MarkdownEditorPage).evaluate().isEmpty,
      );
    }

    await open();
    await close();
    expect(sync.calls, isEmpty);

    await open();
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('markdown-source')),
      '# Changed content',
    );
    await close();
    await markdownIo(tester, () => sync.calls.contains(a!.id));
    expect(sync.calls, [a!.id]);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('a rename is saved and queued during an existing sync', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final root = Directory.systemTemp.createTempSync('noter-queued-sync-');
    final repository = LocalNotebookRepository(root);
    final sync = _RecordingSync(repository);
    addTearDown(() async {
      sync.dispose();
      await root.delete(recursive: true);
    });
    final note = (await tester.runAsync(
      () => MarkdownLibrary(repository).create('Original title'),
    ))!;
    await tester.pumpWidget(
      MaterialApp(
        theme: NoterTheme.light,
        home: LibraryPage(repository: repository, syncController: sync),
      ),
    );
    await markdownIo(tester, () => sync.calls.isNotEmpty);
    sync.calls.clear();
    await tester.tap(find.byTooltip('File actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    await tester.enterText(
      find.descendant(of: dialog, matching: find.byType(TextField)),
      'Renamed during sync',
    );
    sync.report('Existing sync', working: true);
    await tester.pump();
    await tester.tap(find.descendant(of: dialog, matching: find.text('Save')));
    final renamed = find.text('Renamed during sync');
    bool savedIsVisible() =>
        dialog.evaluate().isEmpty && renamed.evaluate().isNotEmpty;
    for (var i = 0; i < 150 && !savedIsVisible(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(renamed, findsOneWidget);
    expect(sync.calls, isEmpty);
    final saved = (await tester.runAsync(repository.list))!;
    expect(saved.single.title, 'Renamed during sync');

    sync.report('Existing sync finished', working: false);
    await markdownIo(tester, () => sync.calls.contains(note.id));
    expect(sync.calls, [note.id]);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
