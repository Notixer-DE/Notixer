import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'markdown_document.dart';
import 'flashcard_study.dart';
import 'flashcard_profile.dart';
import 'media.dart';
import 'notebook.dart';

enum FlashcardKind { basic, reverse, cloze }

class FlashcardSource {
  const FlashcardSource(this.noteId, this.anchor);
  final String noteId, anchor;

  Map<String, String> toJson() => {'noteId': noteId, 'anchor': anchor};

  factory FlashcardSource.fromJson(Object? value) {
    if (value case {
      'noteId': String id,
      'anchor': String anchor,
    } when _validId.hasMatch(id) && anchor.length <= 2048) {
      return FlashcardSource(id, anchor);
    }
    throw const FormatException('Invalid flashcard source.');
  }
}

final _validId = RegExp(r'^[a-zA-Z0-9_-]{1,120}$');
final _clozeStart = RegExp(r'\{\{c[0-9]+::', caseSensitive: false);
final _clozeGroup = RegExp(
  r'\{\{c([0-9]+)::([^{}]*)\}\}',
  caseSensitive: false,
);
final _assetName = RegExp(r'^assets/[0-9a-f]{64}\.([a-z0-9]{2,5})$');
final _whitespace = RegExp(r'\s');

typedef _Cloze = ({int group, int start, int end, String text, String hint});

MediaFormat? flashcardAssetFormat(String name) {
  final match = _assetName.firstMatch(name);
  final format = match == null ? null : MediaFormat.of(match[1]!);
  return format?.kind == 'video' ? null : format;
}

typedef Flashcard = ({
  String id,
  String prompt,
  String answer,
  String hint,
  List<String> promptAssets,
  List<String> answerAssets,
});

class FlashcardNote {
  FlashcardNote({
    required this.id,
    required this.kind,
    required this.prompt,
    required this.answer,
    this.hint = '',
    this.source,
    this.externalId,
    Iterable<String> tags = const [],
    Iterable<String> promptAssets = const [],
    Iterable<String> answerAssets = const [],
  }) : tags = List.unmodifiable(tags.toSet()),
       promptAssets = List.unmodifiable(promptAssets.toSet()),
       answerAssets = List.unmodifiable(answerAssets.toSet()) {
    if (!_validId.hasMatch(id) ||
        (prompt.trim().isEmpty && this.promptAssets.isEmpty) ||
        prompt.length > 16384 ||
        answer.length > 16384 ||
        hint.length > 2048 ||
        (externalId != null &&
            (externalId!.isEmpty ||
                externalId!.length > 160 ||
                _whitespace.hasMatch(externalId!))) ||
        this.tags.length > 64 ||
        this.tags.any(
          (tag) => tag.isEmpty || tag.length > 80 || _whitespace.hasMatch(tag),
        ) ||
        (kind != FlashcardKind.cloze &&
            answer.trim().isEmpty &&
            this.answerAssets.isEmpty)) {
      throw const FormatException(
        'Enter a question and answer within the length limits.',
      );
    }
    if (this.promptAssets.length > 32 ||
        this.answerAssets.length > 32 ||
        [
          ...this.promptAssets,
          ...this.answerAssets,
        ].any((name) => flashcardAssetFormat(name) == null)) {
      throw const FormatException('Invalid or too many card attachments.');
    }
    if (kind == FlashcardKind.cloze) {
      _clozes = _readClozes(prompt);
      _groups = _clozes.map((cloze) => cloze.group).toSet().toList()..sort();
      if (_groups.length > 32) {
        throw const FormatException(
          'Use at most 32 distinct cloze groups per learning item.',
        );
      }
    } else {
      _clozes = const [];
      _groups = const [];
    }
  }

  final String id, prompt, answer, hint;
  final FlashcardKind kind;
  final FlashcardSource? source;
  final String? externalId;
  final List<String> tags;
  final List<String> promptAssets, answerAssets;
  late final List<_Cloze> _clozes;
  late final List<int> _groups;
  late final List<Flashcard> cards = List.unmodifiable(_buildCards());

  int get cardCount => switch (kind) {
    FlashcardKind.basic => 1,
    FlashcardKind.reverse => 2,
    FlashcardKind.cloze => _groups.length,
  };

