import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/session_log.dart';
import '../../core/state/control_controller.dart';

/// Clipboard sync, media transport controls, volume/brightness, notifications,
/// and Receiver session activity log.
class SyncScreen extends StatefulWidget {
  const SyncScreen({super.key, required this.controller});

  final ControlController controller;

  @override
  State<SyncScreen> createState() => _SyncScreenState();
}

class _SyncScreenState extends State<SyncScreen> {
  SessionLogCategory? _selectedCategory;

  Color _categoryColor(SessionLogCategory category, ColorScheme scheme) =>
      switch (category) {
        SessionLogCategory.security => scheme.secondary,
        SessionLogCategory.input => scheme.primary,
        SessionLogCategory.sync => scheme.tertiary,
        SessionLogCategory.file => const Color(0xFF6366F1),
        SessionLogCategory.mirror => const Color(0xFFF59E0B),
        SessionLogCategory.session => scheme.onSurfaceVariant,
      };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final controller = widget.controller;
    final perms = controller.permissions;
    final allLogs = controller.sessionLogs;
    final filteredLogs = _selectedCategory == null
        ? allLogs
        : allLogs
            .where((entry) => entry.category == _selectedCategory)
            .toList(growable: false);

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        if (controller.isReceiverRole) ...[
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        'Receiver Session Log (${filteredLogs.length})',
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        tooltip: 'Copy session log',
                        onPressed: allLogs.isEmpty
                            ? null
                            : () async {
                                await Clipboard.setData(
                                  ClipboardData(
                                    text: controller.formatSessionLogs(),
                                  ),
                                );
                                if (!context.mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text('Session log copied'),
                                  ),
                                );
                              },
                        icon: const Icon(Icons.copy, size: 18),
                      ),
                      TextButton(
                        onPressed: allLogs.isEmpty
                            ? null
                            : controller.clearSessionLogs,
                        child: const Text('Clear'),
                      ),
                    ],
                  ),
                  if (controller.sessionLogFilePath != null)
                    Text(
                      controller.sessionLogFilePath!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  const SizedBox(height: 10),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: FilterChip(
                            label: const Text('All'),
                            selected: _selectedCategory == null,
                            onSelected: (_) =>
                                setState(() => _selectedCategory = null),
                          ),
                        ),
                        for (final cat in SessionLogCategory.values)
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: FilterChip(
                              avatar: Container(
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: _categoryColor(cat, scheme),
                                ),
                              ),
                              label: Text(cat.label),
                              selected: _selectedCategory == cat,
                              onSelected: (_) => setState(() {
                                _selectedCategory =
                                    _selectedCategory == cat ? null : cat;
                              }),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (filteredLogs.isEmpty)
                    Text(
                      'No session commands logged yet.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    )
                  else
                    Container(
                      constraints: const BoxConstraints(maxHeight: 240),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: ListView.separated(
                        shrinkWrap: true,
                        padding: const EdgeInsets.all(10),
                        itemCount: filteredLogs.length,
                        separatorBuilder: (_, __) => const Divider(height: 8),
                        itemBuilder: (context, index) {
                          final entry = filteredLogs[index];
                          return Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Container(
                                width: 6,
                                height: 6,
                                margin: const EdgeInsets.only(top: 6, right: 8),
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: _categoryColor(entry.category, scheme),
                                ),
                              ),
                              Expanded(
                                child: SelectableText(
                                  entry.formatLine(),
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    fontFamily: 'monospace',
                                  ),
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      'Clipboard Sync',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const Spacer(),
                    Switch(
                      value: controller.clipboardAutoSync,
                      onChanged: controller.setClipboardAutoSync,
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  controller.sharedClipboardText.isEmpty
                      ? 'No synced clipboard text yet.'
                      : controller.sharedClipboardText,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton.tonalIcon(
                  onPressed: controller.pushLocalClipboard,
                  icon: const Icon(Icons.content_paste_go, size: 18),
                  label: const Text('Push Clipboard'),
                ),
                if (controller.clipboardHistory.isNotEmpty) ...[
                  const Divider(),
                  Row(
                    children: [
                      Text(
                        'Recent Clipboard (${controller.clipboardHistory.length})',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const Spacer(),
                      TextButton(
                        onPressed: controller.clearClipboardHistory,
                        child: const Text('Clear'),
                      ),
                    ],
                  ),
                  for (final item in controller.clipboardHistory.take(5))
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        item,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall,
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Copy',
                            icon: const Icon(Icons.copy, size: 16),
                            onPressed: () => Clipboard.setData(
                              ClipboardData(text: item),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Re-push to peer',
                            icon: const Icon(Icons.send, size: 16),
                            onPressed: () => controller.pushClipboardText(item),
                          ),
                        ],
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Media & Device',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 12),
                Center(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      IconButton.filledTonal(
                        tooltip: 'Previous',
                        onPressed: () =>
                            controller.sendMediaCommand('previous'),
                        icon: const Icon(Icons.skip_previous),
                      ),
                      IconButton.filled(
                        tooltip: 'Play / Pause',
                        onPressed: () =>
                            controller.sendMediaCommand('playPause'),
                        icon: const Icon(Icons.play_arrow),
                      ),
                      IconButton.filledTonal(
                        tooltip: 'Stop',
                        onPressed: () => controller.sendMediaCommand('stop'),
                        icon: const Icon(Icons.stop),
                      ),
                      IconButton.filledTonal(
                        tooltip: 'Next',
                        onPressed: () => controller.sendMediaCommand('next'),
                        icon: const Icon(Icons.skip_next),
                      ),
                      IconButton.filledTonal(
                        tooltip: 'Volume Down',
                        onPressed: () =>
                            controller.sendMediaCommand('volumeDown'),
                        icon: const Icon(Icons.volume_down),
                      ),
                      IconButton.filledTonal(
                        tooltip: 'Mute',
                        onPressed: () => controller.sendMediaCommand('mute'),
                        icon: const Icon(Icons.volume_off),
                      ),
                      IconButton.filledTonal(
                        tooltip: 'Volume Up',
                        onPressed: () =>
                            controller.sendMediaCommand('volumeUp'),
                        icon: const Icon(Icons.volume_up),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    const SizedBox(width: 72, child: Text('Volume')),
                    Expanded(
                      child: Slider(
                        value: controller.remoteVolume,
                        onChanged: controller.setRemoteVolume,
                      ),
                    ),
                    SizedBox(
                      width: 40,
                      child: Text(
                        '${(controller.remoteVolume * 100).round()}%',
                        textAlign: TextAlign.end,
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                  ],
                ),
                Row(
                  children: [
                    const SizedBox(width: 72, child: Text('Brightness')),
                    Expanded(
                      child: Slider(
                        value: controller.remoteBrightness,
                        onChanged: controller.setRemoteBrightness,
                      ),
                    ),
                    SizedBox(
                      width: 40,
                      child: Text(
                        '${(controller.remoteBrightness * 100).round()}%',
                        textAlign: TextAlign.end,
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      'Notifications',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const Spacer(),
                    if (controller.recentNotifications.isNotEmpty)
                      TextButton(
                        onPressed: controller.clearNotifications,
                        child: const Text('Clear'),
                      ),
                    if (!perms.localNetworkGranted || !perms.notificationsGranted)
                      TextButton(
                        onPressed: controller.requestRuntimePermissions,
                        child: const Text('Grant Permissions'),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                if (controller.recentNotifications.isEmpty)
                  Text(
                    'No forwarded notifications yet.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  )
                else
                  for (final note in controller.recentNotifications)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Text(note),
                    ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
