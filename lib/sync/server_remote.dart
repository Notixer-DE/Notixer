import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';
import 'disk_sync_files.dart';
import 'sync_storage.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'sync_crypto.dart';
import 'sync_revision.dart';

const syncBlockBytes = 4 * 1024 * 1024;

Future<String> _hashBlock(Uint8List bytes) async {
  if (bytes.length < 64 * 1024) return sha256.convert(bytes).toString();
  final block = TransferableTypedData.fromList([bytes]);
  return Isolate.run(
    () => sha256.convert(block.materialize().asUint8List()).toString(),
  );
}

bool isLoopbackServer(Uri uri) =>
    ['localhost', '127.0.0.1', '::1', '[::1]'].contains(uri.host.toLowerCase());

Uri validateServerUrl(String value, {bool allowInsecureHttp = false}) {
  final uri = Uri.tryParse(value.trim());
  if (uri == null ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      (uri.path.isNotEmpty && uri.path != '/') ||
      (uri.scheme != 'https' &&
          !(uri.scheme == 'http' &&
              (isLoopbackServer(uri) || allowInsecureHttp)))) {
    throw const SyncFailure(
      'Enter a server address without a path. Use HTTPS or explicitly allow HTTP.',
    );
  }
  return uri.replace(path: '');
}

class ServerRemote implements RevisionRemote {
  ServerRemote({
    required Uri server,
    required this.token,
    required this.crypto,
    Directory? cache,
    SyncFiles? cacheFiles,
    http.Client? client,
    bool allowInsecureHttp = false,
  }) : server = validateServerUrl(
         server.toString(),
         allowInsecureHttp: allowInsecureHttp,
       ),
       _client = client ?? http.Client(),
       _cache = cacheFiles ?? DiskSyncFiles(cache!);
  final Uri server;
  final String token;
  final SyncCrypto crypto;
  final SyncFiles _cache;
  final http.Client _client;
  late final _transport = _ServerHttp(server, token, _client);
  final _envelopes = <String, Map<String, dynamic>>{};

  final _history = <String, SyncRevision>{};
  int? _historyCursor;
  Future<void> _transfers = Future<void>.value();
  bool _cacheNeedsPruning = true;

  void close() => _client.close();

  // The controller serializes syncs. Keep cancellation active until all
  // parallel block transfers have unwound, then allow the next sync.
  set onBytes(void Function(int)? callback) => _transport.onBytes = callback;
  void cancelSync() => _transport.cancel();
  void resetCancellation() => _transport.cancelled = false;

  Future<T> _serialize<T>(Future<T> Function() operation) {
    final result = _transfers.then((_) => operation());
    _transfers = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return result;
  }

  Future<T> _transfer<T>(Future<T> Function() operation) =>
      _serialize(() async {
        try {
          return await operation();
        } finally {
          final cache = _cache;
          if (_cacheNeedsPruning && cache is DiskSyncFiles) {
            try {
              await cache.prune('blocks/', maxSyncBytes + 64 * 28, 256);
              await cache.prune('chunks/', 256 * 1024, 2048);
              await cache.prune('downloaded/', 0, 0);
              _cacheNeedsPruning = false;
            } on FileSystemException {
              // Cache eviction can be retried after the next transfer.
            }
          }
        }
      });

  static Future<Map<String, dynamic>> connect(
    Uri server,
    String token, {
    http.Client? client,
    bool allowInsecureHttp = false,
  }) async {
    final normalized = validateServerUrl(
      server.toString(),
      allowInsecureHttp: allowInsecureHttp,
    );
    final transport = _ServerHttp(normalized, token, client ?? http.Client());
    try {
      return jsonDecode(utf8.decode(await transport.request('GET', '/session')))
          as Map<String, dynamic>;
    } finally {
      if (client == null) transport.client.close();
    }
  }

  Future<Uint8List> _request(
    String method,
    String path, {
    List<int>? bytes,
    Map<String, dynamic>? json,
    int limit = 16 * 1024 * 1024,
  }) =>
      _transport.request(method, path, bytes: bytes, json: json, limit: limit);

