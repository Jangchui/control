import 'package:material_ui/material_ui.dart';

import '../../core/protocol/protocol_message.dart';
import '../../core/state/control_controller.dart';

/// Screen mirroring viewer and Desktop ADB/scrcpy Android control panel.
class MirroringScreen extends StatefulWidget {
  const MirroringScreen({super.key, required this.controller});

  final ControlController controller;

  @override
  State<MirroringScreen> createState() => _MirroringScreenState();
}

class _MirroringScreenState extends State<MirroringScreen> {
  final TextEditingController _adbHostController = TextEditingController();

  @override
  void initState() {
    super.initState();
    if (widget.controller.localPlatform.isDesktop) {
      widget.controller.refreshAdbStatus();
    }
  }

  @override
  void dispose() {
    _adbHostController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final controller = widget.controller;
    final frame = controller.latestMirrorFrame;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Card(
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                height: 260,
                alignment: Alignment.center,
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    colors: [Color(0xFF0B0F19), Color(0xFF162033)],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                ),
                padding: const EdgeInsets.all(12),
                child: _buildStreamPreview(frame, controller.mirroringActive),
              ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Screen Mirroring',
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            controller.receivedMirrorFrames > 0
                                ? '${controller.receivedMirrorFrames} frames'
                                    '${frame != null ? ' · ${frame.width}x${frame.height}' : ''}'
                                : 'Stream Android or iOS screen over LAN',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    FilledButton.icon(
                      onPressed: controller.toggleMirroring,
                      icon: Icon(
                        controller.mirroringActive
                            ? Icons.stop_screen_share
                            : Icons.screen_share,
                        size: 18,
                      ),
                      label: Text(
                        controller.mirroringActive ? 'Stop' : 'Start',
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (controller.localPlatform.isDesktop) ...[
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
                        'ADB / scrcpy',
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'adb ${controller.adbStatus.adbAvailable ? 'ready' : 'missing'} · '
                        'scrcpy ${controller.adbStatus.scrcpyAvailable ? 'ready' : 'missing'}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        tooltip: 'Refresh ADB devices',
                        onPressed: controller.refreshAdbStatus,
                        icon: const Icon(Icons.refresh, size: 18),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _adbHostController,
                          decoration: const InputDecoration(
                            hintText: 'Android IP (port 5555)',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.tonal(
                        onPressed: () {
                          final host = _adbHostController.text.trim();
                          if (host.isNotEmpty) {
                            controller.connectAdbWireless(host);
                          }
                        },
                        child: const Text('Connect'),
                      ),
                    ],
                  ),
                  if (controller.adbStatus.scrcpyAvailable ||
                      controller.adbDevices.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton.icon(
                          onPressed: controller.adbStatus.scrcpyAvailable
                              ? () => controller.launchScrcpy(
                                    serial: controller.adbDevices.isNotEmpty
                                        ? controller.adbDevices.first.serial
                                        : null,
                                  )
                              : null,
                          icon: const Icon(Icons.open_in_new, size: 18),
                          label: const Text('Launch scrcpy'),
                        ),
                        for (final dev in controller.adbDevices)
                          ActionChip(
                            label: Text(
                              '${dev.model ?? dev.serial} (${dev.state})',
                            ),
                            onPressed: controller.adbStatus.scrcpyAvailable
                                ? () =>
                                    controller.launchScrcpy(serial: dev.serial)
                                : null,
                          ),
                      ],
                    ),
                  ],
                  if (controller.adbStatusMessage != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      controller.adbStatusMessage!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildStreamPreview(ScreenVideoFrame? frame, bool active) {
    if (frame != null && frame.codec == VideoCodecKind.jpeg) {
      return Image.memory(
        frame.bytes,
        fit: BoxFit.contain,
        gaplessPlayback: true,
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          active ? Icons.cast_connected : Icons.cast,
          size: 44,
          color: active ? const Color(0xFF2DD4BF) : const Color(0xFF94A3B8),
        ),
        const SizedBox(height: 10),
        Text(
          frame != null
              ? 'Receiving ${frame.codec.name.toUpperCase()} stream '
                  '(${frame.width}x${frame.height}, ${frame.bytes.length} B)'
              : active
                  ? 'Mirror stream active — awaiting video frames'
                  : 'No active screen stream',
          style: TextStyle(
            color: active ? const Color(0xFFF8FAFC) : const Color(0xFF94A3B8),
          ),
        ),
      ],
    );
  }
}
