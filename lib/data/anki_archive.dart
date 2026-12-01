import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';

typedef AnkiMediaEntry = ({String name, int? size, Uint8List? sha1Hash});

/// A bounded reader for the Anki interchange container. Filenames in the ZIP
/// or the media index are never used as filesystem paths.
class AnkiArchive {
  AnkiArchive._(this._entries, this._collection, this._compressed);

  static const maxBytes = 128 * 1024 * 1024;
  static const maxDatabaseBytes = 64 * 1024 * 1024;
  static const maxMediaBytes = 32 * 1024 * 1024;
  static const _manifestBytes = 4 * 1024 * 1024;
  static const _collections = [
    'collection.anki2',
    'collection.anki21',
    'collection.anki21b',
  ];
  static final _numbered = RegExp(r'^\d{1,6}$');

  final Map<String, ZipFile> _entries;
  final String _collection;
  final bool _compressed;

  factory AnkiArchive.open(Uint8List bytes) {
    if (bytes.length > maxBytes ||
        bytes.length < 22 ||
        ByteData.sublistView(bytes).getUint32(0, Endian.little) !=
            ZipFile.zipSignature) {
      throw const FormatException('Choose an Anki package of at most 128 MB.');
    }
    final directory = ZipDirectory();
    final entries = <String, ZipFile>{};
    final input = InputMemoryStream(bytes, byteOrder: ByteOrder.littleEndian);
    for (final header in directory.headers(input, verify: true)) {
      final name = header.filename;
      final kind = (header.externalFileAttributes >> 16) & 0xF000;
      if (entries.length >= 10004 ||
          entries.containsKey(name) ||
          (kind != 0 && kind != 0x8000) ||
          (!_collections.contains(name) &&
              name != 'media' &&
              name != 'meta' &&
              !_numbered.hasMatch(name))) {
        throw const FormatException(
          'Unexpected or duplicate entry in the Anki package.',
        );
      }
      final file = header.file;
      if (file == null ||
          file.filename != name ||
          file.flags & 1 != 0 ||
          file.uncompressedSize < 0 ||
          file.uncompressedSize > maxDatabaseBytes ||
          (file.compressionMethod != CompressionType.none &&
              file.compressionMethod != CompressionType.deflate)) {
        throw const FormatException(
          'Unsupported ZIP entry in the Anki package.',
        );
      }
      file
        ..verify = true
        ..throwOnError = true;
      entries[name] = file;
    }
    final versionData = entries['meta'];
    final int? version;
    if (versionData == null) {
      version = null;
    } else {
      final values = _protobuf(
        _inflate(versionData, 1024),
      ).where((field) => field.$1 == 1).map((field) => field.$2).toList();
      if (values.length != 1 || values.single is! int) {
        throw const FormatException('Invalid Anki package metadata.');
      }
      version = values.single as int;
    }
    final collection = switch (version) {
      1 => _collections[0],
      2 => _collections[1],
      3 => _collections[2],
      null =>
        entries.containsKey(_collections[1])
            ? _collections[1]
            : _collections[0],
      _ => throw const FormatException(
        'This Anki package version is unsupported.',
      ),
    };
    if (!entries.containsKey(collection)) {
      throw const FormatException(
        'The package is missing its Anki collection.',
      );
    }
    return AnkiArchive._(entries, collection, version == 3);
  }

  static Uint8List _inflate(ZipFile file, int maximum) {
    if (file.uncompressedSize > maximum) {
      throw const FormatException(
        'An Anki package entry exceeds the size limit.',
      );
    }
    final output = OutputMemoryStream();
    file.decompress(output);
    return output.getBytes();
  }

  Uint8List _read(ZipFile entry, int limit) {
    final bytes = _inflate(entry, limit);
    if (!_compressed) return bytes;
    return ZstdDecoder(
      maxWindowSize: maxDatabaseBytes,
    ).decodeBytes(bytes, verify: true, maxOutputSize: limit);
  }