  Future<void> verifyKey() async {
    await _request('PUT', '/key-check', json: {'value': crypto.keyCheck});
  }

  Future<String?> deviceName() async =>
      (await _verifiedSession())['device_name'] as String?;

  Future<void> setDeviceName(String? name) async {
    await _request('PUT', '/device/name', json: {'name': name});
  }

  Future<Map<String, dynamic>> _verifiedSession() async {
    final session =
        jsonDecode(utf8.decode(await _request('GET', '/session')))
            as Map<String, dynamic>;
    if (session['account'] != crypto.account ||
        session['key_check'] != crypto.keyCheck) {
      throw const SyncFailure(
        'The server account or encryption key does not match.',
      );
    }
    return session;
  }

  @override
  Future<String> accountId() async {
    await _verifiedSession();
    return cacheIdentity;
  }

  String get cacheIdentity => '$server:${crypto.account}:${crypto.keyCheck}';

  Future<SyncRevision> _inspect(Map<String, dynamic> envelope) async {
    final id = envelope['id'] as String;
    if (!syncHashPattern.hasMatch(id)) {
      throw const FormatException('Invalid identifier.');
    }
    final decoded =
        jsonDecode(
              utf8.decode(
                await crypto.decrypt(
                  base64Decode(envelope['manifest'] as String),
                  'revision:$id',
                ),
              ),
            )
            as Map<String, dynamic>;
    final revision = SyncRevision.parse(
      decoded['revision'] as Map<String, dynamic>,
    );
    final parents = revision.parents.map(crypto.wireRevision).toList();
    if (crypto.wireRevision(revision.revision) != id ||
        jsonEncode(parents) != jsonEncode(envelope['parents']) ||
        jsonEncode(decoded['blobs']) != jsonEncode(envelope['blobs'])) {
      throw const SyncFailure(
        'The revision has changed. Local data is preserved.',
      );
    }
    final blobs = (envelope['blobs'] as List).cast<String>();
    if (blobs.length > 64 ||
        blobs.any((b) => !syncHashPattern.hasMatch(b)) ||
        (revision.deleted && blobs.isNotEmpty)) {
      throw const FormatException('Invalid block list.');
    }
    _envelopes[revision.revision] = envelope;
    return revision;
  }

  Future<({int after, int? previousCursor})> _loadHistory() async {
    final keys = (await _cache.list(
      'history/',
    )).where((key) => key.endsWith('.json')).toSet();
    final cursorBytes = await _cache.read('cursor', maxBytes: 32);
    final cursor = cursorBytes == null
        ? (keys.isEmpty ? 0 : null)
        : int.tryParse(utf8.decode(cursorBytes, allowMalformed: true));
    if (cursor != null &&
        cursor == _historyCursor &&
        keys.length == _history.length &&
        keys.containsAll(_history.keys)) {
      return (after: cursor, previousCursor: null);
    }
    _historyCursor = null;
    _history.clear();
    _envelopes.clear();
    try {
      if (cursor == null || cursor < 0 || cursor > keys.length) {
        throw const FormatException('Incomplete local sync journal.');
      }
      for (final key in keys) {
        final data = await _cache.read(key);
        if (data == null) {
          throw const FormatException('Missing local revision.');
        }
        final envelope = jsonDecode(utf8.decode(data)) as Map<String, dynamic>;
        if (key != 'history/${envelope['id']}.json') {
          throw const FormatException('Unexpected local revision.');
        }
        _history[key] = await _inspect(envelope);
      }
      return (after: cursor, previousCursor: null);
    } catch (error) {
      if (error is FileSystemException ||
          (error is! Exception && error is! TypeError)) {
        rethrow;
      }
      // Only the server's copy of the journal is authoritative. Clear the
      // cached envelopes, preserving the old cursor as a lower bound until
      // the server has provided a complete replacement.
      for (final key in keys) {
        await _cache.delete(key);
      }
      _history.clear();
      _envelopes.clear();
      return (after: 0, previousCursor: cursor);
    }
  }

