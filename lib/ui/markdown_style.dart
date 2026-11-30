import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

/// Reading typography is deliberately separate from compact application chrome.
/// Rendering, links and editable tasks still use the existing Markdown engine.
MarkdownStyleSheet noterMarkdownStyle(BuildContext context, {double zoom = 1}) {
  final body = TextStyle(
    fontSize: 14 * zoom,
    height: 1.55,
    color: Theme.of(context).colorScheme.onSurface,
  );
  return MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
    p: body,
    a: TextStyle(
      color: Theme.of(context).colorScheme.onPrimaryContainer,
      decoration: TextDecoration.underline,
      decorationColor: Theme.of(context).colorScheme.outlineVariant,
    ),
    h1: TextStyle(
      fontSize: 24 * zoom,
      height: 1.3,
      fontWeight: FontWeight.w500,
      color: Theme.of(context).colorScheme.onSurface,
    ),
    h2: TextStyle(
      fontSize: 20 * zoom,
      height: 1.35,
      fontWeight: FontWeight.w500,
      color: Theme.of(context).colorScheme.onSurface,
    ),
    h3: TextStyle(
      fontSize: 17 * zoom,
      height: 1.4,
      fontWeight: FontWeight.w500,
      color: Theme.of(context).colorScheme.onSurface,
    ),
    h4: TextStyle(
      fontSize: 15 * zoom,
      height: 1.4,
      fontWeight: FontWeight.w500,
      color: Theme.of(context).colorScheme.onSurface,
    ),
    h5: body.copyWith(fontWeight: FontWeight.w500),
    h6: body.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
    blockSpacing: 12 * zoom,
    listBullet: body,
    blockquote: body.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    ),
    blockquotePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
    blockquoteDecoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      border: Border(
        left: BorderSide(
          color: Theme.of(context).colorScheme.primary,
          width: 2,
        ),
      ),
    ),
    code: TextStyle(
      fontFamily: 'monospace',
      fontSize: 12 * zoom,
      height: 1.6,
      color: Theme.of(context).colorScheme.onSurface,
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest,
    ),
    codeblockPadding: const EdgeInsets.all(16),
    codeblockDecoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
      borderRadius: BorderRadius.circular(5),
    ),
    tableHead: TextStyle(
      fontSize: 13 * zoom,
      height: 1.5,
      fontWeight: FontWeight.w500,
      color: Theme.of(context).colorScheme.onSurface,
    ),
    tableBody: TextStyle(
      fontSize: 13 * zoom,
      height: 1.5,
      color: Theme.of(context).colorScheme.onSurface,
    ),
    tableCellsPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    tableBorder: TableBorder.all(
      color: Theme.of(context).colorScheme.outlineVariant,
    ),
    horizontalRuleDecoration: BoxDecoration(
      border: Border(
        top: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
      ),
    ),
  );
}
