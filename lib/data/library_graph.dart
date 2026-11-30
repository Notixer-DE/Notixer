import 'package:flutter/foundation.dart' show compute;

import '../sync/notebook_sync.dart' show SettingsConflictNote;
import 'knowledge.dart'
    show IndexedMarkdownLinks, indexedMarkdownLinks, extractMarkdownTargets;
import 'markdown_document.dart';
import 'markdown_library.dart';
import 'notebook.dart';

class LibraryGraphNode {
  const LibraryGraphNode(this.id, this.label, {this.note});
  final String id, label;
  final Notebook? note;
  bool get isTag => note == null;
}

typedef LibraryGraphEdge = ({String from, String to});

/// Links to headings or PDF pages still connect their containing files.
class LibraryGraph {
  const LibraryGraph(this.nodes, this.edges, this.warnings);
  final List<LibraryGraphNode> nodes;
  final Set<LibraryGraphEdge> edges;
  final List<String> warnings;

  static Future<LibraryGraph> load(
    NotebookRepository repository, {
    Map<String, String> sourceOverrides = const {},
  }) async {
    final List<Notebook> notes;
    final IndexedMarkdownLinks indexed;
    final List<String> listingWarnings;
    if (repository is LocalNotebookRepository) {
      final listing = await repository.listForSearch();
      final entries = listing.entries
          .where((entry) => _visible(entry.note))
          .toList();
      notes = [for (final entry in entries) entry.note];
      listingWarnings = listing.errors;
      indexed = await indexedMarkdownLinks(
        repository.directory.path,
        entries,
        sourceOverrides,
      );
    } else {
      notes = (await repository.list()).where(_visible).toList();
      listingWarnings = const [];
      final links = <String, List<String>>{};
      final warnings = <String>[];
      for (final note in notes.where((note) => note.isMarkdown)) {
        try {
          final source =
              sourceOverrides[note.id] ??
              (await decodeMarkdownAsync(
                await repository.load(note.id),
              )).source;
          links[note.id] = await compute(extractMarkdownTargets, source);
        } catch (error) {
          warnings.add('Could not read links in ${note.title}: $error');
        }
      }
      indexed = (links: links, warnings: warnings);
    }
    return compute(_assembleGraph, (
      notes,
      indexed,
      listingWarnings,
    ), debugLabel: 'noter:graph-edges');
  }

  static bool _visible(Notebook note) =>
      !note.isSettingsConflict && !note.id.startsWith('conflict_');
}

LibraryGraph _assembleGraph(
  (List<Notebook>, IndexedMarkdownLinks, List<String>) input,
) {
  final (notes, indexed, listingWarnings) = input;
  final nodes = <LibraryGraphNode>[
    for (final note in notes)
      LibraryGraphNode('note:${note.id}', note.title, note: note),
  ];
  final tags = <String, String>{};
  final edges = <LibraryGraphEdge>{};
  final paths = <String, List<Notebook>>{};
  final titles = <(String, String), List<Notebook>>{};
  for (final note in notes) {
    (paths[note.documentPath] ??= []).add(note);
    (titles[(
              MarkdownLibrary.wikiCollection(note),
              note.title.toLowerCase(),
            )] ??=
            [])
        .add(note);
  }
  for (final note in notes) {
    final sourceId = 'note:${note.id}';
    for (final raw in note.tags) {
      final tag = raw.trim();
      if (tag.isEmpty) continue;
      final id = 'tag:${tag.toLowerCase()}';
      tags.putIfAbsent(id, () => tag);
      edges.add((from: sourceId, to: id));
    }
    for (final href in indexed.links[note.id] ?? const <String>[]) {
      final uri = Uri.tryParse(href);
      final Notebook? target;
      if (uri?.scheme == 'noter-wiki') {
        final title = uri!.pathSegments.join('/');
        if (title.isEmpty) continue;
        final collection = MarkdownLibrary.wikiCollection(note);
        target = MarkdownLibrary.resolveWiki(
          title,
          collection,
          (path) => paths[path],
          (name) => titles[(collection, name)],
        );
      } else {
        target =
            paths[resolveMarkdownPath(note.documentPath, href)]?.singleOrNull;
      }
      if (target != null && target.id != note.id) {
        edges.add((from: sourceId, to: 'note:${target.id}'));
      }
    }
  }
  nodes.addAll(
    tags.entries.map((entry) => LibraryGraphNode(entry.key, '#${entry.value}')),
  );
  return LibraryGraph(
    List.unmodifiable(nodes),
    Set.unmodifiable(edges),
    List.unmodifiable([...listingWarnings, ...indexed.warnings]),
  );
}