  static List<_Cloze> _readClozes(String text) {
    final clozes = _clozeGroup.allMatches(text).map((match) {
      final group = int.tryParse(match[1]!);
      final fields = match[2]!.split('::');
      if (group == null ||
          group < 1 ||
          group > 10000 ||
          fields.length > 2 ||
          fields.first.trim().isEmpty) {
        throw const FormatException(
          'A cloze needs a positive group and an answer.',
        );
      }
      return (
        group: group,
        start: match.start,
        end: match.end,
        text: fields.first,
        hint: fields.length == 2 ? fields.last : '',
      );
    }).toList();
    if (clozes.isEmpty ||
        clozes.length != _clozeStart.allMatches(text).length) {
      throw const FormatException(
        'Use {{c1::answer}} or {{c1::answer::hint}}. Nested clozes are unsupported.',
      );
    }
    return clozes;
  }

  List<Flashcard> _buildCards() {
    if (kind != FlashcardKind.cloze) {
      return [
        (
          id: '$id:forward',
          prompt: prompt,
          answer: answer,
          hint: hint,
          promptAssets: promptAssets,
          answerAssets: answerAssets,
        ),
        if (kind == FlashcardKind.reverse)
          (
            id: '$id:reverse',
            prompt: answer,
            answer: prompt,
            hint: '',
            promptAssets: answerAssets,
            answerAssets: promptAssets,
          ),
      ];
    }
    String render(int? hidden) {
      final output = StringBuffer();
      var previous = 0;
      for (final cloze in _clozes) {
        output.write(prompt.substring(previous, cloze.start));
        output.write(
          cloze.group != hidden
              ? cloze.text
              : cloze.hint.isEmpty
              ? '[…]'
              : '[${cloze.hint}]',
        );
        previous = cloze.end;
      }
      return (output..write(prompt.substring(previous))).toString();
    }

    final visibleAnswer = render(null);
    final completeAnswer = answer.isEmpty
        ? visibleAnswer
        : '$visibleAnswer\n\n$answer';
    return [
      for (final group in _groups)
        (
          id: '$id:cloze:$group',
          prompt: render(group),
          answer: completeAnswer,
          hint: hint,
          promptAssets: promptAssets,
          answerAssets: answerAssets,
        ),
    ];
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'kind': kind.name,
    'prompt': prompt,
    'answer': answer,
    if (hint.isNotEmpty) 'hint': hint,
    if (source != null) 'source': source!.toJson(),
    'externalId': ?externalId,
    if (tags.isNotEmpty) 'tags': tags,
    if (promptAssets.isNotEmpty) 'promptAssets': promptAssets,
    if (answerAssets.isNotEmpty) 'answerAssets': answerAssets,
  };

  factory FlashcardNote.fromJson(Object? value) {
    if (value case {
      'id': String id,
      'kind': String kind,
      'prompt': String prompt,
      'answer': String answer,
    } when value is Map<String, dynamic>) {
      final type = FlashcardKind.values
          .where((entry) => entry.name == kind)
          .firstOrNull;
      final hint = value['hint'] ?? '';
      final externalId = value['externalId'];
      final tags = value['tags'] ?? const [];
      final promptAssets = value['promptAssets'] ?? const [];
      final answerAssets = value['answerAssets'] ?? const [];
      if (type != null &&
          hint is String &&
          (externalId == null || externalId is String) &&
          tags is List &&
          tags.every((tag) => tag is String) &&
          promptAssets is List &&
          promptAssets.every((name) => name is String) &&
          answerAssets is List &&
          answerAssets.every((name) => name is String)) {
        return FlashcardNote(
          id: id,
          kind: type,
          prompt: prompt,
          answer: answer,
          externalId: externalId as String?,
          tags: tags.cast<String>(),
          promptAssets: promptAssets.cast<String>(),
          answerAssets: answerAssets.cast<String>(),
          hint: hint,
          source: value['source'] == null
              ? null
              : FlashcardSource.fromJson(value['source']),
        );
      }
    }
    throw const FormatException('Invalid flashcard entry.');
  }

  FlashcardNote withSource(FlashcardSource source) => FlashcardNote(
    id: id,
    kind: kind,
    prompt: prompt,
    answer: answer,
    hint: hint,
    source: source,
    externalId: externalId,
    tags: tags,
    promptAssets: promptAssets,
    answerAssets: answerAssets,
  );
}