  @override
  Future<List<SyncRevision>> list() => _serialize(_list);

  Future<List<SyncRevision>> _list() async {
    final history = await _loadHistory();
    var cursor = history.after;
    _historyCursor = null;
    while (true) {
      final page =
          jsonDecode(
                utf8.decode(await _request('GET', '/changes?after=$cursor')),
              )
              as Map<String, dynamic>;
      final items = page['items'] as List;
      final next = page['cursor'] as int;
      if (next != cursor + items.length) {
        throw const SyncFailure('Invalid sync cursor.');
      }
      for (final raw in items) {
        final envelope = raw as Map<String, dynamic>;
        final revision = await _inspect(envelope);
        // Persist before advancing the cursor; crashes may replay, never skip.
        final key = 'history/${envelope['id']}.json';
        await _cache.write(
          key,
          Uint8List.fromList(utf8.encode(jsonEncode(envelope))),
        );
        _history[key] = revision;
      }
      if (items.isEmpty) break;
      cursor = next;
      if (history.previousCursor == null) {
        await _cache.write(
          'cursor',
          Uint8List.fromList(ascii.encode('$cursor')),
        );
      }
    }
    final previousCursor = history.previousCursor;
    if (previousCursor != null) {
      if (cursor < previousCursor) {
        throw const SyncFailure(
          'The server journal is shorter than the last successful sync.',
        );
      }
      await _cache.write('cursor', Uint8List.fromList(ascii.encode('$cursor')));
    }
    _historyCursor = cursor;
    return _history.values.toList();
  }

  @override
  Future<void> upload(SyncRevision revision, Uint8List bytes) =>
      _transfer(() => _upload(revision, bytes));

  Future<void> _upload(SyncRevision revision, Uint8List bytes) async {
    if (bytes.length > maxSyncBytes || (revision.deleted && bytes.isNotEmpty)) {
      throw const SyncFailure('The note exceeds the sync limit.');
    }
    final blobs = <String>[];
    final locations = <String, String>{};
    for (var offset = 0; offset < bytes.length; offset += syncBlockBytes) {
      final end = (offset + syncBlockBytes).clamp(0, bytes.length);
      final plain = Uint8List.sublistView(bytes, offset, end);
      // Local keyed lookup reuses the exact random-nonce ciphertext on retry.
      // Neither this lookup nor the plaintext hash is sent to the server.
      final lookup = crypto.identify('chunk:${await _hashBlock(plain)}');
      final location = 'chunks/$lookup';
      final cached = await _cache.read(location, maxBytes: syncBlockBytes + 28);
      Uint8List? encrypted;
      String? reference;
      if (cached != null) {
        try {
          if (cached.length == 64) {
            final id = utf8.decode(cached, allowMalformed: true);
            if (syncHashPattern.hasMatch(id)) reference = id;
          }
          final candidate = reference == null
              ? cached // Older clients stored ciphertext directly.
              : await _cache.read(
                  'blocks/$reference',
                  maxBytes: syncBlockBytes + 28,
                );
          if (candidate != null &&
              (reference == null || await _hashBlock(candidate) == reference)) {
            final restored = await crypto.decrypt(candidate, 'chunk');
            if (crypto.identify('chunk:${await _hashBlock(restored)}') ==
                lookup) {
              encrypted = candidate;
            }
          }
        } on Exception {
          // A damaged local cache is disposable.
        }
      }
      final block = encrypted ?? await crypto.encrypt(plain, 'chunk');
      final id = encrypted == null || reference == null
          ? await _hashBlock(block)
          : reference;
      final blockKey = 'blocks/$id';
      if (encrypted == null || reference == null) {
        _cacheNeedsPruning = true;
        await _cache.write(blockKey, block);
        await _cache.write(location, Uint8List.fromList(ascii.encode(id)));
      }
      blobs.add(id);
      locations[id] = blockKey;
    }
    final missing =
        (jsonDecode(
                  utf8.decode(
                    await _request(
                      'POST',
                      '/blobs/missing',
                      json: {'ids': blobs},
                    ),
                  ),
                )
                as Map<String, dynamic>)['missing']
            as List;
    final missingIds = missing.cast<String>().toSet().toList();
    for (var offset = 0; offset < missingIds.length; offset += 4) {
      await Future.wait(
        missingIds.skip(offset).take(4).map((id) async {
          final location = locations[id];
          final data = location == null ? null : await _cache.read(location);
          if (data == null) {
            throw const SyncFailure('The server requested an unknown block.');
          }
          await _request('PUT', '/blobs/$id', bytes: data);
        }),
      );
    }
    final id = crypto.wireRevision(revision.revision);
    final manifest = await crypto.encrypt(
      utf8.encode(jsonEncode({'revision': revision.metadata, 'blobs': blobs})),
      'revision:$id',
    );
    final canonical =
        jsonDecode(
              utf8.decode(
                await _request(
                  'POST',
                  '/commits',
                  json: {
                    'id': id,
                    'parents': revision.parents
                        .map(crypto.wireRevision)
                        .toList(),
                    'blobs': blobs,
                    'manifest': base64Encode(manifest),
                  },
                ),
              ),
            )
            as Map<String, dynamic>;
    final accepted = await _inspect(canonical);
    if (accepted.revision != revision.revision) {
      throw const SyncFailure('The server confirmed a different revision.');
    }
  }

