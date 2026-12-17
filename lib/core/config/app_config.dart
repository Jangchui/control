import 'dart:io';

/// Application-wide network, protocol, and transfer configuration constants.
abstract final class AppConfig {
  static const String appName = 'Control';
  static const int protocolVersion = 1;

  /// mDNS / Bonjour service type advertised on the local network.
  static const String mdnsServiceType = '_control-bridge._tcp.local.';

  /// UDP broadcast/multicast discovery port.
  static const int discoveryPort = 45820;

  /// TCP/TLS control & data channel port.
  static const int transportPort = 45821;

  /// Interval between UDP discovery beacons while advertising.
  static const Duration beaconInterval = Duration(seconds: 2);

  /// Peers not seen within this window are marked stale and pruned.
  static const Duration peerStaleTimeout = Duration(seconds: 10);

  /// Default file chunk payload size (64 KiB).
  static const int fileChunkSizeBytes = 64 * 1024;

  /// Upper bound on a single wire frame to prevent unbounded allocations (16 MiB).
  static const int maxFrameBytes = 16 * 1024 * 1024;

  /// Optional dev-mode device display name override via `CONTROL_DEVICE_NAME`.
  static String? get deviceNameOverride {
    final value = Platform.environment['CONTROL_DEVICE_NAME']?.trim();
    return (value != null && value.isNotEmpty) ? value : null;
  }

  /// Optional dev-mode UDP discovery port override via `CONTROL_DISCOVERY_PORT`.
  static int get effectiveDiscoveryPort =>
      _parsePortEnv('CONTROL_DISCOVERY_PORT') ?? discoveryPort;

  /// Optional dev-mode TCP/TLS port override via `CONTROL_TRANSPORT_PORT`.
  static int get effectiveTransportPort =>
      _parsePortEnv('CONTROL_TRANSPORT_PORT') ?? transportPort;

  /// Optional loopback peer discovery port (`CONTROL_DISCOVERY_PEER_PORT`)
  /// for running Controller and Receiver on the same host without UDP port collisions.
  static int get discoveryPeerPort =>
      _parsePortEnv('CONTROL_DISCOVERY_PEER_PORT') ?? 0;

  static int? _parsePortEnv(String key) {
    final raw = Platform.environment[key]?.trim();
    if (raw == null || raw.isEmpty) return null;
    final parsed = int.tryParse(raw);
    if (parsed == null || parsed <= 0 || parsed > 65535) return null;
    return parsed;
  }
}