Future<(MarkdownDocument, FlashcardDeck)> decodeFlashcardDeck(
  Uint8List bytes,
) => Isolate.run(() {
  final document = MarkdownDocument.decode(bytes);
  return (document, FlashcardDeck.fromDocument(document));
}, debugName: 'noter:decode-flashcard-deck');

Future<MarkdownDocument> buildFlashcardDocument(FlashcardDeck deck) =>
    Isolate.run(deck.toDocument, debugName: 'noter:build-flashcard-deck');

Future<Uint8List> remapFlashcardSources(
  Uint8List bytes,
  Map<String, String> noteIds,
) => Isolate.run(() {
  final deck = FlashcardDeck.fromDocument(MarkdownDocument.decode(bytes));
  var changed = false;
  final notes = deck.notes.map((item) {
    final source = item.source;
    final mapped = noteIds[source?.noteId];
    if (mapped == null || source == null) return item;
    changed = true;
    return item.withSource(FlashcardSource(mapped, source.anchor));
  }).toList();
  return changed
      ? FlashcardDeck(
          notes,
          reviews: deck.reviews,
          assets: deck.assets,
          profile: deck.profile,
        ).toDocument().encode()
      : bytes;
}, debugName: 'noter:remap-flashcard-sources');

class FlashcardDeck {
  FlashcardDeck(
    Iterable<FlashcardNote> notes, {
    Iterable<FlashcardReview> reviews = const [],
    Map<String, Uint8List> assets = const {},
    this.profile = FlashcardProfile.standard,
  }) : notes = List.unmodifiable(notes),
       reviews = _validatedReviews(reviews) {
    if (this.notes.length > 10000 ||
        this.notes.map((note) => note.id).toSet().length != this.notes.length) {
      throw const FormatException(
        'The deck contains too many or duplicate learning items.',
      );
    }
    if (this.notes.fold(0, (total, note) => total + note.cardCount) > 50000) {
      throw const FormatException(
        'A deck supports up to 50,000 generated cards.',
      );
    }
    final references = {
      for (final item in this.notes) ...item.promptAssets,
      for (final item in this.notes) ...item.answerAssets,
    };
    final included = <String, Uint8List>{};
    var total = 0;
    for (final name in references) {
      final content = assets[name];
      if (content == null ||
          content.length > MarkdownDocument.maxAssetBytes ||
          !name.startsWith('assets/${sha256.convert(content)}.')) {
        throw const FormatException('A card attachment is missing or invalid.');
      }
      flashcardAssetFormat(name)!.validate(content);
      total += content.length;
      if (total > MarkdownDocument.maxTotalBytes) {
        throw const FormatException(
          'Card attachments exceed the deck size limit.',
        );
      }
      included[name] = content;
    }
    this.assets = Map.unmodifiable(included);
  }

  FlashcardDeck._withReviews(
    FlashcardDeck original,
    Iterable<FlashcardReview> reviews,
  ) : notes = original.notes,
      reviews = _validatedReviews(reviews),
      profile = original.profile,
      assets = original.assets;

  static List<FlashcardReview> _validatedReviews(
    Iterable<FlashcardReview> reviews,
  ) {
    final events = List<FlashcardReview>.unmodifiable(reviews);
    if (events.map((review) => review.id).toSet().length != events.length) {
      throw const FormatException('The deck contains duplicate reviews.');
    }
    return events;
  }

  FlashcardDeck withReviews(Iterable<FlashcardReview> reviews) =>
      FlashcardDeck._withReviews(this, reviews);
  static const _asset = 'assets/notixer-flashcard-deck.json';
  static const reviewHistoryAsset = 'assets/notixer-flashcard-reviews.json';
  final List<FlashcardNote> notes;
  final List<FlashcardReview> reviews;
  late final Map<String, Uint8List> assets;
  final FlashcardProfile profile;