  Uint8List database() {
    final bytes = _read(_entries[_collection]!, maxDatabaseBytes);
    const signature = 'SQLite format 3\u0000';
    if (bytes.length < 100 ||
        ascii.decode(
              bytes.take(signature.length).toList(),
              allowInvalid: true,
            ) !=
            signature) {
      throw const FormatException(
        'The collection is not a valid Anki database.',
      );
    }
    return bytes;
  }

  Map<String, AnkiMediaEntry> mediaIndex() {
    final file = _entries['media'];
    if (file == null) return const {};
    final bytes = _read(file, _manifestBytes);
    final index = <String, AnkiMediaEntry>{};
    void add(String key, String name, int? size, Uint8List? hash) {
      if (!_numbered.hasMatch(key) ||
          name.isEmpty ||
          name.length > 255 ||
          name == '.' ||
          name == '..' ||
          RegExp(r'[/\\\x00-\x1f]').hasMatch(name) ||
          index.containsKey(key)) {
        throw const FormatException('Invalid Anki media index.');
      }
      index[key] = (name: name, size: size, sha1Hash: hash);
    }

    if (_compressed) {
      var indexNumber = 0;
      for (final (tag, entry) in _protobuf(bytes)) {
        if (tag != 1 || entry is! Uint8List) continue;
        if (indexNumber >= 10000) {
          throw const FormatException(
            'The package contains too many media files.',
          );
        }
        final fields = Map.fromEntries(
          _protobuf(entry).map((field) => MapEntry(field.$1, field.$2)),
        );
        final name = fields[1], size = fields[2], hash = fields[3];
        if (name is! Uint8List ||
            size is! int ||
            hash is! Uint8List ||
            hash.length != 20) {
          throw const FormatException('Invalid modern Anki media entry.');
        }
        add('${indexNumber++}', utf8.decode(name), size, hash);
      }
    } else {
      final manifest = jsonDecode(utf8.decode(bytes));
      if (manifest is! Map<String, dynamic> || manifest.length > 10000) {
        throw const FormatException('Invalid Anki media index.');
      }
      for (final entry in manifest.entries) {
        final name = entry.value;
        if (name is! String) {
          throw const FormatException('Invalid Anki media name.');
        }
        add(entry.key, name, null, null);
      }
    }
    return index;
  }

  Uint8List? media(
    String key,
    AnkiMediaEntry metadata, {
    required int remaining,
  }) {
    final file = _entries[key];
    if (file == null) return null;
    final limit = remaining.clamp(0, maxMediaBytes);
    if (limit == 0 || (metadata.size ?? 0) > limit) {
      throw const FormatException(
        'The packaged media exceeds the available size limit.',
      );
    }
    final bytes = _read(file, limit);
    if (metadata.size case final size? when bytes.length != size) {
      throw const FormatException('Invalid packaged media length.');
    }
    if (metadata.sha1Hash case final hash?
        when sha1.convert(bytes).toString() != Digest(hash).toString()) {
      throw const FormatException('An Anki media checksum does not match.');
    }
    return bytes;
  }
}

/// The Anki package metadata and modern media index use varints and bytes.
/// Fixed-width unknown values are skipped for forward compatibility.
Iterable<(int, Object)> _protobuf(Uint8List bytes) sync* {
  var at = 0;
  int varint() {
    var result = 0;
    for (var shift = 0; shift < 63 && at < bytes.length; shift += 7) {
      final byte = bytes[at++];
      result |= (byte & 0x7f) << shift;
      if (byte < 128) return result;
    }
    throw const FormatException('Invalid Anki package metadata.');
  }

  Uint8List read(int length) {
    if (length < 0 || length > bytes.length - at) {
      throw const FormatException('Anki package metadata is truncated.');
    }
    final start = at;
    at += length;
    return Uint8List.sublistView(bytes, start, at);
  }

  while (at < bytes.length) {
    final tag = varint();
    if (tag >> 3 == 0) {
      throw const FormatException('Invalid Anki metadata field.');
    }
    final value = switch (tag & 7) {
      0 => varint(),
      1 => read(8),
      2 => read(varint()),
      5 => read(4),
      _ => throw const FormatException('Unsupported Anki package metadata.'),
    };
    yield (tag >> 3, value);
  }
}
