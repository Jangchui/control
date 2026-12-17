import 'package:material_ui/material_ui.dart';

import '../../core/crypto/identity_service.dart';
import '../../core/crypto/identity_store.dart';
import '../../core/models/device.dart';
import '../../core/state/control_controller.dart';
import 'qr_code_widget.dart';
import 'qr_scanner_screen.dart';

/// Role-aware Devices & Pairing hub:
/// - Desktop (Receiver): displays inline Pairing QR, PIN, LAN IPs, and trusted controllers.
/// - Mobile (Controller): provides camera QR scanner, auto-reconnect, and nearby receivers.
class DevicesScreen extends StatelessWidget {
  const DevicesScreen({super.key, required this.controller});

  final ControlController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final peers = controller.discoveredPeers;
    final trusted = controller.trustedPeers;
    final diag = controller.diagnostics;
    final isReceiver = controller.isReceiverRole;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [
                            scheme.primaryContainer,
                            scheme.tertiaryContainer,
                          ],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        ),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(
                        isReceiver ? Icons.computer : Icons.smartphone,
                        size: 22,
                        color: scheme.onPrimaryContainer,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            controller.localDeviceName,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Row(
                            children: [
                              Text(
                                '${controller.localPlatform.displayLabel} · ',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                              Text(
                                controller.servicesRunning
                                    ? 'Active'
                                    : 'Offline',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: controller.servicesRunning
                                      ? scheme.secondary
                                      : scheme.onSurfaceVariant,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    if (isReceiver)
                      TextButton.icon(
                        onPressed: controller.rotatePairingPin,
                        icon: const Icon(Icons.refresh, size: 18),
                        label: const Text('New PIN'),
                      ),
                  ],
                ),
                const Divider(),
                if (isReceiver) ...[
                  Center(
                    child: Column(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: scheme.primary.withValues(alpha: 0.35),
                              width: 1.5,
                            ),
                          ),
                          child: QrCodeWidget(
                            data: controller.buildPairingPayload().encode(),
                            size: 180,
                            foregroundColor: const Color(0xFF0F172A),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'Scan this QR code from your phone once to pair',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 14),
                        Wrap(
                          spacing: 10,
                          runSpacing: 8,
                          alignment: WrapAlignment.center,
                          children: [
                            _InfoChip(
                              label: 'PIN',
                              value: controller.pairingPin,
                              highlighted: true,
                            ),
                            _InfoChip(
                              label: 'Fingerprint',
                              value: controller.formattedFingerprint,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ] else ...[
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: () => _scanQrCode(context),
                          icon: const Icon(Icons.qr_code_scanner, size: 18),
                          label: const Text('Scan Receiver QR'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      OutlinedButton.icon(
                        onPressed: () => _showManualPairDialog(context),
                        icon: const Icon(Icons.link, size: 18),
                        label: const Text('Pair by IP'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: const Text('Auto-connect on same Wi-Fi'),
                    value: controller.autoReconnectEnabled,
                    onChanged: controller.setAutoReconnectEnabled,
                  ),
                ],
                Theme(
                  data: theme.copyWith(dividerColor: Colors.transparent),
                  child: ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    childrenPadding: const EdgeInsets.only(bottom: 4),
                    title: Text(
                      'Connection options',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    children: [
                      if (!isReceiver) ...[
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          title: const Text('Run in background when connected'),
                          value: controller.backgroundKeepAlive,
                          onChanged: controller.setBackgroundKeepAlive,
                        ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          title: const Text('Bluetooth fallback'),
                          value: controller.bluetoothFallbackEnabled,
                          onChanged: controller.setBluetoothFallbackEnabled,
                        ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          title: const Text('Sync phone volume & media keys'),
                          value: controller.syncHardwareVolumeAndMedia,
                          onChanged: controller.setSyncHardwareVolumeAndMedia,
                        ),
                      ],
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: const Text('Stealth mode (paired-only)'),
                        value: controller.stealthMode,
                        onChanged: controller.setStealthMode,
                      ),
                      if (!isReceiver)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: _InfoChip(
                              label: 'Fingerprint',
                              value: controller.formattedFingerprint,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (controller.recoveryState ==
                    ConnectionRecoveryState.waitingForSameWifi) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Waiting for ${controller.waitingWifiName ?? 'paired Wi-Fi'}...',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.primary,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ] else if (controller.recoveryState ==
                    ConnectionRecoveryState.connectedBluetooth) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Connected over Bluetooth fallback',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.primary,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
                if (controller.startupError != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    controller.startupError!,
                    style: TextStyle(color: scheme.error),
                  ),
                ],
                if (controller.pairingError != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    controller.pairingError!,
                    style: TextStyle(color: scheme.error),
                  ),
                ],
              ],
            ),
          ),
        ),
        if (trusted.isNotEmpty) ...[
          const SizedBox(height: 20),
          Text(
            isReceiver ? 'Paired Controllers' : 'Paired Receivers',
            style: theme.textTheme.titleSmall?.copyWith(
              color: scheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          for (final record in trusted) ...[
            _TrustedPeerCard(
              record: record,
              controller: controller,
              isReceiver: isReceiver,
            ),
            const SizedBox(height: 8),
          ],
        ],
        if (!isReceiver) ...[
          const SizedBox(height: 20),
          Text(
            'Nearby Receivers',
            style: theme.textTheme.titleSmall?.copyWith(
              color: scheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          if (peers.isEmpty)
            Card(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 28,
                ),
                child: Column(
                  children: [
                    Icon(
                      Icons.wifi_find,
                      size: 32,
                      color: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Searching on local Wi-Fi...',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            )
          else
            for (final peer in peers) ...[
              _PeerCard(
                peer: peer,
                controller: controller,
                onPairPressed: () => _showPinVerifyDialog(context, peer),
              ),
              const SizedBox(height: 8),
            ],
        ],
        const SizedBox(height: 12),
        Card(
          child: Theme(
            data: theme.copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              tilePadding: const EdgeInsets.symmetric(horizontal: 16),
              childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
              leading: const Icon(Icons.network_check, size: 20),
              title: Text('LAN Diagnostics', style: theme.textTheme.titleSmall),
              trailing: IconButton(
                tooltip: 'Refresh diagnostics',
                onPressed: controller.refreshDiagnostics,
                icon: const Icon(Icons.refresh, size: 18),
              ),
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'IPs: ${diag.localAddresses.isEmpty ? 'None' : diag.localAddresses.join(', ')}\n'
                    'UDP: ${diag.udpDiscoveryActive ? 'ON' : 'OFF'} · '
                    'mDNS: ${diag.mdnsActive ? 'ON' : 'OFF'} · '
                    'TLS: ${diag.tlsPort ?? '-'}\n'
                    'Wi-Fi: ${diag.wifiConnected ? (diag.wifiName ?? 'Connected') : 'Disconnected'} · '
                    'Bluetooth: ${controller.bluetoothStatus.supported ? (controller.bluetoothStatus.enabled ? (controller.bluetoothConnected ? 'Connected' : 'Ready') : 'Off') : 'Unavailable'}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                if (diag.warning != null) ...[
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      diag.warning!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.error,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _scanQrCode(BuildContext context) async {
    final payload = await Navigator.of(context).push<PairingPayload>(
      MaterialPageRoute(builder: (_) => const QrScannerScreen()),
    );
    if (payload != null) {
      await controller.pairFromQrPayload(payload);
    }
  }

  Future<void> _showPinVerifyDialog(
    BuildContext context,
    PeerDevice peer,
  ) async {
    final pinController = TextEditingController();
    final pin = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Pair with ${peer.deviceName}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Verify TLS fingerprint:\n${IdentityService.formatShortFingerprint(peer.certFingerprint)}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: pinController,
              keyboardType: TextInputType.number,
              maxLength: 6,
              decoration: const InputDecoration(
                labelText: '6-digit PIN shown on receiver',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(context).pop(pinController.text.trim()),
            child: const Text('Verify & Pair'),
          ),
        ],
      ),
    );
    pinController.dispose();

    if (pin != null && pin.isNotEmpty) {
      await controller.pairWithPeer(peer: peer, pin: pin);
    }
  }

  Future<void> _showManualPairDialog(BuildContext context) async {
    final hostController = TextEditingController();
    final portController = TextEditingController(text: '45821');
    final pinController = TextEditingController();
    final qrJsonController = TextEditingController();

    final submitted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Pair by IP or QR JSON'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: hostController,
                decoration: const InputDecoration(
                  labelText: 'Receiver LAN IP (e.g. 192.168.1.42)',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: portController,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'TLS Port',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: pinController,
                keyboardType: TextInputType.number,
                maxLength: 6,
                decoration: const InputDecoration(
                  labelText: '6-digit Pairing PIN',
                  border: OutlineInputBorder(),
                ),
              ),
              const Divider(),
              TextField(
                controller: qrJsonController,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Or paste Receiver QR JSON payload',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Pair'),
          ),
        ],
      ),
    );

    if (submitted == true) {
      final rawQr = qrJsonController.text.trim();
      if (rawQr.isNotEmpty) {
        try {
          final parsed = PairingPayload.decode(rawQr);
          await controller.pairFromQrPayload(parsed);
        } on FormatException {
          // Ignore invalid pasted QR JSON.
        }
      } else if (hostController.text.trim().isNotEmpty &&
          pinController.text.trim().isNotEmpty) {
        final port = int.tryParse(portController.text.trim()) ?? 45821;
        await controller.pairManualAddress(
          host: hostController.text.trim(),
          port: port,
          pin: pinController.text.trim(),
        );
      }
    }

    hostController.dispose();
    portController.dispose();
    pinController.dispose();
    qrJsonController.dispose();
  }
}

class _InfoChip extends StatelessWidget {
  const _InfoChip({
    required this.label,
    required this.value,
    this.highlighted = false,
  });

  final String label;
  final String value;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: highlighted
            ? scheme.primaryContainer
            : scheme.surfaceContainerHighest.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$label ',
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: highlighted
                      ? scheme.onPrimaryContainer
                      : scheme.onSurfaceVariant,
                ),
          ),
          SelectableText(
            value,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  fontFamily: 'monospace',
                  fontWeight: FontWeight.w600,
                  color: highlighted ? scheme.onPrimaryContainer : null,
                ),
          ),
        ],
      ),
    );
  }
}