  MarkdownDocument toDocument() {
    final data = utf8.encode(
      jsonEncode({
        'version': 1,
        'notes': notes.map((note) => note.toJson()).toList(),
        if (profile != FlashcardProfile.standard) 'profile': profile.toJson(),
      }),
    );
    if (data.length > MarkdownDocument.maxAssetBytes) {
      throw const FormatException('The flashcard deck is too large.');
    }
    final log = _encodeReviews(reviews);
    // Older versions can preserve and sync this archive as Markdown.
    final names = assets.keys.toList()..sort();
    return MarkdownDocument(
      '# Flashcard deck\n\n[Deck data]($_asset)\n\n'
      '[Review history]($reviewHistoryAsset)\n\n'
      'Open this file in a Notixer version with flashcard support.\n'
      '${names.isEmpty ? '' : '\n${names.map((name) => '[Card attachment]($name)').join('\n')}\n'}',
      {
        _asset: data,
        for (final name in names) name: assets[name]!,
        // Appending a rating must not shift the media's existing sync blocks.
        reviewHistoryAsset: log,
      },
    );
  }

  static Uint8List _encodeReviews(Iterable<FlashcardReview> reviews) {
    final log = utf8.encode(
      jsonEncode({
        'version': 2,
        'scheduler': 'fsrs-2.0.1-default',
        'reviews': reviews.map((review) => review.toJson()).toList(),
      }),
    );
    if (log.length > MarkdownDocument.maxAssetBytes) {
      throw const FormatException('The flashcard review history is too large.');
    }
    return log;
  }

  /// Union review events independently of card content and retain the chosen
  /// version's source and other assets. A repeated event must agree exactly.
  static MarkdownDocument mergeReviewHistory(
    MarkdownDocument chosen,
    Iterable<MarkdownDocument> versions,
  ) {
    final events = <String, FlashcardReview>{};
    for (final document in [chosen, ...versions]) {
      for (final event in _readReviews(document)) {
        final previous = events.putIfAbsent(event.id, () => event);
        if (!identical(previous, event) &&
            jsonEncode(previous.toJson()) != jsonEncode(event.toJson())) {
          throw const FormatException('Conflicting flashcard review IDs.');
        }
      }
    }
    final sorted = events.keys.toList()..sort();
    return chosen.copy(
      assets: {
        for (final entry in chosen.assets.entries)
          if (entry.key != reviewHistoryAsset) entry.key: entry.value,
        reviewHistoryAsset: _encodeReviews(sorted.map((id) => events[id]!)),
      },
    );
  }

  static Iterable<FlashcardReview> _readReviews(MarkdownDocument document) {
    final bytes = document.assets[reviewHistoryAsset];
    if (bytes == null) return const [];
    final value = jsonDecode(utf8.decode(bytes));
    if (value case {
      'version': 1 || 2,
      'scheduler': 'fsrs-2.0.1-default',
      'reviews': List<dynamic> entries,
    }) {
      return entries.map(FlashcardReview.fromJson);
    }
    throw const FormatException('Unsupported flashcard review history.');
  }

  factory FlashcardDeck.fromDocument(MarkdownDocument document) {
    final bytes = document.assets[_asset];
    if (bytes == null || bytes.length > MarkdownDocument.maxAssetBytes) {
      throw const FormatException('Flashcard data is missing or too large.');
    }
    final value = jsonDecode(utf8.decode(bytes));
    if (value case {
      'version': 1,
      'notes': List<dynamic> entries,
    } when entries.length <= 10000) {
      return FlashcardDeck(
        entries.map(FlashcardNote.fromJson),
        reviews: _readReviews(document),
        assets: document.assets,
        profile: value['profile'] == null
            ? FlashcardProfile.standard
            : FlashcardProfile.fromJson(value['profile']),
      );
    }
    throw const FormatException('Invalid or unsupported flashcard deck.');
  }
}

Future<Notebook> createFlashcardDeck(
  LocalNotebookRepository repository,
  String title, {
  NotebookPlacement placement = const NotebookPlacement(),
  Iterable<FlashcardNote> notes = const [],
  Map<String, Uint8List> assets = const {},
}) async {
  final profiles = repository.catalog.flashcardProfiles;
  await profiles.load();
  final id = LocalNotebookRepository.newId();
  final now = DateTime.now();
  return repository.save(
    placement.apply(
      Notebook(
        id: id,
        title: title.trim().isEmpty ? 'Untitled deck' : title.trim(),
        created: now,
        modified: now,
        paper: 'markdown',
        linkPath: '${Notebook.flashcardDeckDirectory}/$id.md',
      ),
    ),
    FlashcardDeck(
      notes,
      assets: assets,
      profile: profiles.defaultProfile,
    ).toDocument().encode(),
  );
}
