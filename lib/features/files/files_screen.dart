import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/transfer.dart';
import '../../core/state/control_controller.dart';

/// Chunked LAN file transfer queue, picker, and controls screen.
class FilesScreen extends StatelessWidget {
  const FilesScreen({super.key, required this.controller});

  final ControlController controller;

  @override
  Widget build(BuildContext context) {
    final transfers = controller.transfers;
    final scheme = Theme.of(context).colorScheme;
    final hasFinished = transfers.any(
      (item) =>
          item.status == TransferStatus.completed ||
          item.status == TransferStatus.failed ||
          item.status == TransferStatus.cancelled ||
          item.status == TransferStatus.rejected,
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          controller.isConnected
                              ? 'Ready to send to ${controller.activePeer?.deviceName ?? 'Peer'}'
                              : 'Connect to a device to transfer files',
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                      ),
                      const SizedBox(width: 12),
                      if (hasFinished) ...[
                        TextButton(
                          onPressed: controller.clearCompletedTransfers,
                          child: const Text('Clear Done'),
                        ),
                        const SizedBox(width: 4),
                      ],
                      FilledButton.icon(
                        onPressed: () => _pickAndSendFiles(context),
                        icon: const Icon(Icons.upload_file, size: 18),
                        label: const Text('Send Files'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: const Text('Auto-accept incoming files'),
                    value: controller.autoAcceptFiles,
                    onChanged: controller.setAutoAcceptFiles,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Expanded(
            child: transfers.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.folder_open_outlined,
                          size: 36,
                          color: scheme.onSurfaceVariant,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'No file transfers in queue yet.',
                          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                        ),
                      ],
                    ),
                  )
                : ListView.separated(
                    itemCount: transfers.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (context, index) {
                      return _TransferTile(
                        item: transfers[index],
                        controller: controller,
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Future<void> _pickAndSendFiles(BuildContext context) async {
    try {
      final pickedFiles = await FilePicker.pickFiles();
      if (pickedFiles.isEmpty) return;
      for (final picked in pickedFiles) {
        final path = picked.path;
        if (path != null) {
          await controller.sendFile(File(path));
        }
      }
      return;
    } on MissingPluginException {
      // Fallback for platforms/tests without native file_picker registration.
    } on UnimplementedError {
      // Fallback below.
    }

    if (!context.mounted) return;
    await _showManualPathDialog(context);
  }

  Future<void> _showManualPathDialog(BuildContext context) async {
    final pathController = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Send File by Path'),
        content: TextField(
          controller: pathController,
          decoration: const InputDecoration(
            labelText: 'Local file path',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Send'),
          ),
        ],
      ),
    );

    final path = pathController.text.trim();
    pathController.dispose();

    if (confirmed == true && path.isNotEmpty) {
      final file = File(path);
      if (await file.exists()) {
        await controller.sendFile(file);
      }
    }
  }
}

class _TransferTile extends StatelessWidget {
  const _TransferTile({required this.item, required this.controller});

  final FileTransferItem item;
  final ControlController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isSend = item.direction == TransferDirection.send;
    final statusColor = switch (item.status) {
      TransferStatus.completed => scheme.secondary,
      TransferStatus.failed || TransferStatus.cancelled || TransferStatus.rejected =>
        scheme.error,
      TransferStatus.active => scheme.primary,
      _ => scheme.onSurfaceVariant,
    };

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: isSend
                        ? scheme.primaryContainer
                        : scheme.tertiaryContainer,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(
                    isSend ? Icons.arrow_upward : Icons.arrow_downward,
                    size: 16,
                    color: isSend
                        ? scheme.onPrimaryContainer
                        : scheme.onTertiaryContainer,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    item.fileName,
                    style: theme.textTheme.titleSmall,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Text(
                  item.status.name.toUpperCase(),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: statusColor,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: item.progress,
                minHeight: 6,
                color: statusColor,
                backgroundColor: scheme.surfaceContainerHighest,
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Text(item.formattedProgress, style: theme.textTheme.bodySmall),
                const Spacer(),
                if (item.canAcceptOrReject) ...[
                  TextButton(
                    onPressed: () =>
                        controller.rejectFileTransfer(item.transferId),
                    child: const Text('Reject'),
                  ),
                  FilledButton.tonal(
                    onPressed: () =>
                        controller.acceptFileTransfer(item.transferId),
                    child: const Text('Accept'),
                  ),
                ],
                if (item.canPause)
                  IconButton(
                    tooltip: 'Pause',
                    onPressed: () =>
                        controller.pauseFileTransfer(item.transferId),
                    icon: const Icon(Icons.pause),
                  ),
                if (item.canResume)
                  IconButton(
                    tooltip: 'Resume',
                    onPressed: () =>
                        controller.resumeFileTransfer(item.transferId),
                    icon: const Icon(Icons.play_arrow),
                  ),
                if (item.canCancel)
                  IconButton(
                    tooltip: 'Cancel',
                    onPressed: () =>
                        controller.cancelFileTransfer(item.transferId),
                    icon: const Icon(Icons.close),
                  ),
              ],
            ),
            if (item.status == TransferStatus.completed &&
                item.direction == TransferDirection.receive &&
                item.localPath != null)
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Saved: ${item.localPath}',
                      style: theme.textTheme.bodySmall,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (controller.localPlatform.isDesktop)
                    TextButton.icon(
                      onPressed: () =>
                          controller.openFileLocation(item.localPath!),
                      icon: const Icon(Icons.folder_open, size: 16),
                      label: const Text('Open Folder'),
                    ),
                ],
              ),
            if (item.errorMessage != null)
              Text(
                item.errorMessage!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
