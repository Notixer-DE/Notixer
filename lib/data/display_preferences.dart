import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

enum PdfDensity {
  standard(48, 24),
  micro(32, 15),
  minimal(24, 12);

  const PdfDensity(this.height, this.icon);
  final double height, icon;
  String get description => '$label · ${height.toInt()} dp';
  String get label => switch (this) {
    minimal => 'Small',
    micro => 'Medium',
    standard => 'Large',
  };
}

/// Portable UI choices, independent of window dimensions and device identity.
class DisplayPreferences extends ChangeNotifier {
  DisplayPreferences(this.file);
  final File file;
  Map<String, dynamic> _values = {};
  Future<void>? _loading;
  Future<void> _queue = Future.value();
  Future<void> load() =>
      _loading ??= _readSafely().whenComplete(notifyListeners);
  Future<void> _readSafely() async {
    try {
      await _read();
    } on FormatException {
      await _recover();
    } on TypeError {
      await _recover();
    } on IOException {
      _values = {};
    }
  }

  Future<void> _recover() async {
    _values = {};
    try {
      if (await file.exists()) await file.rename('${file.path}.invalid');
    } on IOException {
      /* Optional view state must not block the library. */
    }
  }

  Future<void> _read() async {
    if (!await file.exists()) return;
    final json = jsonDecode(await file.readAsString()) as Map;
    _values = decodeValues(json);
  }

  static Map<String, dynamic> decodeValues(Map json) {
    if (json['version'] != 1 || json['values'] is! Map) {
      throw const FormatException('Invalid display preferences.');
    }
    return Map<String, dynamic>.from(json['values'] as Map);
  }

  // The sync protocol accepts flags and zoom factors. Never interpret
  // a page count or a folder icon index as a zoom factor.
  bool _portable(MapEntry<String, dynamic> e) {
    if (e.key.startsWith('pages.') ||
        e.key.startsWith('folderIcon.') ||
        e.key.startsWith('folderColor.') ||
        e.key == 'accent') {
      return false;
    }
    final value = e.value;
    return value is bool ||
        (value is num && value.isFinite && value >= .7 && value <= 2.5);
  }

  Map<String, dynamic> get localValues =>
      Map.fromEntries(_values.entries.where((e) => !_portable(e)));
  Map<String, dynamic> toJson() => {
    'version': 1,
    'values': Map.fromEntries(_values.entries.where(_portable)),
  };
  Future<void> reload() async {
    await _queue;
    _loading = null;
    _values = {};
    await load();
  }

  String choice(String key, String fallback) =>
      _values[key] is String ? _values[key] as String : fallback;
  int number(String key, [int fallback = 0]) =>
      _values[key] is int ? _values[key] as int : fallback;
  List<String> strings(String key) => _values[key] is List
      ? (_values[key] as List).whereType<String>().toList()
      : [];
  PdfDensity? get density => PdfDensity.values
      .where((d) => d.name == _values['uiDensity'])
      .firstOrNull;
  String get inputProfile => choice('inputProfile', '');

  Future<void> selectProfile(PdfDensity profile) => _change(() {
    if (inputProfile == profile.name) return {};
    final prefix = 'profile.${profile.name}.';
    final current = 'profile.$inputProfile.';
    final choices = <String, Object>{
      'uiDensity': (density ?? profile).name,
      'pdfDensity': pdfDensity.name,
      'paletteSide': choice('paletteSide', 'center'),
      for (final k in ['toolOrder', 'hiddenTools', 'favoriteTools'])
        k: strings(k),
    };
    return {
      'inputProfile': profile.name,
      for (final e in choices.entries) ...{
        if (inputProfile.isNotEmpty) '$current${e.key}': e.value,
        e.key:
            _values['$prefix${e.key}'] as Object? ??
            (e.key == 'uiDensity' || e.key == 'pdfDensity'
                ? profile.name
                : e.value),
      },
    };
  });

  Future<void> setDensity(PdfDensity d) =>
      update({'uiDensity': d.name, 'pdfDensity': d.name});
  Future<void> rememberColor(int rgb) => update({
    'recentColors': [
      rgb.toString(),
      ...strings('recentColors').where((c) => c != rgb.toString()).take(4),
    ],
  });
  bool get phoneColors => flag('phonePdfColors', true);
  Future<void> setPhoneColors(bool visible) => set('phonePdfColors', visible);

  PdfDensity get pdfDensity => _values['pdfDensity'] == 'compact'
      ? PdfDensity.micro
      : PdfDensity.values
                .where((d) => d.name == _values['pdfDensity'])
                .firstOrNull ??
            PdfDensity.minimal;
  Future<void> setPdfDensity(PdfDensity density) =>
      set('pdfDensity', density.name);

  String get appearance => switch (_values['appearance']) {
    'light' => 'light',
    'dark' => 'dark',
    _ => 'system',
  };

  bool flag(String key, bool fallback) =>
      _values[key] is bool ? _values[key] as bool : fallback;
  bool get showPdfPageRulers => flag('showPdfPageRulers', false);

  Future<void> setPdfPageRulers(bool show) => set('showPdfPageRulers', show);
  double zoom(String key) =>
      _values[key] is num ? (_values[key] as num).toDouble().clamp(.7, 2.5) : 1;
  Future<void> set(String key, Object value) => update({key: value});
  Future<void> update(Map<String, Object> values) => _change(() => values);

  Future<void> _change(Map<String, Object> Function() changes) {
    final result = _queue.then((_) async {
      await load();
      final values = changes();
      if (values.entries.every((e) => _values[e.key] == e.value)) return;
      final next = {..._values, ...values};
      await file.parent.create(recursive: true);
      final temporary = File('${file.path}.tmp');
      await temporary.writeAsString(
        jsonEncode({'version': 1, 'values': next}),
        flush: true,
      );
      await temporary.rename(file.path);
      _values = next;
      notifyListeners();
    });
    _queue = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<void> flush() => _queue;
}
