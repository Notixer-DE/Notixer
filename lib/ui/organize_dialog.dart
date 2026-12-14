import 'package:flutter/material.dart';
import '../data/catalog.dart';
import '../data/file_gateway.dart';
import '../data/notebook.dart';
import 'busy_progress.dart';
import 'customization.dart';
import 'action_error.dart';

class OrganizeDialog extends StatefulWidget {
  const OrganizeDialog({
    super.key,
    required this.note,
    required this.repository,
  });
  final Notebook note;
  final NotebookRepository repository;
  @override
  State<OrganizeDialog> createState() => _OrganizeDialogState();
}

class _OrganizeDialogState extends State<OrganizeDialog> {
  late String folder =
      widget.repository.catalog.folderName(widget.note.folderId) == null
      ? ''
      : widget.note.folderId!;
  late final tags = TextEditingController(text: widget.note.tags.join(', '));
  late final _availableTags = widget.repository.list().then((notes) {
    final unique = <String, String>{};
    for (final note in notes) {
      for (final tag in note.tags) {
        final value = tag.trim();
        if (value.isNotEmpty) {
          unique.putIfAbsent(value.toLowerCase(), () => value);
        }
      }
    }
    return unique.values.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  });

  Widget _tagSuggestions() => FutureBuilder<List<String>>(
    future: _availableTags,
    builder: (context, snapshot) => ValueListenableBuilder(
      valueListenable: tags,
      builder: (context, value, _) {
        final tagParts = value.text.split(',');
        final entered = tagParts
            .map((part) => part.trim().toLowerCase())
            .toSet();
        final last = tagParts.last.trim().toLowerCase();
        final available = snapshot.data ?? const <String>[];
        final partial =
            last.isNotEmpty &&
            !available.any((tag) => tag.toLowerCase() == last) &&
            available.any((tag) => tag.toLowerCase().startsWith(last));
        return Wrap(
          spacing: 6,
          children: [
            for (final tag
                in available
                    .where(
                      (tag) =>
                          !entered.contains(tag.toLowerCase()) &&
                          (!partial || tag.toLowerCase().startsWith(last)),
                    )
                    .take(8))
              ActionChip(
                label: Text(tag),
                onPressed: () {
                  final values = [...tagParts];
                  if (partial) values.removeLast();
                  final combined = [
                    ...values
                        .map((tag) => tag.trim())
                        .where((tag) => tag.isNotEmpty),
                    tag,
                  ].join(', ');
                  tags.value = TextEditingValue(
                    text: combined,
                    selection: TextSelection.collapsed(offset: combined.length),
                  );
                },
              ),
          ],
        );
      },
    ),
  );
  @override
  void dispose() {
    tags.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('Folder and tags'),
    content: SizedBox(
      width: 380,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _FolderField(
            folders: widget.repository.catalog.folders,
            initial: widget.repository.catalog.folderName(folder) == null
                ? ''
                : folder,
            onChanged: (value) => folder = value!,
          ),
          const SizedBox(height: 16),
          TextField(
            controller: tags,
            decoration: const InputDecoration(
              labelText: 'Tags',
              helperText: 'Separate with commas, e.g. Maths, Exam',
            ),
            maxLines: 2,
          ),
          _tagSuggestions(),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () {
          final unique = <String, String>{};
          for (final t in tags.text.split(',')) {
            final value = t.trim();
            if (value.isNotEmpty) {
              unique.putIfAbsent(value.toLowerCase(), () => value);
            }
          }
          Navigator.pop(
            context,
            widget.note.copy(
              folderId: folder.isEmpty ? null : folder,
              folderName: widget.repository.catalog.folderName(folder),
              clearFolder: folder.isEmpty,
              tags: unique.values.toList(),
            ),
          );
        },
        child: const Text('Save'),
      ),
    ],
  );
}

Future<String?> pickMoveFolder(BuildContext context, List<NoteFolder> folders) {
  String? target;
  return showDialog<String>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        scrollable: true,
        title: const Text('Move selected files'),
        content: SizedBox(
          width: 380,
          child: _FolderField(
            folders: folders,
            onChanged: (value) => setState(() => target = value),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: target == null
                ? null
                : () => Navigator.pop(context, target),
            child: const Text('Move'),
          ),
        ],
      ),
    ),
  );
}

class _FolderField extends StatelessWidget {
  const _FolderField({
    required this.folders,
    required this.onChanged,
    this.initial,
  });

  final List<NoteFolder> folders;
  final ValueChanged<String?> onChanged;
  final String? initial;

