import 'dart:io';

/// Diagnostic snapshot of local network interfaces and bridge socket state.
class NetworkDiagnosticsSnapshot {
  const NetworkDiagnosticsSnapshot({
    required this.localAddresses,
    required this.udpDiscoveryActive,
    required this.mdnsActive,
    required this.tlsPort,
    this.wifiConnected = true,
    this.wifiName,
    this.subnetPrefixes = const [],
    this.warning,
  });

  final List<String> localAddresses;
  final bool udpDiscoveryActive;
  final bool mdnsActive;
  final int? tlsPort;
  final bool wifiConnected;
  final String? wifiName;
  final List<String> subnetPrefixes;
  final String? warning;

  static const NetworkDiagnosticsSnapshot empty = NetworkDiagnosticsSnapshot(
    localAddresses: [],
    udpDiscoveryActive: false,
    mdnsActive: false,
    tlsPort: null,
  );
}

/// Inspects active LAN interfaces and socket readiness for troubleshooting
/// router AP/client isolation or missing local-network permissions.
class NetworkDiagnostics {
  /// Extracts the `/24` IPv4 subnet prefix (e.g. `192.168.1`) for network matching.
  static String? extractSubnetPrefix(String ipAddress) {
    final parts = ipAddress.trim().split('.');
    if (parts.length != 4) return null;
    for (final p in parts) {
      final n = int.tryParse(p);
      if (n == null || n < 0 || n > 255) return null;
    }
    return '${parts[0]}.${parts[1]}.${parts[2]}';
  }

  Future<NetworkDiagnosticsSnapshot> inspect({
    required bool udpDiscoveryActive,
    required bool mdnsActive,
    required int? tlsPort,
    bool? wifiConnectedOverride,
    String? wifiNameOverride,
  }) async {
    final ips = <String>[];
    final subnets = <String>[];
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          if (!addr.isLoopback && !ips.contains(addr.address)) {
            ips.add(addr.address);
            final subnet = extractSubnetPrefix(addr.address);
            if (subnet != null && !subnets.contains(subnet)) {
              subnets.add(subnet);
            }
          }
        }
      }
    } on SocketException {
      // Interface enumeration failed; report warning below.
    }

    final wifiConnected = wifiConnectedOverride ?? ips.isNotEmpty;
    String? warning;
    if (!wifiConnected || ips.isEmpty) {
      warning =
          'Wi-Fi / LAN interface disconnected. Waiting for the paired network to reconnect.';
    } else if (!udpDiscoveryActive) {
      warning =
          'LAN discovery socket could not bind. Check OS local-network permissions or firewall rules.';
    }

    return NetworkDiagnosticsSnapshot(
      localAddresses: ips,
      udpDiscoveryActive: udpDiscoveryActive,
      mdnsActive: mdnsActive,
      tlsPort: tlsPort,
      wifiConnected: wifiConnected,
      wifiName: wifiNameOverride,
      subnetPrefixes: subnets,
      warning: warning,
    );
  }
}
