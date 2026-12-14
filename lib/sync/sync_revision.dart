import 'dart:convert';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';

String libraryExtraId(String kind, String key) =>
    'extra_${sha256.convert(utf8.encode('$kind:$key'))}';

const maxSyncBytes = 256 * 1024 * 1024;
final syncHashPattern = RegExp(r'^[a-f0-9]{64}$');

class SyncUnavailable extends SyncFailure {
  const SyncUnavailable(super.message);
}

class SyncFailure implements Exception {
  const SyncFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

/// These metadata exist in plaintext only on end devices.
class SyncRevision {
  SyncRevision({
    required this.noteId,
    required this.digest,
    required List<String> parents,
    this.deleted = false,
  }) : parents = List.unmodifiable(parents.toSet().toList()..sort());
  final String noteId, digest;
  final List<String> parents;
  final bool deleted;
  String get revision => sha256
      .convert(
        utf8.encode(
          jsonEncode({
            'note': noteId,
            'digest': digest,
            'deleted': deleted,
            'parents': parents,
          }),
        ),
      )
      .toString();

  Map<String, Object?> get metadata => {
    'version': 1,
    'note': noteId,
    'digest': digest,
    'deleted': deleted,
    'parents': parents,
    'revision': revision,
  };

  factory SyncRevision.parse(Map<String, dynamic> json) {
    final id = json['note'];
    final digest = json['digest'];
    final parents = (json['parents'] as List).cast<String>();
    if (json['version'] != 1 ||
        id is! String ||
        !RegExp(r'^[a-zA-Z0-9_-]{1,100}$').hasMatch(id) ||
        digest is! String ||
        !syncHashPattern.hasMatch(digest) ||
        json['deleted'] is! bool ||
        parents.length > 512 ||
        parents.any((p) => !syncHashPattern.hasMatch(p)) ||
        (json['deleted'] == true &&
            digest !=
                sha256.convert(utf8.encode('noter:deleted:v1')).toString())) {
      throw const FormatException('Invalid sync data.');
    }
    final result = SyncRevision(
      noteId: id,
      digest: digest,
      parents: parents,
      deleted: json['deleted'] as bool,
    );
    if (result.revision != json['revision'] ||
        parents.length != result.parents.length ||
        parents.contains(result.revision)) {
      throw const FormatException('Invalid revision identifier.');
    }
    return result;
  }
}

abstract class RevisionRemote {
  Future<String> accountId();
  Future<List<SyncRevision>> list();
  Future<Uint8List> download(SyncRevision revision);
  Future<void> upload(SyncRevision revision, Uint8List bytes);
}

/// One discovery snapshot per sync session; successful publications are added
/// locally so the preferences phase does not refetch/decrypt the same journal.
class SyncSessionRemote implements RevisionRemote {
  SyncSessionRemote(this.remote);
  final RevisionRemote remote;
  Future<String>? _account;
  Future<List<SyncRevision>>? _revisions;
  @override
  Future<String> accountId() => _account ??= remote.accountId();
  @override
  Future<List<SyncRevision>> list() async => List.of(
    await (_revisions ??= remote.list().then(
      (items) => List<SyncRevision>.of(items),
    )),
  );
  @override
  Future<Uint8List> download(SyncRevision revision) =>
      remote.download(revision);
  @override
  Future<void> upload(SyncRevision revision, Uint8List bytes) async {
    await remote.upload(revision, bytes);
    final revisions = await (_revisions ??= remote.list().then(
      (items) => List<SyncRevision>.of(items),
    ));
    if (!revisions.any((r) => r.revision == revision.revision)) {
      revisions.add(revision);
    }
  }
}