class _PeerCard extends StatelessWidget {
  const _PeerCard({
    required this.peer,
    required this.controller,
    required this.onPairPressed,
  });

  final PeerDevice peer;
  final ControlController controller;
  final VoidCallback onPairPressed;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: ListTile(
        leading: Icon(
          peer.platform.isDesktop ? Icons.desktop_windows : Icons.phone_android,
        ),
        title: Text(peer.deviceName),
        subtitle: Text('${peer.platform.displayLabel} · ${peer.address}'),
        trailing: peer.isConnected
            ? OutlinedButton(
                onPressed: controller.disconnect,
                child: const Text('Disconnect'),
              )
            : peer.isPaired
                ? FilledButton(
                    onPressed: () => controller.connectToPeer(peer),
                    child: const Text('Connect'),
                  )
                : FilledButton.tonal(
                    onPressed: onPairPressed,
                    child: const Text('Pair'),
                  ),
      ),
    );
  }
}

class _TrustedPeerCard extends StatelessWidget {
  const _TrustedPeerCard({
    required this.record,
    required this.controller,
    required this.isReceiver,
  });

  final TrustedPeerRecord record;
  final ControlController controller;
  final bool isReceiver;

  @override
  Widget build(BuildContext context) {
    final isThisConnected =
        controller.isConnected && controller.activePeer?.deviceId == record.deviceId;
    final wifiLabel = record.pairedWifiName ?? record.pairedSubnetPrefix;
    final scheme = Theme.of(context).colorScheme;

    return Card(
      shape: isThisConnected
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(
                color: scheme.secondary.withValues(alpha: 0.6),
                width: 1.5,
              ),
            )
          : null,
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: isThisConnected
              ? scheme.secondaryContainer
              : scheme.surfaceContainerHighest,
          foregroundColor: isThisConnected
              ? scheme.onSecondaryContainer
              : scheme.onSurfaceVariant,
          child: Icon(
            isThisConnected ? Icons.lock : Icons.verified_user_outlined,
            size: 20,
          ),
        ),
        title: Text(record.deviceName),
        subtitle: Text(
          '${record.platform.displayLabel} · ${record.lastKnownAddress}'
          '${wifiLabel != null ? ' · $wifiLabel' : ''}',
        ),
        trailing: Wrap(
          spacing: 6,
          children: [
            if (!isReceiver)
              if (isThisConnected)
                OutlinedButton(
                  onPressed: controller.disconnect,
                  child: const Text('Disconnect'),
                )
              else ...[
                FilledButton.tonal(
                  onPressed: () => controller.connectToPeer(
                    PeerDevice(
                      deviceId: record.deviceId,
                      deviceName: record.deviceName,
                      platform: record.platform,
                      address: record.lastKnownAddress,
                      tcpPort: record.lastKnownPort,
                      certFingerprint: record.certFingerprint,
                      capabilities: const {},
                      lastSeen: DateTime.now(),
                      isPaired: true,
                    ),
                  ),
                  child: const Text('Connect'),
                ),
                if (controller.bluetoothStatus.enabled)
                  IconButton(
                    tooltip: 'Connect via Bluetooth',
                    onPressed: () => _connectBluetooth(context),
                    icon: const Icon(Icons.bluetooth, size: 20),
                  ),
              ],
            IconButton(
              tooltip: 'Forget device',
              onPressed: () => controller.unpairDevice(record.deviceId),
              icon: const Icon(Icons.delete_outline, size: 20),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _connectBluetooth(BuildContext context) async {
    if (record.pairedBluetoothAddress != null &&
        record.pairedBluetoothAddress!.isNotEmpty) {
      await controller.connectBluetoothToPeer(record);
      return;
    }
    await controller.refreshBluetoothStatus();
    if (!context.mounted) return;
    final bonded = controller.bluetoothStatus.bondedDevices;
    if (bonded.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Pair this receiver in Android Bluetooth settings first, then tap BT.',
          ),
        ),
      );
      return;
    }
    final chosen = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text('Select Bluetooth for ${record.deviceName}'),
        children: [
          for (final dev in bonded)
            SimpleDialogOption(
              onPressed: () => Navigator.of(ctx).pop(dev.address),
              child: Text('${dev.name} (${dev.address})'),
            ),
        ],
      ),
    );
    if (chosen != null) {
      await controller.connectBluetoothToPeer(record, overrideAddress: chosen);
    }
  }
}
