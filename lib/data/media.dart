import 'dart:typed_data';

/// Portable formats stored as ordinary library documents, including in sync and
/// recovery archives. Playback availability depends on the device's codecs.
class MediaFormat {
  const MediaFormat(this.extension, this.kind, this.mime);
  final String extension, kind, mime;
  String get kindLabel => '${kind[0].toUpperCase()}${kind.substring(1)}';

  static const maxBytes = 128 * 1024 * 1024;
  static const formats = [
    MediaFormat('jpg', 'image', 'image/jpeg'),
    MediaFormat('jpeg', 'image', 'image/jpeg'),
    MediaFormat('png', 'image', 'image/png'),
    MediaFormat('webp', 'image', 'image/webp'),
    MediaFormat('gif', 'image', 'image/gif'),
    MediaFormat('mp4', 'video', 'video/mp4'),
    MediaFormat('mov', 'video', 'video/quicktime'),
    MediaFormat('webm', 'video', 'video/webm'),
    MediaFormat('m4a', 'audio', 'audio/mp4'),
    MediaFormat('mp3', 'audio', 'audio/mpeg'),
    MediaFormat('wav', 'audio', 'audio/wav'),
    MediaFormat('ogg', 'audio', 'audio/ogg'),
    MediaFormat('aac', 'audio', 'audio/aac'),
    MediaFormat('flac', 'audio', 'audio/flac'),
  ];
  static MediaFormat? of(String extension) {
    final normalized = extension.toLowerCase().replaceFirst(RegExp(r'^\.'), '');
    for (final format in formats) {
      if (format.extension == normalized) return format;
    }
    return null;
  }

  void validate(Uint8List bytes) {
    if (bytes.isEmpty || bytes.length > maxBytes) {
      throw const FormatException('Media must be between 1 byte and 128 MB.');
    }
    bool at(int offset, List<int> signature) =>
        bytes.length >= offset + signature.length &&
        List.generate(
          signature.length,
          (i) => bytes[offset + i] == signature[i],
        ).every((v) => v);
    bool text(int offset, String value) => at(offset, value.codeUnits);
    final valid = switch (extension) {
      'jpg' || 'jpeg' => at(0, [255, 216, 255]),
      'png' => at(0, [137, 80, 78, 71, 13, 10, 26, 10]),
      'gif' => text(0, 'GIF87a') || text(0, 'GIF89a'),
      'webp' => text(0, 'RIFF') && text(8, 'WEBP'),
      'mp4' || 'm4a' => text(4, 'ftyp'),
      'mov' => text(4, 'ftyp') || _quickTimeAtoms(bytes),
      'webm' => at(0, [26, 69, 223, 163]),
      'wav' => text(0, 'RIFF') && text(8, 'WAVE'),
      'ogg' => text(0, 'OggS'),
      'flac' => text(0, 'fLaC'),
      'mp3' =>
        text(0, 'ID3') ||
            (bytes.length > 1 && bytes[0] == 255 && bytes[1] & 224 == 224),
      'aac' => _aacWithMetadata(bytes),
      _ => false,
    };
    if (!valid) {
      throw FormatException('The file is not valid $extension media.');
    }
  }
}

bool _quickTimeAtoms(Uint8List bytes) {
  final fields = ByteData.sublistView(bytes);
  var offset = 0;
  for (var count = 0; count < 128 && offset + 8 <= bytes.length; count++) {
    final marker = fields.getUint32(offset + 4);
    var size = fields.getUint32(offset);
    var headerSize = 8;
    if (size == 1) {
      headerSize = 16;
      if (offset + headerSize > bytes.length) return false;
      size = fields.getUint64(offset + 8);
    } else if (size == 0) {
      size = bytes.length - offset;
    }
    if (size < headerSize || size > bytes.length - offset) return false;
    if (marker == 0x6d6f6f76 || marker == 0x6d646174) return size > headerSize;
    // QuickTime may open with reserved space or preview metadata.
    if (!const {
      0x77696465,
      0x66726565,
      0x736b6970,
      0x706e6f74,
    }.contains(marker)) {
      return false;
    }
    offset += size;
  }
  return false;
}

bool _aacWithMetadata(Uint8List bytes) {
  var offset = 0;
  while (offset + 10 <= bytes.length &&
      bytes[offset] == 0x49 &&
      bytes[offset + 1] == 0x44 &&
      bytes[offset + 2] == 0x33) {
    final version = bytes[offset + 3];
    if (version < 2 || version > 4 || bytes[offset + 4] == 0xff) return false;
    var size = 0;
    for (var index = offset + 6; index < offset + 10; index++) {
      if (bytes[index] >= 128) return false;
      size = (size << 7) | bytes[index];
    }
    final footer = version == 4 && bytes[offset + 5] & 0x10 != 0 ? 10 : 0;
    offset += 10 + size + footer;
  }
  return offset + 1 < bytes.length &&
      bytes[offset] == 255 &&
      bytes[offset + 1] & 246 == 240;
}
