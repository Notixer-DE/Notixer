import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../sync/sync_crypto.dart';

const liveFrameLimit = 2 * 1024 * 1024;
const liveRecoveryRecipients = 32;
const _encryptionOverhead = 28;
const _targetHeader = 1 + 16 * liveRecoveryRecipients;
const _snapshotChunkSize = 1024 * 1024;
const _snapshotCompressedLimit = 32 * _snapshotChunkSize;
const _snapshotPlainLimit = 160 * _snapshotChunkSize;
final liveTokenPattern = RegExp(r'^[a-f0-9]{64}$');

class LiveChannel {
  LiveChannel(this.server, this.id, this.crypto);

  final Uri server;
  final String id;
  final SyncCrypto crypto;

  Future<WebSocketChannel> join(
    String role,
    String token, {
    bool relayRouting = false,
  }) async {
    final address = server.replace(
      scheme: server.scheme == 'https' ? 'wss' : 'ws',
      path: '/api/v1/live/$id',
    );
    final client = HttpClient();
    final WebSocket connection;
    try {
      connection = await WebSocket.connect(
        address.toString(),
        customClient: client,
      ).timeout(const Duration(seconds: 8));
    } finally {
      client.close(force: true);
    }
    final socket = IOWebSocketChannel(connection);
    try {
      await socket.ready;
      socket.sink.add(
        jsonEncode({
          'role': role,
          'token': token,
          if (relayRouting) 'targeted_recovery': true,
        }),
      );
      return socket;
    } catch (_) {
      unawaited(socket.sink.close());
      rethrow;
    }
  }

  Future<Uint8List> encode(
    Map<String, Object> event,
    int sequence, {
    bool relayRouting = false,
  }) async {
    final data = utf8.encode(jsonEncode({...event, 'v': 1, 'seq': sequence}));
    if (data.length + _encryptionOverhead + (relayRouting ? _targetHeader : 0) >
        liveFrameLimit) {
      throw const FormatException('This canvas is too large to share live.');
    }
    return crypto.encrypt(data, 'live-canvas');
  }

  Stream<Uint8List> encodeSnapshot(
    Map<String, Object> snapshot,
    int firstSequence, {
    bool relayRouting = false,
    bool direct = false,
  }) async* {
    final (data, compressed) = await Isolate.run(() {
      final encoded = utf8.encode(
        jsonEncode({...snapshot, 'v': 1, 'seq': firstSequence}),
      );
      if (encoded.length +
              _encryptionOverhead +
              (relayRouting ? _targetHeader : 0) <=
          liveFrameLimit) {
        return (encoded, false);
      }
      if (encoded.length > _snapshotPlainLimit) {
        throw const FormatException(
          'The drawing exceeds the Live Canvas limit.',
        );
      }
      final compressed = gzip.encode(encoded);
      if (compressed.length > _snapshotCompressedLimit) {
        throw const FormatException(
          'The drawing exceeds the Live Canvas transfer limit.',
        );
      }
      return (compressed, true);
    });
    if (!compressed) {
      yield await crypto.encrypt(data, 'live-canvas');
      return;
    }
    final parts = (data.length + _snapshotChunkSize - 1) ~/ _snapshotChunkSize;
    for (var part = 0; part < parts; part++) {
      final start = part * _snapshotChunkSize;
      yield await encode(
        {
          'type': 'snapshot-part',
          'part': part,
          'parts': parts,
          if (direct) 'revision': firstSequence,
          'data': base64Encode(
            data.sublist(
              start,
              math.min(start + _snapshotChunkSize, data.length),
            ),
          ),
        },
        firstSequence + part,
        relayRouting: relayRouting,
      );
    }
  }

  static Uint8List routedFrame(
    Uint8List frame, {
    List<String> recipients = const [],
  }) {
    assert(recipients.length <= liveRecoveryRecipients);
    final offset = 1 + 16 * recipients.length;
    final routed = Uint8List(frame.length + offset);
    routed[0] = recipients.length;
    for (final (index, recipient) in recipients.indexed) {
      for (var byte = 0; byte < 16; byte++) {
        routed[1 + 16 * index + byte] = int.parse(
          recipient.substring(byte * 2, byte * 2 + 2),
          radix: 16,
        );
      }
    }
    return routed..setRange(offset, routed.length, frame);
  }

  Future<Map<String, dynamic>> decode(Object message) async {
    if (message is! List<int> || message.length > liveFrameLimit) {
      throw const FormatException('Invalid Live Canvas frame.');
    }
    final plain = await crypto.decrypt(message, 'live-canvas');
    final event = jsonDecode(utf8.decode(plain));
    if (event is! Map<String, dynamic> ||
        event['v'] != 1 ||
        event['seq'] is! int ||
        (event['seq'] as int) < 1) {
      throw const FormatException('Invalid Live Canvas event.');
    }
    return event;
  }
}

class LiveSnapshotAssembly {
  final _data = BytesBuilder(copy: false);
  int _part = 0, _parts = 0, _firstSequence = 0;
  int? _revision;

  void reset() {
    _data.clear();
    _part = 0;
    _parts = 0;
    _firstSequence = 0;
    _revision = null;
  }

  Future<Map<String, dynamic>?> accept(Map<String, dynamic> event) async {
    final part = event['part'], parts = event['parts'], data = event['data'];
    final revision = event['revision'] as int?;
    final sequence = event['seq'] as int;
    if (part is! int ||
        parts is! int ||
        data is! String ||
        parts < 1 ||
        parts > _snapshotCompressedLimit ~/ _snapshotChunkSize ||
        part < 0 ||
        part >= parts ||
        data.length > (_snapshotChunkSize + 2) ~/ 3 * 4) {
      throw const FormatException('Invalid Live Canvas snapshot part.');
    }
    if (part == 0) {
      reset();
      _parts = parts;
      _firstSequence = sequence;
      _revision = revision;
    }
    if (_parts == 0) return null;
    if (parts != _parts ||
        part != _part ||
        sequence != _firstSequence + part ||
        _revision != revision ||
        (revision != null && revision != _firstSequence)) {
      throw const FormatException('Incomplete Live Canvas snapshot.');
    }
    final bytes = base64Decode(data);
    if (bytes.isEmpty ||
        bytes.length > _snapshotChunkSize ||
        (part < parts - 1 && bytes.length != _snapshotChunkSize)) {
      throw const FormatException('Invalid Live Canvas snapshot part size.');
    }
    _data.add(bytes);
    if (++_part != parts) return null;
    final payload = _data.takeBytes();
    final firstSequence = _firstSequence;
    reset();
    return Isolate.run(() {
      final sink = _SnapshotSink();
      gzip.decoder.startChunkedConversion(sink)
        ..add(payload)
        ..close();
      final snapshot = jsonDecode(utf8.decode(sink.data.takeBytes()));
      if (snapshot is! Map<String, dynamic> ||
          snapshot['type'] != 'snapshot' ||
          snapshot['v'] != 1 ||
          snapshot['seq'] != firstSequence) {
        throw const FormatException('Invalid Live Canvas snapshot.');
      }
      return {...snapshot, 'seq': revision ?? sequence};
    });
  }
}

class _SnapshotSink implements Sink<List<int>> {
  final data = BytesBuilder(copy: false);

  @override
  void add(List<int> bytes) {
    if (data.length + bytes.length > _snapshotPlainLimit) {
      throw const FormatException(
        'Live Canvas snapshot exceeds the size limit.',
      );
    }
    data.add(bytes);
  }

  @override
  void close() {}
}