  @override
  Future<Uint8List> download(SyncRevision revision) =>
      _transfer(() => _download(revision));

  Future<Uint8List> _download(SyncRevision revision) async {
    final envelope = _envelopes[revision.revision];
    if (envelope == null) {
      throw const SyncFailure('Revision missing from the local journal.');
    }
    final output = BytesBuilder(copy: false);
    final ids = (envelope['blobs'] as List).cast<String>();
    final chunkWrites = <String, Future<void>>{};
    Future<Uint8List> block(String id) async {
      final location = 'blocks/$id';
      Uint8List? encrypted;
      var reused = false;
      final cached = await _cache.read(location, maxBytes: syncBlockBytes + 28);
      if (cached != null && await _hashBlock(cached) == id) {
        encrypted = cached;
        reused = true;
      }
      if (encrypted == null) {
        final legacy = await _cache.read(
          'downloaded/$id',
          maxBytes: syncBlockBytes + 28,
        );
        if (legacy != null && await _hashBlock(legacy) == id) {
          encrypted = legacy;
        }
      }
      if (encrypted == null) {
        encrypted = await _request(
          'GET',
          '/blobs/$id',
          limit: syncBlockBytes + 28,
        );
        if (await _hashBlock(encrypted) != id) {
          throw const SyncFailure('An encrypted block is corrupted.');
        }
      }
      final plain = await crypto.decrypt(encrypted, 'chunk');
      if (!reused) {
        _cacheNeedsPruning = true;
        await _cache.write(location, encrypted);
      }
      final lookup = crypto.identify('chunk:${await _hashBlock(plain)}');
      await chunkWrites.putIfAbsent(lookup, () async {
        final chunkKey = 'chunks/$lookup';
        final pointer = Uint8List.fromList(ascii.encode(id));
        final existing = await _cache.read(chunkKey, maxBytes: 64);
        if (existing == null ||
            ascii.decode(existing, allowInvalid: true) != id) {
          _cacheNeedsPruning = true;
          await _cache.write(chunkKey, pointer);
        }
      });
      return plain;
    }

    // Four blocks bound temporary transfer/decryption memory, while results
    // are appended in manifest order. Duplicate blocks share one fetch.
    for (var offset = 0; offset < ids.length; offset += 4) {
      final pending = <String, Future<Uint8List>>{};
      final batch = await Future.wait(
        ids
            .skip(offset)
            .take(4)
            .map((id) => pending.putIfAbsent(id, () => block(id))),
      );
      for (final plain in batch) {
        if (output.length + plain.length > maxSyncBytes) {
          throw const SyncFailure('The note exceeds the sync limit.');
        }
        output.add(plain);
      }
    }
    return output.takeBytes();
  }
}

