import 'dart:convert';
import 'dart:io';

import 'flashcard_profile.dart';

class FlashcardProfileLibrary {
  FlashcardProfileLibrary(this.file);

  static const fileName = '.flashcard-profiles.json';
  final File file;
  var _profiles = <String, FlashcardProfile>{};
  String? _default;
  Future<void>? _loading;
  Future<void> _writes = Future.value();

  List<FlashcardProfile> get profiles => [
    FlashcardProfile.standard,
    ..._profiles.values,
  ];
  FlashcardProfile get defaultProfile =>
      _profiles[_default] ?? FlashcardProfile.standard;

  static String key(FlashcardProfile profile) => profile.name.toLowerCase();

  static (Map<String, FlashcardProfile>, String?) decode(
    Map<Object?, Object?> json,
  ) {
    final chosen = json['default'];
    final values = json['profiles'];
    if (json['version'] != 1 ||
        values is! List ||
        values.length > 64 ||
        (chosen != null && chosen is! String)) {
      throw const FormatException('Invalid saved learning profiles.');
    }
    final profiles = <String, FlashcardProfile>{};
    for (final value in values) {
      final profile = FlashcardProfile.fromJson(value);
      final name = key(profile);
      if (name == key(FlashcardProfile.standard) ||
          profiles.containsKey(name)) {
        throw const FormatException('Learning profile names must be distinct.');
      }
      profiles[name] = profile;
    }
    if (chosen != null && !profiles.containsKey(chosen)) {
      throw const FormatException('The default learning profile is missing.');
    }
    return (profiles, chosen as String?);
  }

  Future<void> load() => _loading ??= _read();
  Future<void> _read() async {
    try {
      if (!await file.exists()) return;
      if (await file.length() > 128 * 1024) {
        throw const FormatException('Learning profiles exceed 128 KB.');
      }
      final (profiles, chosen) = decode(
        jsonDecode(await file.readAsString()) as Map,
      );
      _profiles = profiles;
      _default = chosen;
    } on FormatException {
      await _recover();
    } on TypeError {
      await _recover();
    } on IOException {
      // The bundled default is available even if these optional settings fail.
    }
  }

  Future<void> _recover() async {
    try {
      await file.rename('${file.path}.invalid');
    } on IOException {
      // Existing user files still need to remain usable.
    }
  }

  Future<void> flush() => _writes;

  Future<void> reload() async {
    await flush();
    _profiles = {};
    _default = null;
    _loading = null;
    await load();
  }

  Future<void> save(FlashcardProfile profile, {String? previous}) => _change((
    profiles,
    chosen,
  ) {
    final name = key(profile);
    if (name == key(FlashcardProfile.standard) ||
        (name != previous && profiles.containsKey(name))) {
      throw const FormatException('Choose a different learning profile name.');
    }
    profiles.remove(previous);
    profiles[name] = profile;
    return previous != null && chosen == previous ? name : chosen;
  });

  Future<void> remove(FlashcardProfile profile) => _change((profiles, chosen) {
    final name = key(profile);
    profiles.remove(name);
    return chosen == name ? null : chosen;
  });

  Future<void> setDefault(FlashcardProfile profile) => _change((profiles, _) {
    final name = key(profile);
    return name == key(FlashcardProfile.standard) ? null : name;
  });

  Future<void> _change(
    String? Function(Map<String, FlashcardProfile>, String?) edit,
  ) {
    final operation = _writes.then((_) async {
      await load();
      final copy = Map.of(_profiles);
      final chosen = edit(copy, _default);
      final json = {
        'version': 1,
        'profiles': [for (final profile in copy.values) profile.toJson()],
        'default': chosen,
      };
      decode(json);
      await file.parent.create(recursive: true);
      final temporary = File('${file.path}.tmp');
      await temporary.writeAsString(jsonEncode(json), flush: true);
      await temporary.rename(file.path);
      _profiles = copy;
      _default = chosen;
    });
    _writes = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }
}
