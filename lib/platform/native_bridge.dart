import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Permission status snapshot returned by the native OS channel.
class NativePermissionStatus {
  const NativePermissionStatus({
    required this.localNetworkGranted,
    required this.accessibilityGranted,
    required this.notificationsGranted,
    required this.screenCaptureReady,
    this.bluetoothGranted = false,
  });

  final bool localNetworkGranted;
  final bool accessibilityGranted;
  final bool notificationsGranted;
  final bool screenCaptureReady;
  final bool bluetoothGranted;

  static const NativePermissionStatus uninitialized = NativePermissionStatus(
    localNetworkGranted: true,
    accessibilityGranted: false,
    notificationsGranted: false,
    screenCaptureReady: false,
    bluetoothGranted: false,
  );
}

/// Snapshot of the current OS Wi-Fi connection reported by native callbacks.
class WifiStateSnapshot {
  const WifiStateSnapshot({
    required this.connected,
    this.ssid,
  });

  final bool connected;
  final String? ssid;
}

/// Hardware volume rocker or media key event forwarded from the phone OS.
class HardwareControlEvent {
  const HardwareControlEvent({
    required this.type,
    required this.action,
    this.level,
  });

  /// `'volume'` or `'media'`.
  final String type;

  /// `'volumeUp'`, `'volumeDown'`, `'mute'`, `'playPause'`, `'next'`,
  /// `'previous'`, or `'stop'`.
  final String action;

  /// Optional normalized local volume level (`0.0` - `1.0`).
  final double? level;
}

/// Typed platform channel contract bridging Dart protocol handlers to native
/// OS APIs (Windows SendInput, macOS CGEventPost, Linux XTest, Android
/// Accessibility/NotificationListener/MediaProjection/ForegroundService/Bluetooth,
/// iOS UIScreen/sandbox).
class NativeBridge {
  NativeBridge({
    MethodChannel? channel,
    EventChannel? notificationChannel,
    EventChannel? mirrorFrameChannel,
    EventChannel? networkChannel,
    EventChannel? hardwareEventChannel,
  })  : _channel = channel ?? const MethodChannel('control.bridge/native'),
        _notificationChannel = notificationChannel ??
            const EventChannel('control.bridge/notifications'),
        _mirrorFrameChannel = mirrorFrameChannel ??
            const EventChannel('control.bridge/mirror_frames'),
        _networkChannel =
            networkChannel ?? const EventChannel('control.bridge/network'),
        _hardwareEventChannel = hardwareEventChannel ??
            const EventChannel('control.bridge/hardware_events');

  final MethodChannel _channel;
  final EventChannel _notificationChannel;
  final EventChannel _mirrorFrameChannel;
  final EventChannel _networkChannel;
  final EventChannel _hardwareEventChannel;

  bool get _hasServicesBinding {
    try {
      ServicesBinding.instance;
      return true;
    } on FlutterError {
      return false;
    }
  }

