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

  Map<String, dynamic> toJson() => {
    'version': 1,
    'values': {
      for (final entry in _values.entries)
        if (entry.value is bool ||
            entry.value is num &&
                (entry.value as num).isFinite &&
                (entry.value as num) >= .7 &&
                (entry.value as num) <= 2.5)
          entry.key: entry.value,
    },
  };
  Future<void> reload() async {
    await _queue;
    _loading = null;
    _values = {};
    await load();
  }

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
  Future<void> set(String key, Object value) {
    final result = _queue.then((_) async {
      await load();
      if (_values[key] == value) return;
      final next = {..._values, key: value};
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
