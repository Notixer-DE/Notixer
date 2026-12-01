import 'dart:io';
import 'dart:async';
import 'dart:convert';

import 'knowledge.dart';
import 'notebook.dart';
import 'media.dart';
import 'media_gateway.dart';

import 'package:flutter/foundation.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class FileGateway {
  static Future<void> Function(Notebook, {String? anchor})? openDocument;
  static Future<KnowledgeTask?> Function(KnowledgeTask)? changeKnowledgeTask;
  static void Function(KnowledgeTask previous, KnowledgeTask? current)?
  taskTimerChanged;
  static Future<void> Function()? refreshOpenDocuments;
  static Map<String, String> Function()? openMarkdownSources;
  static Future<void> Function(
    String linkId,
    bool done, {
    String? excludeNoteId,
  })?
  syncLinkedTask;
  static final sharedText = ValueNotifier<String?>(null);
  static Future<bool> Function()? beforeClose;
  static Future<bool> Function()? workspaceBeforeClose;
  static Future<bool> Function()? fallbackBeforeClose;
  static void initialize() {
    MediaGateway.initialize();
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'sharedText') {
        sharedText.value = call.arguments as String?;
        return true;
      }
      if (call.method == 'prepareClose') {
        try {
          return await prepareClose();
        } catch (error) {
          debugPrint('Could not save open files before closing: $error');
          return false;
        }
      }
      throw MissingPluginException();
    });
    if (Platform.isAndroid) {
      unawaited(
        _channel
            .invokeMethod<String>('getSharedText')
            .then((value) {
              if (value != null) sharedText.value = value;
            })
            .catchError((Object _) {}),
      );
    }
  }

  static Future<bool> prepareClose() async {
    final workspace = workspaceBeforeClose;
    if (workspace != null && !await workspace()) return false;
    final active = beforeClose ?? fallbackBeforeClose;
    return identical(active, workspace) ? true : await active?.call() ?? true;
  }

  static const _channel = MethodChannel('de.noter/files');

  static String exportName(String title, String extension) {
    var suffix = '.$extension';
    var stem = title.replaceAll(RegExp(r'[/\\:*?"<>|\x00-\x1F]'), '_').trim();
    if (stem.toLowerCase().endsWith(suffix.toLowerCase())) {
      final suffixStart = stem.length - suffix.length;
      suffix = stem.substring(suffixStart);
      stem = stem.substring(0, suffixStart);
    }
    stem = stem.replaceAll(RegExp(r'^[ .]+|[ .]+$'), '');
    if (stem.isEmpty) stem = 'Notixer';
    if (RegExp(
      r'^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³]|CONIN\$|CONOUT\$)$',
      caseSensitive: false,
    ).hasMatch(stem.split('.').first.trimRight())) {
      stem = '_$stem';
    }
    final name = StringBuffer();
    var remaining = 255 - utf8.encode(suffix).length;
    for (final rune in stem.runes) {
      final character = String.fromCharCode(rune);
      remaining -= utf8.encode(character).length;
      if (remaining < 0) break;
      name.write(character);
    }
    return '${name.toString().replaceFirst(RegExp(r'[ .]+$'), '')}$suffix';
  }

  Future<bool> save(String name, Uint8List bytes, String mime) async {
    if (Platform.isAndroid) {
      final directory = Directory(
        p.join((await getTemporaryDirectory()).path, 'saf-exports'),
      );
      await directory.create(recursive: true);
      final staged = await File(
        p.join(directory.path, 'export-${LocalNotebookRepository.newId()}.tmp'),
      ).create(exclusive: true);
      try {
        await staged.writeAsBytes(bytes, flush: true);
        return await _channel.invokeMethod<bool>('save', {
              'name': name,
              'source': p.basename(staged.path),
              'mime': mime,
            }) ??
            false;
      } finally {
        try {
          if (await staged.exists()) await staged.delete();
        } on PathNotFoundException {
          // The Android bridge can already have removed the staged file.
        }
      }
    }
    if (Platform.isIOS) {
      final directory = await (await getTemporaryDirectory()).createTemp(
        'notixer-export-',
      );
      try {
        final staged = File(p.join(directory.path, p.basename(name)));
        await staged.writeAsBytes(bytes, flush: true);
        return await _channel.invokeMethod<bool>('exportFile', staged.path) ??
            false;
      } finally {
        await directory.delete(recursive: true);
      }
    }
    final location = await getSaveLocation(suggestedName: name);
    if (location == null) return false;
    await XFile.fromData(
      bytes,
      name: name,
      mimeType: mime,
    ).saveTo(location.path);
    return true;
  }

  Future<Uint8List?> pickImage() async {
    final file = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(
          label: 'Images',
          extensions: ['png', 'jpg', 'jpeg'],
          mimeTypes: ['image/png', 'image/jpeg'],
          uniformTypeIdentifiers: ['public.png', 'public.jpeg'],
        ),
      ],
    );
    if (file == null) return null;
    if (await file.length() > 32 * 1024 * 1024) {
      throw const FormatException('The image is too large (maximum 32 MB).');
    }
    return file.readAsBytes();
  }

  Future<XFile?> pickFlashcardTable() => openFile(
    acceptedTypeGroups: const [
      XTypeGroup(
        label: 'CSV or TSV',
        extensions: ['csv', 'tsv'],
        mimeTypes: ['text/csv', 'text/tab-separated-values', 'text/plain'],
      ),
    ],
  );

  Future<XFile?> pickAnkiPackage() => openFile(
    acceptedTypeGroups: const [
      XTypeGroup(
        label: 'Anki deck package',
        extensions: ['apkg'],
        mimeTypes: ['application/octet-stream', 'application/zip'],
      ),
    ],
  );

  Future<XFile?> pick() => openFile(
    acceptedTypeGroups: [
      XTypeGroup(
        label: 'Notes and media',
        uniformTypeIdentifiers: const [
          'com.adobe.pdf',
          'de.noter.archive',
          'public.plain-text',
          'net.daringfireball.markdown',
          'public.zip-archive',
          'public.image',
          'public.movie',
          'public.audio',
        ],
        extensions: [
          'pdf',
          'noter',
          'md',
          'markdown',
          'txt',
          'zip',
          ...MediaFormat.formats.map((f) => f.extension),
        ],
        mimeTypes: [
          'application/pdf',
          'application/zip',
          'application/octet-stream',
          'text/markdown',
          'text/plain',
          ...MediaFormat.formats.map((f) => f.mime),
        ],
      ),
    ],
  );
}