  Future<T?> _invokeSafely<T>(
    String method, [
    Map<String, dynamic>? arguments,
  ]) async {
    if (!_hasServicesBinding) return null;
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Broadcasts forwarded Android notifications when `NotificationListenerService`
  /// is enabled. Yields an empty stream when unimplemented on the current OS.
  Stream<Map<String, dynamic>> get notificationStream {
    if (!_hasServicesBinding) return const Stream.empty();
    return _notificationChannel
        .receiveBroadcastStream()
        .where((event) => event is Map)
        .map((event) => Map<String, dynamic>.from(event as Map))
        .handleError((Object _) {}, test: (e) => e is MissingPluginException);
  }

  /// Broadcasts encoded screen capture frames from native MediaProjection.
  Stream<Uint8List> get mirrorFramesStream {
    if (!_hasServicesBinding) return const Stream.empty();
    return _mirrorFrameChannel
        .receiveBroadcastStream()
        .where((event) => event is Uint8List)
        .cast<Uint8List>()
        .handleError((Object _) {}, test: (e) => e is MissingPluginException);
  }

  /// Broadcasts Wi-Fi connectivity & SSID changes from native OS callbacks.
  Stream<WifiStateSnapshot> get networkEventsStream {
    if (!_hasServicesBinding) return const Stream.empty();
    return _networkChannel
        .receiveBroadcastStream()
        .where((event) => event is Map)
        .map((event) {
          final map = Map<Object?, Object?>.from(event as Map);
          final ssid = (map['ssid'] as String?)?.trim();
          return WifiStateSnapshot(
            connected: (map['connected'] as bool?) ?? false,
            ssid: (ssid != null && ssid.isNotEmpty) ? ssid : null,
          );
        })
        .handleError((Object _) {}, test: (e) => e is MissingPluginException);
  }

  /// Broadcasts phone hardware volume rocker and media button presses.
  Stream<HardwareControlEvent> get hardwareEventsStream {
    if (!_hasServicesBinding) return const Stream.empty();
    return _hardwareEventChannel
        .receiveBroadcastStream()
        .where((event) => event is Map)
        .map((event) {
          final map = Map<Object?, Object?>.from(event as Map);
          final rawLevel = map['level'];
          return HardwareControlEvent(
            type: (map['type'] as String?) ?? 'media',
            action: (map['action'] as String?) ?? '',
            level: rawLevel is num ? rawLevel.toDouble().clamp(0.0, 1.0) : null,
          );
        })
        .where((e) => e.action.isNotEmpty)
        .handleError((Object _) {}, test: (e) => e is MissingPluginException);
  }

  /// Enables or disables native hardware volume/media button forwarding.
  Future<void> setHardwareSyncActive(bool active) =>
      _invokeSafely<void>('hardware.setSyncActive', {'active': active});

  Future<WifiStateSnapshot?> getWifiState() async {
    final map = await _invokeSafely<Map<Object?, Object?>>('network.getWifiState');
    if (map == null) return null;
    final ssid = (map['ssid'] as String?)?.trim();
    return WifiStateSnapshot(
      connected: (map['connected'] as bool?) ?? false,
      ssid: (ssid != null && ssid.isNotEmpty) ? ssid : null,
    );
  }

  /// Starts, updates, or stops the native background keep-alive service
  /// (e.g. Android foreground connected-device service + WifiLock).
  Future<void> setBackgroundServiceState({
    required bool active,
    required String title,
    required String statusText,
  }) =>
      _invokeSafely<void>('background.setService', {
        'active': active,
        'title': title,
        'statusText': statusText,
      });

  Future<NativePermissionStatus> checkPermissions() async {
    final map = await _invokeSafely<Map<Object?, Object?>>('checkPermissions');
    return _parsePermissions(map);
  }

  /// Requests OS runtime permissions (e.g. Android 13+ POST_NOTIFICATIONS)
  /// after the app is installed and launched.
  Future<NativePermissionStatus> requestPermissions() async {
    final map = await _invokeSafely<Map<Object?, Object?>>('requestPermissions');
    return _parsePermissions(map);
  }

  NativePermissionStatus _parsePermissions(Map<Object?, Object?>? map) {
    if (map == null) return NativePermissionStatus.uninitialized;
    return NativePermissionStatus(
      localNetworkGranted: (map['localNetwork'] as bool?) ?? true,
      accessibilityGranted: (map['accessibility'] as bool?) ?? false,
      notificationsGranted: (map['notifications'] as bool?) ?? false,
      screenCaptureReady: (map['screenCapture'] as bool?) ?? false,
      bluetoothGranted: (map['bluetooth'] as bool?) ?? false,
    );
  }

  Future<void> simulatePointerMove(double dx, double dy) =>
      _invokeSafely<void>('input.pointerMove', {'dx': dx, 'dy': dy});

  Future<void> simulatePointerClick(String button, String action) =>
      _invokeSafely<void>('input.pointerClick', {
        'button': button,
        'action': action,
      });

  Future<void> simulateScroll(double dx, double dy) =>
      _invokeSafely<void>('input.scroll', {'dx': dx, 'dy': dy});

  Future<void> simulateKeyEvent({
    required String key,
    String action = 'press',
    List<String> modifiers = const [],
  }) =>
      _invokeSafely<void>('input.keyEvent', {
        'key': key,
        'action': action,
        'modifiers': modifiers,
      });

  Future<void> simulateTextInput(String text) =>
      _invokeSafely<void>('input.text', {'text': text});

  Future<void> sendMediaCommand(String action) =>
      _invokeSafely<void>('media.command', {'action': action});

  Future<void> setVolume(double level) =>
      _invokeSafely<void>('device.volume', {'level': level.clamp(0.0, 1.0)});

  Future<void> setBrightness(double level) => _invokeSafely<void>(
        'device.brightness',
        {'level': level.clamp(0.0, 1.0)},
      );

  Future<bool> startAndroidScreenMirror({int fps = 60}) async {
    final started = await _invokeSafely<bool>('mirror.start', {'fps': fps});
    return started ?? false;
  }

  Future<void> stopScreenMirror() => _invokeSafely<void>('mirror.stop');
}
