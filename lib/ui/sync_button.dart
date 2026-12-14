import 'package:flutter/material.dart';
import '../sync/sync_controller.dart';

/// A direct sync action sharing the controller's lock and status with SyncPage.
class SyncButton extends StatelessWidget {
  const SyncButton({
    super.key,
    required this.controller,
    required this.onSynchronized,
    required this.onOpenDetails,
    this.disabled = false,
  });

  final SyncController controller;
  final Future<void> Function() onSynchronized;
  final VoidCallback onOpenDetails;
  final bool disabled;

  Future<void> _synchronize(BuildContext context) async {
    if (disabled || controller.busy || !controller.enabled) return;
    await controller.synchronize();
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          controller.cancelled
              ? controller.status
              : controller.error ?? 'Sync completed successfully.',
        ),
        action: controller.error == null
            ? null
            : SnackBarAction(label: 'Sync details', onPressed: onOpenDetails),
      ),
    );
    await onSynchronized();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      if (!controller.enabled) return const SizedBox.shrink();
      if (controller.canCancel) {
        return IconButton(
          tooltip: 'Cancel sync',
          onPressed: controller.cancelSync,
          icon: const Icon(Icons.stop_circle_outlined),
        );
      }
      final failed = controller.error != null;
      final completed = controller.lastSyncedAt != null;
      final label = controller.busy
          ? 'Sync in progress'
          : failed
          ? 'Sync failed. Retry'
          : completed
          ? 'Synced. Sync again'
          : 'Sync now';
      return IconButton(
        tooltip: label,
        onPressed: disabled || controller.busy
            ? null
            : () => _synchronize(context),
        icon: controller.busy
            ? const SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  semanticsLabel: 'Sync in progress',
                ),
              )
            : Icon(
                failed
                    ? Icons.sync_problem
                    : completed
                    ? Icons.cloud_done_outlined
                    : Icons.sync,
                color: failed ? Theme.of(context).colorScheme.error : null,
              ),
      );
    },
  );
}

class SyncDetails extends StatelessWidget {
  const SyncDetails({super.key, required this.controller});
  final SyncController controller;
  @override
  Widget build(BuildContext context) {
    final last = controller.lastSyncedAt?.toLocal();
    final pending = controller.pendingNotes.toSet();
    final info = [
      if (controller.offline) 'Offline',
      if (controller.totalFiles > 0 && controller.busy)
        'File ${controller.currentFile} / ${controller.totalFiles}',
      if (controller.transferred > 0)
        '${(controller.transferred / 1024).toStringAsFixed(1)} KiB',
      if (last != null)
        'Last sync ${MaterialLocalizations.of(context).formatShortDate(last)} ${TimeOfDay.fromDateTime(last).format(context)}',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (info.isNotEmpty)
          Text(info.join(' · '), style: Theme.of(context).textTheme.bodySmall),
        if (pending.isNotEmpty)
          TextButton.icon(
            icon: const Icon(Icons.cloud_upload_outlined),
            label: Text('Pending files (${pending.length})'),
            onPressed: () async {
              final notes = await controller.repository.list();
              if (!context.mounted) return;
              final names = {for (final n in notes) n.id: n.title};
              await showDialog<void>(
                context: context,
                builder: (c) => SimpleDialog(
                  title: const Text('Pending files'),
                  children: [
                    for (final id in pending)
                      ListTile(title: Text(names[id] ?? 'Removed file')),
                  ],
                ),
              );
            },
          ),
      ],
    );
  }
}
