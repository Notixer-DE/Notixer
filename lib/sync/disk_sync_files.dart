import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'sync_storage.dart';

class DiskSyncFiles implements SyncFiles {
  DiskSyncFiles(this.directory);
  final Directory directory;
  static int _temporaryFile = 0;

  File _file(String key) => File(p.join(directory.path, key));

  @override
  Future<Uint8List?> read(String key, {int? maxBytes}) async {
    final file = _file(key);
    if (!await file.exists() ||
        (maxBytes != null && await file.length() > maxBytes)) {
      return null;
    }
    return file.readAsBytes();
  }

  @override
  Future<void> write(String key, Uint8List bytes) async {
    final file = _file(key);
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.tmp-$pid-${_temporaryFile++}');
    try {
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(file.path);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }

  @override
  Future<List<String>> list(String prefix) async {
    final folder = Directory(p.join(directory.path, prefix));
    if (!await folder.exists()) return [];
    return [
      await for (final entry in folder.list(followLinks: false))
        if (entry is File) p.posix.join(prefix, p.basename(entry.path)),
    ];
  }

  @override
  Future<void> delete(String key) async {
    final file = _file(key);
    if (await file.exists()) await file.delete();
  }

  Future<void> prune(String prefix, int maxBytes, int maxFiles) async {
    final entries = <({File file, FileStat stat})>[];
    for (final key in await list(prefix)) {
      final file = _file(key);
      final stat = await file.stat();
      if (stat.type == FileSystemEntityType.file) {
        entries.add((file: file, stat: stat));
      }
    }
    entries.sort((a, b) => b.stat.modified.compareTo(a.stat.modified));
    var bytes = 0;
    for (var index = 0; index < entries.length; index++) {
      final entry = entries[index];
      bytes += entry.stat.size;
      if (index >= maxFiles || bytes > maxBytes) await entry.file.delete();
    }
  }
}