/// Authentication/transport is independent of the vault key. The initial
/// session probe discovers the account before account-scoped keys are derived.
class _ServerHttp {
  _ServerHttp(this.server, this.token, this.client);
  final Uri server;
  final String token;
  final http.Client client;
  void Function(int)? onBytes;
  bool cancelled = false;
  final _pending = <Completer<void>>{};

  void cancel() {
    cancelled = true;
    for (final signal in _pending) {
      if (!signal.isCompleted) signal.complete();
    }
  }

  Future<T> _interruptible<T>(
    Future<T> Function(Future<void>) operation,
  ) async {
    if (cancelled) throw const SyncFailure('Sync cancelled.');
    final signal = Completer<void>();
    _pending.add(signal);
    try {
      // Abort the socket as well as releasing callers during DNS resolution
      // or retry backoff. Only network work may race this signal.
      return await Future.any<T>([
        operation(signal.future),
        signal.future.then<T>(
          (_) => throw const SyncFailure('Sync cancelled.'),
        ),
      ]);
    } on TimeoutException {
      if (!signal.isCompleted) signal.complete();
      rethrow;
    } finally {
      _pending.remove(signal);
    }
  }

  Future<Uint8List> request(
    String method,
    String path, {
    List<int>? bytes,
    Map<String, dynamic>? json,
    int limit = 16 * 1024 * 1024,
  }) async {
    for (var attempt = 0; ; attempt++) {
      try {
        final (status, body) = await _interruptible(
          (abort) => _send(
            abort,
            method,
            path,
            bytes: bytes,
            json: json,
            limit: limit,
          ),
        );
        final retryable =
            status == 429 ||
            status == 503 ||
            (method == 'PUT' && path.startsWith('/blobs/') && status == 500);
        if (!retryable || attempt >= 3) {
          if (status >= 200 && status < 300) return body;
          throw SyncFailure(switch (status) {
            401 ||
            403 => 'Device access is invalid or revoked. Please reconnect.',
            409 =>
              'The key or sync state does not match the server. Do not reset automatically.',
            502 || 503 || 504 =>
              'The sync server is unavailable ($status). Check that the server and its database are running.',
            507 => 'Storage or revision quota exceeded.',
            _ => 'Server request failed ($status). Please try again later.',
          });
        }
      } on TimeoutException {
        if (attempt >= 3) {
          throw const SyncUnavailable(
            'The sync server timed out. Check the connection and retry.',
          );
        }
      } on SocketException {
        if (attempt >= 3) {
          throw const SyncUnavailable(
            'Could not reach the sync server. Check the network and address.',
          );
        }
      }
      // This transport uses reads, immutable blob writes and commits identified
      // by revision ID. Replaying them after a connection drop is safe.
      await _interruptible(
        (_) => Future<void>.delayed(
          Duration(milliseconds: 500 * (1 << attempt) + Random().nextInt(500)),
        ),
      );
    }
  }

  Future<(int, Uint8List)> _send(
    Future<void> abort,
    String method,
    String path, {
    List<int>? bytes,
    Map<String, dynamic>? json,
    required int limit,
  }) async {
    final request =
        http.AbortableRequest(
            method,
            server.resolve('/api/v1$path'),
            abortTrigger: abort,
          )
          ..followRedirects = false
          ..headers['authorization'] = 'Bearer $token';
    if (json != null) {
      request.headers['content-type'] = 'application/json';
      request.body = jsonEncode(json);
    } else if (bytes != null) {
      request.headers['content-type'] = 'application/octet-stream';
      request.bodyBytes = bytes;
    }
    onBytes?.call(request.bodyBytes.length);
    final response = await client
        .send(request)
        .timeout(const Duration(seconds: 30));
    final output = BytesBuilder(copy: false);
    await for (final chunk in response.stream.timeout(
      const Duration(seconds: 60),
    )) {
      if (output.length + chunk.length > limit) {
        throw const SyncFailure('The server response exceeds the size limit.');
      }
      onBytes?.call(chunk.length);
      output.add(chunk);
    }
    return (response.statusCode, output.takeBytes());
  }
}
