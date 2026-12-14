import 'dart:async';
import 'package:noter/data/markdown_document.dart';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException, SystemChannels;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noter/data/notebook.dart';
import 'package:noter/sync/sync_controller.dart';
import 'package:noter/sync/sync_crypto.dart';
import 'package:noter/ui/noter_theme.dart';
import 'package:noter/ui/sync_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late LocalNotebookRepository repository;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('noter-http-');
    repository = LocalNotebookRepository(directory);
    FlutterSecureStorage.setMockInitialValues({});
  });
  tearDown(() => directory.delete(recursive: true));

  test(
    'cancel stalled headers and response bodies, keep local notes and retry',
    () async {
      final key = await SyncCrypto.generateRecoveryKey();
      final crypto = await SyncCrypto.create(key, 'offline-test');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final controller = SyncController(repository);
      final bytes = MarkdownDocument('Local changes').encode();
      final note = await repository.create('Local', bytes, paper: 'markdown');
      Completer<void>? stalled;
      var streamBody = false;
      var sessions = 0;
      server.listen((request) async {
        await request.drain<void>();
        final response = request.response;
        if (request.uri.path == '/api/v1/session') {
          sessions++;
          final waiting = stalled;
          if (waiting != null) {
            if (streamBody) {
              response.write('{');
              await response.flush();
            }
            waiting.complete();
            return;
          }
          response.write(
            jsonEncode({
              'version': 1,
              'account': 'offline-test',
              'key_check': crypto.keyCheck,
            }),
          );
        } else if (request.uri.path == '/api/v1/key-check') {
          response.statusCode = 204;
        } else if (request.uri.path == '/api/v1/changes') {
          response.write('{"cursor":0,"items":[]}');
        } else {
          response.statusCode = 404;
        }
        await response.close();
      });
      try {
        await HttpOverrides.runWithHttpOverrides(() async {
          await controller.connect(
            'http://127.0.0.1:${server.port}',
            'a' * 64,
            key,
            allowHttp: true,
          );
          expect(controller.error, isNull);
          for (final body in [false, true]) {
            streamBody = body;
            final waiting = stalled = Completer<void>();
            final running = controller.synchronize();
            final queued = controller.synchronizePreferences();
            await waiting.future.timeout(const Duration(seconds: 5));
            expect(controller.canCancel, isTrue);
            controller.cancelSync();
            controller.cancelSync();
            await Future.wait([
              running,
              queued,
            ]).timeout(const Duration(seconds: 2));
            expect(controller.busy, isFalse);
            expect(controller.cancelled, isTrue);
            expect(controller.lastSyncedAt, isNull);
            expect(controller.error, isNull);
            expect(await repository.load(note.id), orderedEquals(bytes));
          }
          expect(sessions, 3);
          stalled = null;
          await controller.synchronize(noteId: 'absent', onlyIfChanged: true);
          expect(controller.error, isNull);
          expect(controller.cancelled, isFalse);
          expect(controller.lastSyncedAt, isNotNull);
        }, _RealNetwork());
      } finally {
        controller.dispose();
        await server.close(force: true);
      }
    },
  );

  test(
    'HTTP consent survives configuration reload and can be revoked without deleting credentials',
    () async {
      final storage = const FlutterSecureStorage();
      final key = await SyncCrypto.generateRecoveryKey();
      final crypto = await SyncCrypto.create(key, 'http-test');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var requests = 0;
      server.listen((request) async {
        requests++;
        expect(request.headers.value('authorization'), 'Bearer ${'a' * 64}');
        if (request.uri.path == '/api/v1/session') {
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode({
              'version': 1,
              'account': 'http-test',
              'key_check': crypto.keyCheck,
            }),
          );
        } else if (request.uri.path == '/api/v1/key-check') {
          final body = await utf8.decoder.bind(request).join();
          expect(jsonDecode(body)['value'], crypto.keyCheck);
          expect(body, isNot(contains(key)));
          request.response.statusCode = 204;
        } else {
          request.response.statusCode = 404;
        }
        await request.response.close();
      });
      final controller = SyncController(repository, storage: storage);
      try {
        await HttpOverrides.runWithHttpOverrides(
          () => controller.connect(
            'http://127.0.0.1:${server.port}',
            'a' * 64,
            key,
            allowHttp: true,
          ),
          _RealNetwork(),
        );
        expect(controller.error, isNull);
        expect(controller.enabled, true);
        expect(controller.usesHttp, true);
        expect(controller.warnsAboutHttp, isFalse);
        expect(requests, 2);
        final file = File('${directory.path}/.server-sync.json');
        final config =
            jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        expect(config['allowInsecureHttp'], true);
        expect(config.toString(), isNot(contains(key)));
        final secret =
            jsonDecode((await storage.read(key: 'noter.sync.credentials'))!)
                as Map<String, dynamic>;
        // Simulate a previously confirmed LAN origin; loading must not contact it.
        config['server'] = 'http://sync.example.org:5150';
        secret['server'] = config['server'];
        config['automatic'] = true;
        await file.writeAsString(jsonEncode(config));
        await storage.write(
          key: 'noter.sync.credentials',
          value: jsonEncode(secret),
        );
        final reopened = SyncController(repository, storage: storage);
        await reopened.load();
        expect(reopened.enabled, true);
        expect(reopened.allowInsecureHttp, true);
        expect(reopened.warnsAboutHttp, isTrue);
        expect(reopened.automatic, true);
        expect(requests, 2);
        await reopened.disableHttp();
        expect(reopened.enabled, false);
        expect(reopened.allowInsecureHttp, false);
        expect(reopened.automatic, false);
        expect(await storage.read(key: 'noter.sync.credentials'), isNotNull);
        final disabled =
            jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        expect(disabled['allowInsecureHttp'], false);
        expect(disabled['enabled'], false);
        await reopened.synchronize();
        expect(reopened.error, isNotNull);
        expect(requests, 2);
        reopened.dispose();
        // An old or edited config cannot silently grant remote HTTP permission.
        config.remove('allowInsecureHttp');
        await file.writeAsString(jsonEncode(config));
        final legacy = SyncController(repository, storage: storage);
        await legacy.load();
        expect(legacy.enabled, false);
        legacy.dispose();
      } finally {
        controller.dispose();
        await server.close(force: true);
      }
    },
  );

  test(
    'connecting to a different HTTP origin never inherits saved consent',
    () async {
      final controller = SyncController(repository);
      controller.allowInsecureHttp = true;
      await controller.connect('http://192.0.2.1:5150', 'a' * 64, 'not-a-key');
      expect(controller.enabled, false);
      expect(controller.error, contains('explicitly allow HTTP'));
      controller.dispose();
    },
  );

  test(
    'disconnect removes derived cache and preserves local baselines',
    () async {
      final controller = SyncController(repository);
      addTearDown(controller.dispose);
      final disposable = [
        '.sync-cache/account/blocks/cached',
        '.sync-extras/.history/old.noter',
        '.sync-extras/.trash/removed.noter',
      ];
      final retained = [
        '.history/old.noter',
        '.trash/removed.noter',
        '.sync-state-account.json',
        '.sync-extras/.sync-state-account.json',
        '.sync-extras/current.noter',
      ];
      File file(String path) => File('${directory.path}/$path');
      for (final path in [...disposable, ...retained]) {
        await file(path).create(recursive: true);
      }
      await controller.disconnect();
      expect(controller.error, isNull);
      for (final path in disposable) {
        expect(await file(path).exists(), isFalse, reason: path);
      }
      for (final path in retained) {
        expect(await file(path).exists(), isTrue, reason: path);
      }
    },
  );

  test('overlapping actions run in submission order', () async {
    final controller = SyncController(repository);
    addTearDown(controller.dispose);
    final first = controller.setAutomatic(true);
    final second = controller.setSettingsSync(false);
    final third = controller.setAutomatic(false);
    expect(controller.busy, isTrue);
    await Future.wait([first, second, third]);
    expect(controller.busy, isFalse);
    expect(controller.automatic, isFalse);
    expect(controller.settingsSync, isFalse);
    expect(controller.error, isNull);
  });

  test('a locked keychain can recover in the same session', () async {
    final key = await SyncCrypto.generateRecoveryKey();
    const server = 'https://example.invalid';
    final file = File('${directory.path}/.server-sync.json');
    await file.writeAsString(
      jsonEncode({'server': server, 'enabled': true, 'automatic': true}),
    );
    final storage = _InitiallyLockedStorage(
      jsonEncode({
        'server': server,
        'token': 'a' * 64,
        'key': key,
        'account': 'example',
      }),
    );
    final controller = SyncController(repository, storage: storage);
    addTearDown(controller.dispose);
    await controller.load();
    expect(controller.enabled, isFalse);
    expect(controller.status, contains('Unlock the keychain'));
    expect((jsonDecode(await file.readAsString()) as Map)['enabled'], isTrue);
    await controller.load();
    expect(controller.enabled, isTrue);
    expect(controller.automatic, isTrue);
    expect(storage.reads, 2);
  });

  testWidgets(
    'connected settings can copy the key and safely close open tabs',
    (tester) async {
      final controller = _FormController(repository)
        ..enabled = true
        ..serverUrl = 'https://example.org'
        ..status = 'Ready to sync.';
      addTearDown(controller.dispose);
      var closed = 0;
      String? copied;
      final messages = tester.binding.defaultBinaryMessenger;
      messages.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      });
      addTearDown(
        () => messages.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: NoterTheme.light,
          home: SyncPage(
            controller: controller,
            hasOpenDocuments: true,
            onSaveAndCloseDocuments: () async => ++closed == 2,
          ),
        ),
      );

      expect(find.text('Connected'), findsOneWidget);
      expect(find.widgetWithText(TextField, 'Server address'), findsNothing);
      expect(find.text('Sync now'), findsNothing);
      final show = find.text('Show recovery key');
      await tester.scrollUntilVisible(
        show,
        140,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(show);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Copy recovery key'));
      await tester.pumpAndSettle();
      expect(copied, 'example-recovery-key');
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();

      final save = find.text('Save and close all tabs');
      await tester.scrollUntilVisible(
        save,
        -140,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.text('Sync now'), findsNothing);
      expect(
        find.text(
          'Could not save all open documents. The tabs are still open.',
        ),
        findsOneWidget,
      );
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(closed, 2);
      expect(save, findsNothing);
      expect(find.text('Sync now'), findsOneWidget);
    },
  );

  testWidgets(
    'HTTP warning requires confirmation and address changes reset form consent',
    (tester) async {
      final controller = _FormController(repository);
      await tester.pumpWidget(
        MaterialApp(
          theme: NoterTheme.light,
          home: SyncPage(controller: controller),
        ),
      );
      final address = find.widgetWithText(TextField, 'Server address');
      await tester.ensureVisible(address);
      await tester.enterText(address, 'http://192.168.1.20:5150');
      await tester.pumpAndSettle();
      final toggle = find.widgetWithText(
        SwitchListTile,
        'Allow HTTP for this new connection',
      );
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(
        find.textContaining('192.168.1.20', findRichText: true),
        findsWidgets,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(toggle).value, false);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Allow HTTP anyway'));
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(toggle).value, true);
      await tester.ensureVisible(address);
      await tester.enterText(address, 'http://192.168.1.21:5150');
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(toggle).value, false);
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Allow HTTP anyway'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Connect to server'));
      await tester.tap(find.text('Connect to server'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Safely saved'));
      await tester.pumpAndSettle();
      expect(controller.confirmedHttp, true);
      expect(controller.connectedUrl, 'http://192.168.1.21:5150');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    },
  );

  testWidgets(
    'active HTTP warning and disable action fit a phone with large text',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final controller = _FormController(repository)
        ..enabled = true
        ..allowInsecureHttp = true
        ..automatic = true
        ..serverUrl = 'http://192.168.1.20:5150';
      await tester.pumpWidget(
        MaterialApp(
          theme: NoterTheme.light,
          home: SyncPage(controller: controller),
        ),
      );
      final disable = find.text('Disable HTTP connection');
      await tester.scrollUntilVisible(
        disable,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(disable);
      await tester.pumpAndSettle();
      expect(controller.usesHttp, false);
      expect(controller.automatic, false);
      expect(find.text('HTTP active – connection without TLS'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    },
  );
}

class _RealNetwork extends HttpOverrides {}

class _FormController extends SyncController {
  _FormController(super.repository);
  bool? confirmedHttp;
  String? connectedUrl;
  @override
  Future<void> connect(
    String url,
    String token,
    String recoveryKey, {
    bool allowHttp = false,
  }) async {
    confirmedHttp = allowHttp;
    connectedUrl = url;
  }

  @override
  Future<String?> recoveryKey() async => 'example-recovery-key';

  @override
  Future<void> disableHttp() async {
    enabled = false;
    automatic = false;
    allowInsecureHttp = false;
    notifyListeners();
  }
}

class _InitiallyLockedStorage extends FlutterSecureStorage {
  _InitiallyLockedStorage(this.credentials);
  final String credentials;
  int reads = 0;

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (reads++ == 0) throw PlatformException(code: 'keychain-locked');
    return credentials;
  }
}
