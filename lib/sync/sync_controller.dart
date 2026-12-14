import 'library_extras_sync.dart';
import 'device_pairing.dart';
import 'dart:async';
import 'package:http/http.dart' as http;
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../data/notebook.dart';
import 'notebook_sync.dart';
import 'server_remote.dart';
import 'sync_crypto.dart';
import 'sync_revision.dart';

typedef LiveCredentials = ({Uri server, String token, SyncCrypto crypto});

class SyncController extends ChangeNotifier {
  SyncController(this.repository, {FlutterSecureStorage? storage})
    : _storage =
          storage ??
          const FlutterSecureStorage(
            mOptions: MacOsOptions(usesDataProtectionKeychain: false),
          );
  final LocalNotebookRepository repository;
  final FlutterSecureStorage _storage;
  ServerRemote? _remote;
  Future<void> _actions = Future<void>.value();
  int _pending = 0;
  bool _disposed = false, _keychainLocked = false;
  bool enabled = false, automatic = false;
  bool Function(String)? isOpen;
  int transferred = 0, currentFile = 0, totalFiles = 0;
  bool offline = false;
  final _pendingNotes = <String, int>{};
  int _revision = 0;
  Iterable<String> get pendingNotes => _pendingNotes.keys;
  void queueNotes(Iterable<String> ids) {
    for (final id in ids) {
      _pendingNotes[id] = ++_revision;
    }
    _notify();
  }

  void _bytes(int count) {
    final before = transferred;
    transferred += count;
    if (before ~/ 262144 != transferred ~/ 262144) _notify();
  }

  bool get busy => _pending != 0;
  int _generation = 0;
  int get syncGeneration => _generation;
  bool _syncing = false;
  bool _cancelled = false;
  bool get canCancel => _syncing && !_cancelled;
  bool get cancelled => _cancelled;

  void cancelSync() {
    if (!canCancel) return;
    _generation++;
    _cancelled = true;
    status = 'Cancelling sync…';
    _remote?.cancelSync();
    _notify();
  }

  void _checkCancelled() {
    if (_cancelled) throw const SyncFailure('Sync cancelled.');
  }

  void _progress(String value) {
    _checkCancelled();
    status = value;
    _notify();
  }

  bool _settingsSync = true;
  bool get settingsSync => _settingsSync;
  bool _pdfPageSync = true;
  bool get pdfPageSync => _pdfPageSync;
  bool includesNote(Notebook note) => settingsSync || !note.isSettingsConflict;
  bool allowInsecureHttp = false;
  bool get usesHttp => enabled && Uri.tryParse(serverUrl)?.scheme == 'http';
  bool get warnsAboutHttp {
    final server = Uri.tryParse(serverUrl);
    return enabled && server?.scheme == 'http' && !isLoopbackServer(server!);
  }