  @override
  Widget build(BuildContext context) => DropdownButtonFormField<String>(
    isExpanded: true,
    initialValue: initial,
    decoration: const InputDecoration(labelText: 'Folder'),
    items: [
      const DropdownMenuItem(value: '', child: Text('Unfiled')),
      for (final folder in folders)
        DropdownMenuItem(
          value: folder.id,
          child: Text(
            folder.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
    ],
    onChanged: onChanged,
  );
}

class FolderManager extends StatefulWidget {
  const FolderManager({super.key, required this.repository});
  final NotebookRepository repository;
  @override
  State<FolderManager> createState() => _FolderManagerState();
}

class _FolderManagerState extends State<FolderManager> {
  bool busy = false;
  String? error;
  Future<String?> _name(String initial) async {
    final form = GlobalKey<FormState>();
    var name = initial;
    return showDialog<String>(
      context: context,
      builder: (context) {
        void submit() {
          if (form.currentState!.validate()) {
            Navigator.pop(context, name.trim());
          }
        }

        return AlertDialog(
          scrollable: true,
          title: Text(initial.isEmpty ? 'Create folder' : 'Rename folder'),
          content: Form(
            key: form,
            child: TextFormField(
              initialValue: initial,
              onChanged: (value) => name = value,
              onFieldSubmitted: (_) => submit(),
              autofocus: true,
              maxLength: 80,
              validator: (value) => value == null || value.trim().isEmpty
                  ? 'Please enter a folder name.'
                  : null,
              decoration: const InputDecoration(labelText: 'Folder name'),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(onPressed: submit, child: const Text('Save')),
          ],
        );
      },
    );
  }

  Future<void> run(Future<void> Function() operation) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await operation();
    } catch (e) {
      if (mounted) setState(() => error = actionErrorMessage(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _delete(String id) async {
    final notes = (await widget.repository.list())
        .where((n) => n.folderId == id)
        .toList();
    if (!mounted) return;
    final answer = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Delete folder?'),
        content: Text(
          notes.length == 1
              ? 'One file will be moved to “Unfiled”. The file is preserved.'
              : '${notes.length} files will be moved to “Unfiled”. The files are preserved.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete folder'),
          ),
        ],
      ),
    );
    if (answer != true || !mounted) return;
    if (!await FileGateway.prepareClose()) {
      throw const FormatException('Could not save open files.');
    }
    final current = (await widget.repository.list()).where(
      (note) => note.folderId == id,
    );
    // Retain the folder if any document cannot be moved; never remove notes.
    for (final n in current) {
      await widget.repository.save(
        n.copy(clearFolder: true),
        await widget.repository.load(n.id),
      );
    }
    await widget.repository.catalog.removeFolder(id);
    await FileGateway.refreshOpenDocuments?.call();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy,
    child: Dialog(
      child: SizedBox(
        width: 480,
        height: MediaQuery.sizeOf(context).height * .7,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 16),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Manage folders',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: busy ? null : () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            BusyProgress(busy: busy),
            if (error != null)
              Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            Expanded(
              child: ListenableBuilder(
                listenable: widget.repository.catalog,
                builder: (context, _) => ListView(
                  children: [
                    for (final folder in widget.repository.catalog.folders)
                      ListTile(
                        leading: IconButton(
                          tooltip: 'Folder style',
                          onPressed: busy
                              ? null
                              : () => run(
                                  () => styleFolder(
                                    context,
                                    widget
                                        .repository
                                        .catalog
                                        .displayPreferences,
                                    folder.id,
                                  ),
                                ),
                          icon: folderSymbol(
                            widget.repository.catalog.displayPreferences,
                            folder.id,
                          ),
                        ),
                        title: Text(folder.name),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: 'Rename folder',
                              onPressed: busy
                                  ? null
                                  : () => run(() async {
                                      final name = await _name(folder.name);
                                      if (name != null) {
                                        await widget.repository.catalog
                                            .renameFolder(folder.id, name);
                                      }
                                    }),
                              icon: const Icon(Icons.edit_outlined),
                            ),
                            IconButton(
                              tooltip: 'Delete folder',
                              onPressed: busy
                                  ? null
                                  : () => run(() => _delete(folder.id)),
                              icon: const Icon(Icons.delete_outline),
                            ),
                          ],
                        ),
                      ),
                    if (widget.repository.catalog.folders.isEmpty)
                      const Padding(
                        padding: EdgeInsets.all(24),
                        child: Text(
                          'No folders yet. Create a folder, for example for a subject.',
                        ),
                      ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: FilledButton.icon(
                onPressed: busy
                    ? null
                    : () => run(() async {
                        final name = await _name('');
                        if (name != null) {
                          await widget.repository.catalog.ensureFolder(name);
                        }
                      }),
                icon: const Icon(Icons.create_new_folder_outlined),
                label: const Text('Create folder'),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
