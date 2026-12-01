import 'package:flutter/material.dart';

import '../data/flashcard_profile.dart';
import '../data/flashcard_profile_library.dart';
import 'flashcard_profile_dialog.dart';

class FlashcardProfilesPage extends StatefulWidget {
  const FlashcardProfilesPage({super.key, required this.library});

  final FlashcardProfileLibrary library;

  @override
  State<FlashcardProfilesPage> createState() => _FlashcardProfilesPageState();
}

class _FlashcardProfilesPageState extends State<FlashcardProfilesPage> {
  late final _ready = widget.library.load();
  bool _busy = false;

  Future<void> _change(FlashcardProfile profile, String action) async {
    if (_busy) return;
    try {
      switch (action) {
        case 'default':
          setState(() => _busy = true);
          await widget.library.setDefault(profile);
        case 'remove':
          final approved = await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: Text('Delete ${profile.name}?'),
              content: const Text(
                'Existing decks keep their applied profile settings.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('Delete'),
                ),
              ],
            ),
          );
          if (approved != true || !mounted) return;
          setState(() => _busy = true);
          await widget.library.remove(profile);
        case 'edit' || 'duplicate' || 'new':
          final suggested = switch (action) {
            'duplicate' =>
              '${profile.name.substring(0, profile.name.length.clamp(0, 74))} copy',
            'new' => 'New profile',
            _ => null,
          };
          final chosen = await showFlashcardProfile(
            context,
            profile,
            suggestedName: suggested,
          );
          if (chosen == null || !mounted) return;
          setState(() => _busy = true);
          await widget.library.save(
            chosen,
            previous: action == 'edit'
                ? FlashcardProfileLibrary.key(profile)
                : null,
          );
      }
    } on FormatException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.message)));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not save your learning profiles.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Study & Flashcards')),
    body: FutureBuilder(
      future: _ready,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        final profiles = widget.library.profiles;
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView.builder(
              itemCount: profiles.length + 1,
              padding: const EdgeInsets.all(16),
              itemBuilder: (context, index) {
                if (index == 0) {
                  return ListTile(
                    title: const Text('Add a learning profile'),
                    leading: const Icon(Icons.add),
                    onTap: _busy
                        ? null
                        : () => _change(FlashcardProfile.standard, 'new'),
                  );
                }
                final profile = profiles[index - 1];
                final isDefault = identical(
                  widget.library.defaultProfile,
                  profile,
                );
                return ListTile(
                  title: Text(profile.name),
                  subtitle: Text(
                    isDefault
                        ? 'Default for new decks'
                        : '${profile.newPerDay} new cards per day',
                  ),
                  trailing: PopupMenuButton<String>(
                    tooltip: 'Actions for ${profile.name}',
                    enabled: !_busy,
                    onSelected: (action) => _change(profile, action),
                    itemBuilder: (_) => [
                      if (!isDefault)
                        const PopupMenuItem(
                          value: 'default',
                          child: Text('Set as default'),
                        ),
                      if (index > 1)
                        const PopupMenuItem(
                          value: 'edit',
                          child: Text('Edit profile'),
                        ),
                      const PopupMenuItem(
                        value: 'duplicate',
                        child: Text('Duplicate profile'),
                      ),
                      if (index > 1)
                        const PopupMenuItem(
                          value: 'remove',
                          child: Text('Delete profile'),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
        );
      },
    ),
  );
}