  String serverUrl = '', status = 'Server sync is disabled.';
  String? error;
  DateTime? lastSyncedAt;
  Future<void>? _loading;
  File get _file => File('${repository.directory.path}/.server-sync.json');
  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      await _loadConfiguration();
      _keychainLocked = false;
    } on PlatformException {
      _loading = null;
      _keychainLocked = true;
      enabled = false;
      automatic = false;
      _remote?.close();
      _remote = null;
      status = 'Unlock the keychain, then retry sync.';
      _notify();
    } catch (_) {
      enabled = false;
      automatic = false;
      _remote?.close();
      _remote = null;
      _keychainLocked = false;
      status =
          'Server configuration or keychain unavailable. Please reconnect.';
      _notify();
    }
  }

  Future<void> _loadConfiguration() async {
    if (!await _file.exists()) return;
    final config =
        jsonDecode(await _file.readAsString()) as Map<String, dynamic>;
    serverUrl = config['server'] as String;
    automatic = config['automatic'] == true;
    _settingsSync = config['settingsSync'] != false;
    _pdfPageSync = (config['pdfPageSync'] as bool?) ?? _settingsSync;
    allowInsecureHttp = config['allowInsecureHttp'] == true;
    enabled = config['enabled'] == true;
    if (enabled) {
      final secret = await _storage.read(key: 'noter.sync.credentials');
      if (secret == null) {
        enabled = false;
        status = 'The device key is missing. Please reconnect.';
      } else {
        final credentials = jsonDecode(secret) as Map<String, dynamic>;
        if (credentials['server'] != serverUrl) {
          enabled = false;
          throw const SyncFailure(
            'Saved credentials belong to a different server. Please reconnect.',
          );
        }
        final remote = await _makeRemote(
          serverUrl,
          credentials['token'] as String,
          credentials['key'] as String,
          credentials['account'] as String,
          allowHttp: allowInsecureHttp,
        );
        if (_disposed) {
          remote.close();
          return;
        }
        _remote = remote;
        status = 'Ready to sync.';
      }
    }
    _notify();
  }

  Future<ServerRemote> _makeRemote(
    String url,
    String token,
    String key,
    String account, {
    bool allowHttp = false,
  }) async {
    final crypto = await SyncCrypto.create(key, account);
    return ServerRemote(
      server: validateServerUrl(url, allowInsecureHttp: allowHttp),
      allowInsecureHttp: allowHttp,
      token: token,
      crypto: crypto,
      cache: Directory(
        '${repository.directory.path}/.sync-cache/${crypto.identify('$url:$account')}',
      ),
    );
  }

  Future<void> _save({bool? settingsSync, bool? pdfPageSync}) async {
    await _file.parent.create(recursive: true);
    final temp = File('${_file.path}.tmp');
    await temp.writeAsString(
      jsonEncode({
        'server': serverUrl,
        'enabled': enabled,
        'automatic': automatic,
        'settingsSync': settingsSync ?? _settingsSync,
        'pdfPageSync': pdfPageSync ?? _pdfPageSync,
        'allowInsecureHttp': allowInsecureHttp,
      }),
      flush: true,
    );
    await temp.rename(_file.path);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> _loadForAction() async {
    await load();
    if (_keychainLocked) {
      throw const SyncFailure('Unlock the keychain, then retry sync.');
    }
  }

  Future<void> _action(Future<void> Function() action, {bool sync = false}) {
    final generation = _generation;
    if (_disposed) return Future<void>.value();
    _pending++;
    final result = _actions.then((_) async {
      try {
        if (_disposed || (sync && generation != _generation)) return;
        _syncing = sync;
        if (sync) {
          transferred = currentFile = totalFiles = 0;
          offline = false;
          _remote?.onBytes = _bytes;
        }
        _cancelled = false;
        error = null;
        _notify();
        await action();
      } catch (e) {
        if (sync && _cancelled) return;
        error = switch (e) {
          SyncFailure() => e.message,
          FormatException() => e.message,
          FileSystemException() =>
            'Could not read or save local sync data. Check free space and file permissions.',
          PlatformException() =>
            'The device keychain is unavailable. Unlock it and retry.',
          TimeoutException() => 'The sync request timed out. Please try again.',
          SocketException() =>
            'Could not reach the sync server. Check the network and address.',
          _ => 'Sync failed unexpectedly. Local notes are preserved.',
        };
        if (sync) {
          offline =
              e is SocketException ||
              e is TimeoutException ||
              e is HttpException ||
              e is http.ClientException ||
              e is SyncUnavailable;
        }
        status = 'Sync did not complete.';
      } finally {
        if (sync && _cancelled) {
          status = 'Sync cancelled.';
          _remote?.resetCancellation();
        }
        if (sync) _remote?.onBytes = null;
        _syncing = false;
        _pending--;
        _notify();
      }
    });
    _actions = result;
    _notify();
    return result;
  }

  Future<void> connect(
    String url,
    String token,
    String recoveryKey, {
    bool allowHttp = false,
  }) => _action(() => _connect(url, token, recoveryKey, allowHttp: allowHttp));

  Future<void> pair(DevicePairing pairing, String recoveryKey) =>
      _action(() async {
        await _loadForAction();
        final SyncCrypto crypto;
        try {
          crypto = await SyncCrypto.create(recoveryKey, pairing.account);
        } on FormatException {
          throw const SyncFailure('Enter a valid recovery key.');
        }
        final token = await pairing.redeem(crypto.keyCheck);
        await _connect(
          pairing.server.origin,
          token,
          recoveryKey,
          expectedAccount: pairing.account,
        );
      });

  Future<void> _connect(
    String url,
    String token,
    String recoveryKey, {
    bool allowHttp = false,
    String? expectedAccount,
  }) async {
    await _loadForAction();
    final server = validateServerUrl(url, allowInsecureHttp: allowHttp);
    if (!syncHashPattern.hasMatch(token.trim())) {
      throw const SyncFailure('Enter a valid device access token.');
    }
    final session = await ServerRemote.connect(
      server,
      token.trim(),
      allowInsecureHttp: allowHttp,
    );
    if (session['version'] != 1 || session['account'] is! String) {
      throw const SyncFailure('Unknown server version.');
    }
    if (expectedAccount != null && expectedAccount != session['account']) {
      throw const SyncFailure('The pairing token belongs to another account.');
    }
    final remote = await _makeRemote(
      server.toString(),
      token.trim(),
      recoveryKey.trim(),
      session['account'] as String,
      allowHttp: allowHttp,
    );
    try {
      await remote.verifyKey();
      // One atomic keychain entry prevents partially updated token/key pairs.
      await _storage.write(
        key: 'noter.sync.credentials',
        value: jsonEncode({
          'server': server.toString(),
          'token': token.trim(),
          'key': recoveryKey.trim(),
          'account': session['account'],
        }),
      );
    } catch (_) {
      remote.close();
      rethrow;
    }
    if (_disposed) {
      remote.close();
      return;
    }
    _remote?.close();
    _remote = remote;
    serverUrl = server.toString();
    allowInsecureHttp = server.scheme == 'http' && allowHttp;
    enabled = true;
    lastSyncedAt = null;
    await _save();
    status = 'Server connected. End-to-end encryption is active.';
  }

  Future<void> disableHttp() => _action(() async {
    await _loadForAction();
    if (usesHttp) {
      enabled = false;
      automatic = false;
      _remote?.close();
      _remote = null;
      status =
          'HTTP connection disabled. Reconnect using HTTPS. Credentials remain in the keychain.';
    }
    allowInsecureHttp = false;
    await _save();
  });

  Future<String?> readDeviceName() async {
    String? name;
    await _action(() async {
      await _loadForAction();
      name = await _remote?.deviceName();
    });
    return name;
  }

  Future<void> setDeviceName(String? name) => _action(() async {
    await _loadForAction();
    final remote = _remote;
    if (remote == null) {
      throw const SyncFailure('Connect to a sync server first.');
    }
    await remote.setDeviceName(name);
    status = name == null ? 'Device name cleared.' : 'Device name saved.';
  });

  Future<void> setAutomatic(bool value) => _action(() async {
    await _loadForAction();
    automatic = value;
    await _save();
    status = value ? 'Automatic sync enabled.' : 'Automatic sync disabled.';
  });

  Future<void> setSettingsSync(bool value) => _action(() async {
    await _loadForAction();
    await _save(settingsSync: value);
    _settingsSync = value;
    status = value ? 'Settings sync enabled.' : 'Settings sync paused.';
  });

  Future<void> setPdfPageSync(bool value) => _action(() async {
    await _loadForAction();
    await _save(pdfPageSync: value);
    _pdfPageSync = value;
    status = value ? 'PDF page sync enabled.' : 'PDF page sync paused.';
  });

  Future<void> synchronize({String? noteId, bool onlyIfChanged = false}) =>
      _action(() async {
        await _loadForAction();
        _checkCancelled();
        if (!enabled || _remote == null) {
          throw const SyncFailure('Please connect the server first.');
        }
        final revision = _revision;
        final deferred = <String>{};
        bool defer(String id) {
          if (!(isOpen?.call(id) ?? false)) return false;
          deferred.add(id);
          return true;
        }

        final sessionRemote = SyncSessionRemote(_remote!);
        final report = await NotebookSync(
          repository,
          sessionRemote,
          includeSettingsConflicts: settingsSync,
          defer: defer,
          onFile: (i, n) {
            currentFile = i;
            totalFiles = n;
          },
          onProgress: _progress,
        ).run(noteId: noteId, onlyIfChanged: onlyIfChanged);
        _checkCancelled();
        if (noteId == null) {
          final extras = await LibraryExtrasSync(
            repository,
            sessionRemote,
            syncSettings: settingsSync,
            syncPdfPages: pdfPageSync,
            onProgress: _progress,
          ).run();
          report.uploaded += extras.uploaded;
          report.downloaded += extras.downloaded;
          report.deleted += extras.deleted;
          report.conflicts += extras.conflicts;
        }
        _checkCancelled();
        lastSyncedAt = DateTime.now();
        _pendingNotes.removeWhere(
          (id, v) =>
              v <= revision &&
              (noteId == null || id == noteId) &&
              !deferred.contains(id),
        );
        offline = false;
        status = 'Synced: $report';
      }, sync: true);

  Future<void> synchronizePreferences() => _action(() async {
    await _loadForAction();
    _checkCancelled();
    if (!enabled || _remote == null) return;
    final report = await LibraryExtrasSync(
      repository,
      SyncSessionRemote(_remote!),
      cachedAccountId: _remote!.cacheIdentity,
      syncSettings: settingsSync,
      syncPdfPages: pdfPageSync,
      onProgress: _progress,
    ).run(onlyIfChanged: true);
    if (report.skipped) return;
    _checkCancelled();
    lastSyncedAt = DateTime.now();
    status = settingsSync
        ? 'Quick to-dos, templates and preferences synced: $report'
        : pdfPageSync
        ? 'Quick to-dos, templates, library organization and PDF pages synced: $report'
        : 'Quick to-dos, templates and library organization synced: $report';
  }, sync: true);

  Future<void> disconnect() => _action(() async {
    await _loadForAction();
    enabled = false;
    automatic = false;
    allowInsecureHttp = false;
    await _save();
    await _storage.delete(key: 'noter.sync.credentials');
    _remote?.close();
    _remote = null;
    _pendingNotes.clear();
    offline = false;
    lastSyncedAt = null;
    status =
        'Disconnected. Notes are preserved; server access has not been revoked.';
    try {
      final cache = Directory('${repository.directory.path}/.sync-cache');
      if (await cache.exists()) await cache.delete(recursive: true);
      await LibraryExtrasSync.clearStagingHistory(repository.directory);
    } on FileSystemException {
      throw const SyncFailure(
        'Disconnected, but the local sync cache could not be cleared.',
      );
    }
  });

  Future<LiveCredentials?> liveCredentials() async {
    await load();
    final remote = _remote;
    return !enabled || remote == null
        ? null
        : (server: remote.server, token: remote.token, crypto: remote.crypto);
  }

  Future<String?> recoveryKey() async {
    final value = await _storage.read(key: 'noter.sync.credentials');
    return value == null
        ? null
        : (jsonDecode(value) as Map<String, dynamic>)['key'] as String?;
  }

  @override
  void dispose() {
    _disposed = true;
    if (canCancel) cancelSync();
    _remote?.close();
    super.dispose();
  }
}
