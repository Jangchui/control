import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../config/app_config.dart';
import '../crypto/beacon_cipher.dart';
import '../crypto/identity_service.dart';
import '../crypto/identity_store.dart';
import '../discovery/discovery_service.dart';
import '../discovery/network_diagnostics.dart';
import '../models/device.dart';
import '../models/gesture_macro.dart';
import '../models/session_log.dart';
import '../models/transfer.dart';
import '../protocol/protocol_message.dart';
import '../transport/bluetooth_bridge.dart';
import '../transport/local_transport.dart';
import '../../features/files/file_transfer_manager.dart';
import '../../features/mirroring/adb_bridge.dart';
import '../../platform/native_bridge.dart';

/// Connectivity & out-of-bounds recovery status of the bridge.
enum ConnectionRecoveryState {
  idle,
  connectedWifi,
  connectedBluetooth,
  waitingForSameWifi,
  reconnecting,
}

/// Coordinates LAN discovery, TLS pairing, active peer session, and feature state.
class ControlController extends ChangeNotifier {
  ControlController({
    IdentityService? identityService,
    IdentityStore? identityStore,
    DiscoveryService? discoveryService,
    LocalTransportServer? transportServer,
    NetworkDiagnostics? networkDiagnostics,
    NativeBridge? nativeBridge,
    AdbBridge? adbBridge,
    BluetoothBridge? bluetoothBridge,
    Directory? receiveDirectory,
    DevicePlatform? localPlatform,
    String? localDeviceName,
    BeaconCipher? beaconCipher,
  })  : _identityService = identityService ?? IdentityService(),
        _identityStore = identityStore ?? IdentityStore(),
        _beaconCipher = beaconCipher ?? BeaconCipher(),
        _discoveryService = discoveryService ??
            UdpDiscoveryService(
              discoveryPort: AppConfig.effectiveDiscoveryPort,
              peerDiscoveryPort: AppConfig.discoveryPeerPort,
            ),
        _transportServer = transportServer ??
            LocalTransportServer(port: AppConfig.effectiveTransportPort),
        _networkDiagnostics = networkDiagnostics ?? NetworkDiagnostics(),
        _nativeBridge = nativeBridge ?? NativeBridge(),
        _adbBridge = adbBridge ?? AdbBridge(),
        _bluetoothBridge = bluetoothBridge ?? BluetoothBridge(),
        localPlatform = localPlatform ?? DevicePlatform.detectCurrent() {
    this.localDeviceName = localDeviceName ??
        AppConfig.deviceNameOverride ??
        _defaultDeviceName(this.localPlatform);
    localDeviceId = _identityService.generateUuidV4();
    localFingerprint = _identityService.generatePlaceholderFingerprint();
    pairingPin = _identityService.generatePairingPin();
    localCapabilities = DeviceCapability.defaultsFor(this.localPlatform);
    _fileTransferManager = FileTransferManager(
      identityService: _identityService,
      receiveDirectory: receiveDirectory,
      onChanged: _safeNotifyListeners,
      onLog: (action, detail) =>
          _recordSessionLog(SessionLogCategory.file, action, detail: detail),
    );
  }

  final IdentityService _identityService;
  final IdentityStore _identityStore;
  final BeaconCipher _beaconCipher;
  final DiscoveryService _discoveryService;
  final LocalTransportServer _transportServer;
  final NetworkDiagnostics _networkDiagnostics;
  final NativeBridge _nativeBridge;
  final AdbBridge _adbBridge;
  final BluetoothBridge _bluetoothBridge;
  late final FileTransferManager _fileTransferManager;

  late String localDeviceId;
  late final String localDeviceName;
  late String localFingerprint;
  late final Set<DeviceCapability> localCapabilities;
  final DevicePlatform localPlatform;

  LocalIdentityState? _identityState;
  late String pairingPin;
  bool _servicesRunning = false;
  bool _disposed = false;
  bool _stealthMode = false;
  bool _autoReconnectEnabled = true;
  bool _backgroundKeepAlive = true;
  bool _bluetoothFallbackEnabled = true;
  bool _userPausedReconnect = false;
  bool _connectingInProgress = false;
  ConnectionRecoveryState _recoveryState = ConnectionRecoveryState.idle;
  String? _waitingWifiName;
  BluetoothStatus _bluetoothStatus = BluetoothStatus.unsupported;
  bool _bluetoothConnected = false;
  String? _bluetoothPeerDeviceId;
  WifiStateSnapshot? _lastWifiState;
  String? _startupError;
  String? _pairingError;
  List<PeerDevice> _discoveredPeers = const [];
  final Map<String, TrustedPeerRecord> _trustedPeers = {};
  PeerDevice? _activePeer;
  PeerSession? _activeSession;
  NetworkDiagnosticsSnapshot _diagnostics = NetworkDiagnosticsSnapshot.empty;

  final List<String> _recentNotifications = [];
  final List<SessionLogEntry> _sessionLogs = [];
  static const int _maxSessionLogEntries = 500;
  File? _sessionLogFile;
  Future<void> _sessionLogWriteQueue = Future<void>.value();
  Future<void> _identityPersistQueue = Future<void>.value();
  Future<void>? _disposeFuture;
  String _sharedClipboardText = '';
  bool _clipboardAutoSync = false;
  double _remoteVolume = 0.5;
  double _remoteBrightness = 0.7;
  bool _mirroringActive = false;
  NativePermissionStatus _permissions = NativePermissionStatus.uninitialized;
  ScreenVideoFrame? _latestMirrorFrame;
  int _receivedMirrorFrames = 0;
  AdbToolchainStatus _adbStatus = AdbToolchainStatus.unknown;
  List<AdbDeviceInfo> _adbDevices = const [];
  String? _adbStatusMessage;

  StreamSubscription<List<PeerDevice>>? _discoverySub;
  StreamSubscription<PeerSession>? _incomingSessionSub;
  StreamSubscription<ProtocolMessage>? _sessionMessagesSub;
  StreamSubscription<BinaryFileChunk>? _sessionChunksSub;
  StreamSubscription<ScreenVideoFrame>? _sessionVideoSub;
  StreamSubscription<Map<String, dynamic>>? _nativeNotificationSub;
  StreamSubscription<WifiStateSnapshot>? _networkEventSub;
  StreamSubscription<Uint8List>? _bluetoothFrameSub;
  StreamSubscription<HardwareControlEvent>? _hardwareEventSub;
  final Map<ControllerGesture, GestureMacro> _gestureMacros = {};
  final List<String> _clipboardHistory = [];
  static const int _maxClipboardHistory = 15;
  static const int _maxLogFileBytes = 1024 * 1024;
  String? _lastTriggeredGestureLabel;
  bool _syncHardwareVolumeAndMedia = true;
  int? _latencyMs;
  Timer? _clipboardPollTimer;
  Timer? _autoReconnectTimer;
  Timer? _heartbeatTimer;
  Timer? _pongTimeoutTimer;
  Timer? _moveCoalesceTimer;
  Timer? _scrollCoalesceTimer;
  double _pendingMoveDx = 0;
  double _pendingMoveDy = 0;
  double _pendingScrollDx = 0;
  double _pendingScrollDy = 0;

  /// Mobile devices act as the Controller; Desktop platforms act as Receivers.
  bool get isControllerRole => !localPlatform.isDesktop;
  bool get isReceiverRole => localPlatform.isDesktop;

  bool get servicesRunning => _servicesRunning;
  bool get stealthMode => _stealthMode;
  bool get autoReconnectEnabled => _autoReconnectEnabled;
  bool get backgroundKeepAlive => _backgroundKeepAlive;
  bool get bluetoothFallbackEnabled => _bluetoothFallbackEnabled;
  ConnectionRecoveryState get recoveryState => _recoveryState;
  String? get waitingWifiName => _waitingWifiName;
  BluetoothStatus get bluetoothStatus => _bluetoothStatus;
  bool get bluetoothConnected => _bluetoothConnected;
  String? get startupError => _startupError;
  String? get pairingError => _pairingError;
  List<PeerDevice> get discoveredPeers => _discoveredPeers;
  List<TrustedPeerRecord> get trustedPeers =>
      _trustedPeers.values.toList(growable: false);
  PeerDevice? get activePeer => _activePeer;
  bool get isWifiConnected =>
      _activeSession != null &&
      !(_activeSession!.isClosed) &&
      (_activeSession!.isAuthenticated);
  bool get isConnected => isWifiConnected || _bluetoothConnected;
  NetworkDiagnosticsSnapshot get diagnostics => _diagnostics;
  int? get boundTransportPort => _transportServer.boundPort;
  List<FileTransferItem> get transfers => _fileTransferManager.items;
  bool get autoAcceptFiles => _fileTransferManager.autoAcceptFromTrusted;
  Map<ControllerGesture, GestureMacro> get gestureMacros =>
      Map.unmodifiable(_gestureMacros);
  GestureMacro? macroForGesture(ControllerGesture gesture) =>
      _gestureMacros[gesture];
  String? get lastTriggeredGestureLabel => _lastTriggeredGestureLabel;
  bool get syncHardwareVolumeAndMedia => _syncHardwareVolumeAndMedia;
  int? get latencyMs => _latencyMs;
  List<String> get clipboardHistory => List.unmodifiable(_clipboardHistory);
  List<String> get recentNotifications =>
      List.unmodifiable(_recentNotifications);
  List<SessionLogEntry> get sessionLogs => List.unmodifiable(_sessionLogs);
  String? get sessionLogFilePath => _sessionLogFile?.path;
  Future<void> flushSessionLogFile() => _sessionLogWriteQueue;
  String formatSessionLogs() =>
      _sessionLogs.map((e) => e.formatLine()).join('\n');

  void clearSessionLogs() {
    _sessionLogs.clear();
    _safeNotifyListeners();
  }

  void _recordSessionLog(
    SessionLogCategory category,
    String action, {
    String detail = '',
    bool coalesceIfSameAction = false,
  }) {
    if (_disposed) return;
    final now = DateTime.now();
    if (coalesceIfSameAction &&
        _sessionLogs.isNotEmpty &&
        _sessionLogs.first.category == category &&
        _sessionLogs.first.action == action) {
      _sessionLogs[0] = _sessionLogs.first.incremented(
        timestamp: now,
        detail: detail,
      );
      _safeNotifyListeners();
      return;
    }
    final entry = SessionLogEntry(
      timestamp: now,
      category: category,
      action: action,
      detail: detail,
    );
    _sessionLogs.insert(0, entry);
    if (_sessionLogs.length > _maxSessionLogEntries) {
      _sessionLogs.removeLast();
    }
    final logFile = _sessionLogFile;
    if ((isReceiverRole || _identityStore.isPortableMode) &&
        logFile != null &&
        !coalesceIfSameAction) {
      final formattedLine = entry.formatLine();
      _sessionLogWriteQueue = _sessionLogWriteQueue.then(
        (_) => _appendSessionLogLine(logFile, formattedLine),
      );
      unawaited(_sessionLogWriteQueue);
    }
    _safeNotifyListeners();
  }

  Future<void> _trimSessionLogIfOversized(File file) async {
    try {
      if (!await file.exists()) return;
      final size = await file.length();
      if (size <= _maxLogFileBytes) return;
      final bytes = await file.readAsBytes();
      final keepStart = (bytes.length - (_maxLogFileBytes ~/ 2))
          .clamp(0, bytes.length);
      var lineStart = keepStart;
      while (lineStart < bytes.length && bytes[lineStart] != 10) {
        lineStart++;
      }
      if (lineStart < bytes.length) lineStart++;
      await file.writeAsBytes(bytes.sublist(lineStart), flush: true);
    } on FileSystemException {
      // Ignore transient FS errors during startup log check.
    }
  }

  Future<void> _appendSessionLogLine(File file, String line) async {
    try {
      await file.parent.create(recursive: true);
      await file.writeAsString('$line\n', mode: FileMode.append, flush: true);
    } on FileSystemException {
      // Ignore transient/cleanup FS errors when temp directories are removed.
    }
  }

  static String _previewText(String raw, {int maxChars = 48}) {
    final singleLine = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (singleLine.length <= maxChars) return singleLine;
    return '${singleLine.substring(0, maxChars)}...';
  }
  String get sharedClipboardText => _sharedClipboardText;
  bool get clipboardAutoSync => _clipboardAutoSync;
  double get remoteVolume => _remoteVolume;
  double get remoteBrightness => _remoteBrightness;
  bool get mirroringActive => _mirroringActive;
  NativePermissionStatus get permissions => _permissions;
  ScreenVideoFrame? get latestMirrorFrame => _latestMirrorFrame;
  int get receivedMirrorFrames => _receivedMirrorFrames;
  AdbToolchainStatus get adbStatus => _adbStatus;
  List<AdbDeviceInfo> get adbDevices => _adbDevices;
  String? get adbStatusMessage => _adbStatusMessage;

  String get formattedFingerprint =>
      IdentityService.formatShortFingerprint(localFingerprint);

  bool isPeerTrusted(String deviceId) => _trustedPeers.containsKey(deviceId);

  PairingPayload buildPairingPayload() {
    return PairingPayload(
      version: AppConfig.protocolVersion,
      deviceId: localDeviceId,
      deviceName: localDeviceName,
      addresses: _diagnostics.localAddresses,
      port: _transportServer.boundPort ?? AppConfig.transportPort,
      fingerprint: localFingerprint,
      pin: pairingPin,
    );
  }

  Future<void> startServices({InternetAddress? bindAddress}) async {
    if (_servicesRunning) return;
    _startupError = null;

    try {
      if (isReceiverRole || _identityStore.isPortableMode) {
        _sessionLogFile = await _identityStore.resolveSessionLogFile();
        if (_sessionLogFile != null) {
          await _trimSessionLogIfOversized(_sessionLogFile!);
        }
      }
      final loaded = await _identityStore.loadOrCreate();
      _identityState = loaded;
      localDeviceId = loaded.deviceId;
      localFingerprint = loaded.sha256Fingerprint;
      _trustedPeers
        ..clear()
        ..addAll(loaded.trustedPeers);
      _gestureMacros.clear();
      for (final entry in loaded.gestureMacros.entries) {
        final gesture = ControllerGesture.fromName(entry.key);
        if (gesture != null && entry.value.isAssigned) {
          _gestureMacros[gesture] = entry.value;
        }
      }
      _stealthMode = loaded.stealthMode;

      await _transportServer.start(
        securityContext: loaded.buildSecurityContext(),
        bindAddress: bindAddress,
      );
      _incomingSessionSub = _transportServer.incomingSessions.listen(
        (session) => _attachSession(session),
      );

      try {
        await _discoveryService.start(
          localDeviceId: localDeviceId,
          localDeviceName: localDeviceName,
          localPlatform: localPlatform,
          tcpPort: _transportServer.boundPort ?? AppConfig.transportPort,
          certFingerprint: localFingerprint,
          capabilities: localCapabilities,
          pairSecrets: _activePairSecrets,
          stealthMode: _stealthMode,
        );
        _discoverySub = _discoveryService.peersStream.listen((peers) {
          _discoveredPeers = peers;
          _syncDiscoveredPeersState();
          _safeNotifyListeners();
          if (isControllerRole) {
            unawaited(_autoConnectDiscoveredPeers());
          }
        });
      } on Object catch (error) {
        _startupError = 'Discovery unavailable: $error';
        _recordSessionLog(
          SessionLogCategory.session,
          'Discovery warning',
          detail: '$error',
        );
      }

      _servicesRunning = true;
      _nativeNotificationSub ??= _nativeBridge.notificationStream.listen((note) {
        pushNotification(
          appName: (note['appName'] as String?) ?? 'Android',
          title: (note['title'] as String?) ?? '',
          body: (note['body'] as String?) ?? '',
        );
      });
      _networkEventSub ??= _nativeBridge.networkEventsStream.listen((wifi) {
        unawaited(_handleWifiStateChanged(wifi));
      });
      _bluetoothFrameSub ??= _bluetoothBridge.rawFramesStream.listen((bytes) {
        unawaited(_handleBluetoothRawFrame(bytes));
      });
      _hardwareEventSub ??=
          _nativeBridge.hardwareEventsStream.listen(_handleHardwareControlEvent);
      _permissions = localPlatform == DevicePlatform.android
          ? await _nativeBridge.requestPermissions()
          : await _nativeBridge.checkPermissions();
      _lastWifiState = await _nativeBridge.getWifiState();
      await refreshDiagnostics();
      await refreshBluetoothStatus();
      if (_bluetoothFallbackEnabled &&
          _bluetoothStatus.enabled &&
          isReceiverRole) {
        await _bluetoothBridge.startServer();
      }

      if (isControllerRole) {
        _startAutoReconnectLoop();
        unawaited(_attemptAutoConnectTrustedPeers());
      }
      if (isReceiverRole || _identityStore.isPortableMode) {
        _recordSessionLog(
          SessionLogCategory.session,
          '${isReceiverRole ? 'Receiver' : 'Controller'} started',
          detail:
              'TLS port ${_transportServer.boundPort ?? AppConfig.effectiveTransportPort} • FP $formattedFingerprint • IPs: ${_diagnostics.localAddresses.join(', ')}',
        );
      }
      _updateRecoveryAndBackgroundState();
    } on Object catch (error) {
      _startupError = 'Service startup failed: $error';
      _recordSessionLog(
        SessionLogCategory.session,
        'Startup error',
        detail: '$error',
      );
      await refreshDiagnostics();
    }
    _safeNotifyListeners();
  }

  List<String> get _activePairSecrets => _trustedPeers.values
      .map((p) => p.pairSecret)
      .where((s) => s.isNotEmpty)
      .toList(growable: false);

  Future<void> setStealthMode(bool enabled) async {
    _stealthMode = enabled;
    _discoveryService.updatePrivacyConfig(
      pairSecrets: _activePairSecrets,
      stealthMode: _stealthMode,
    );
    await _persistIdentityState();
    _safeNotifyListeners();
  }

  void setAutoReconnectEnabled(bool enabled) {
    _autoReconnectEnabled = enabled;
    if (enabled) {
      _userPausedReconnect = false;
      if (isControllerRole && _servicesRunning) {
        _startAutoReconnectLoop();
        unawaited(_attemptAutoConnectTrustedPeers());
      }
    } else {
      _autoReconnectTimer?.cancel();
      _autoReconnectTimer = null;
    }
    _updateRecoveryAndBackgroundState();
    _safeNotifyListeners();
  }

  void setBackgroundKeepAlive(bool enabled) {
    _backgroundKeepAlive = enabled;
    _updateRecoveryAndBackgroundState();
    _safeNotifyListeners();
  }

  Future<void> setBluetoothFallbackEnabled(bool enabled) async {
    _bluetoothFallbackEnabled = enabled;
    if (enabled) {
      await refreshBluetoothStatus();
      if (isReceiverRole && _bluetoothStatus.enabled) {
        await _bluetoothBridge.startServer();
      } else if (isControllerRole &&
          !isWifiConnected &&
          _trustedPeers.isNotEmpty) {
        unawaited(_attemptBluetoothFallback());
      }
    } else if (_bluetoothConnected) {
      await _bluetoothBridge.disconnect();
      _bluetoothConnected = false;
      _bluetoothPeerDeviceId = null;
    }
    _updateRecoveryAndBackgroundState();
    _safeNotifyListeners();
  }

  Future<void> refreshBluetoothStatus() async {
    _bluetoothStatus = await _bluetoothBridge.getStatus();
    _safeNotifyListeners();
  }

  Future<void> onAppResumed() async {
    if (!_servicesRunning) return;
    _lastWifiState = await _nativeBridge.getWifiState();
    await refreshDiagnostics();
    await refreshBluetoothStatus();
    if (isControllerRole &&
        !isWifiConnected &&
        _autoReconnectEnabled &&
        !_userPausedReconnect) {
      unawaited(_attemptAutoConnectTrustedPeers());
    }
  }

  Future<void> _handleWifiStateChanged(WifiStateSnapshot wifi) async {
    _lastWifiState = wifi;
    await refreshDiagnostics();
    if (!isControllerRole || _trustedPeers.isEmpty) {
      _updateRecoveryAndBackgroundState();
      _safeNotifyListeners();
      return;
    }
    if (!wifi.connected && isWifiConnected) {
      await _disconnectInternal(userInitiated: false);
    }
    if (!isWifiConnected && _autoReconnectEnabled && !_userPausedReconnect) {
      unawaited(_attemptAutoConnectTrustedPeers());
    } else {
      _updateRecoveryAndBackgroundState();
      _safeNotifyListeners();
    }
  }

  bool isOnPairedWifiFor(TrustedPeerRecord trusted) {
    if (!_diagnostics.wifiConnected) {
      return false;
    }
    final expectedSsid = trusted.pairedWifiName?.trim();
    final currentSsid = _diagnostics.wifiName?.trim();
    if (expectedSsid != null &&
        expectedSsid.isNotEmpty &&
        currentSsid != null &&
        currentSsid.isNotEmpty) {
      return expectedSsid == currentSsid;
    }
    if (trusted.lastKnownAddress == '127.0.0.1' ||
        trusted.pairedSubnetPrefix == '127.0.0') {
      return true;
    }
    if (_diagnostics.localAddresses.isEmpty) {
      return false;
    }
    final expectedSubnet = trusted.pairedSubnetPrefix?.trim();
    if (expectedSubnet != null && expectedSubnet.isNotEmpty) {
      return _diagnostics.subnetPrefixes.contains(expectedSubnet);
    }
    return _diagnostics.wifiConnected;
  }

  void _startAutoReconnectLoop() {
    _autoReconnectTimer?.cancel();
    _autoReconnectTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) {
        if (!isWifiConnected &&
            _autoReconnectEnabled &&
            !_userPausedReconnect) {
          unawaited(_attemptAutoConnectTrustedPeers());
        }
      },
    );
  }

  Future<void> _autoConnectDiscoveredPeers() async {
    if (isWifiConnected || !_autoReconnectEnabled || _userPausedReconnect) {
      return;
    }
    if (_connectingInProgress) return;
    for (final peer in _discoveredPeers) {
      final trusted = _trustedPeers[peer.deviceId];
      if (trusted != null && isOnPairedWifiFor(trusted)) {
        await connectToPeer(peer, userInitiated: false);
        if (isWifiConnected) return;
      }
    }
  }

  Future<void> _attemptAutoConnectTrustedPeers() async {
    if (!isControllerRole ||
        isWifiConnected ||
        !_autoReconnectEnabled ||
        _userPausedReconnect ||
        _connectingInProgress ||
        _trustedPeers.isEmpty) {
      _updateRecoveryAndBackgroundState();
      return;
    }

    await refreshDiagnostics();

    // Prefer live discovered peers on the paired Wi-Fi first.
    await _autoConnectDiscoveredPeers();
    if (isWifiConnected) return;

    var anyOnPairedWifi = false;
    for (final trusted in _trustedPeers.values.toList(growable: false)) {
      if (isWifiConnected || _userPausedReconnect || !_autoReconnectEnabled) {
        break;
      }
      if (!isOnPairedWifiFor(trusted)) {
        continue;
      }
      anyOnPairedWifi = true;
      if (trusted.lastKnownAddress.isEmpty) continue;
      _recoveryState = ConnectionRecoveryState.reconnecting;
      _safeNotifyListeners();
      final peer = PeerDevice(
        deviceId: trusted.deviceId,
        deviceName: trusted.deviceName,
        platform: trusted.platform,
        address: trusted.lastKnownAddress,
        tcpPort: trusted.lastKnownPort,
        certFingerprint: trusted.certFingerprint,
        capabilities: const {},
        lastSeen: DateTime.now(),
        isPaired: true,
      );
      await connectToPeer(peer, userInitiated: false);
    }

    if (!isWifiConnected && !anyOnPairedWifi) {
      _recoveryState = ConnectionRecoveryState.waitingForSameWifi;
      final firstTrusted = _trustedPeers.values.first;
      _waitingWifiName = firstTrusted.pairedWifiName ??
          firstTrusted.pairedSubnetPrefix ??
          'paired Wi-Fi';
      if (_bluetoothFallbackEnabled && !_bluetoothConnected) {
        await _attemptBluetoothFallback();
      }
    }
    _updateRecoveryAndBackgroundState();
    _safeNotifyListeners();
  }

  Future<void> refreshDiagnostics() async {
    _diagnostics = await _networkDiagnostics.inspect(
      udpDiscoveryActive: _discoveryService.isUdpActive,
      mdnsActive: _discoveryService.isMdnsActive,
      tlsPort: _transportServer.boundPort,
      wifiConnectedOverride: _lastWifiState?.connected,
      wifiNameOverride: _lastWifiState?.ssid,
    );
    _safeNotifyListeners();
  }

  void rotatePairingPin() {
    pairingPin = _identityService.generatePairingPin();
    _safeNotifyListeners();
  }

  /// Connects to an already-trusted peer using pinned TLS + stored secret.
  Future<void> connectToPeer(
    PeerDevice peer, {
    bool userInitiated = true,
  }) async {
    final trusted = _trustedPeers[peer.deviceId];
    if (trusted == null) {
      if (userInitiated) {
        _pairingError = 'Peer is not paired yet. Scan QR or enter pairing PIN.';
        _safeNotifyListeners();
      }
      return;
    }
    if (_connectingInProgress) return;
    _connectingInProgress = true;
    if (userInitiated) {
      _userPausedReconnect = false;
      _pairingError = null;
    }

    try {
      await _disconnectInternal(userInitiated: false);
      final session = await _transportServer.connect(
        peer.address,
        peer.tcpPort,
        expectedFingerprint: trusted.certFingerprint,
        timeout: userInitiated
            ? const Duration(seconds: 5)
            : const Duration(seconds: 2),
      );
      _activePeer = peer.copyWith(isPaired: true, isConnected: false);
      _attachSession(session, pendingPeerMeta: peer);
      final authProof = IdentityService.computeReconnectProof(
        pairSecret: trusted.pairSecret,
        clientDeviceId: localDeviceId,
        serverFingerprint: trusted.certFingerprint,
      );
      final encryptedIdentity = _beaconCipher.encrypt(
        {
          'deviceId': localDeviceId,
          'deviceName': localDeviceName,
          'platform': localPlatform.name,
          'certFingerprint': localFingerprint,
          'authProof': authProof,
          'pairIdCode': IdentityService.derivePairIdentificationCode(
            trusted.pairSecret,
          ),
          if (_diagnostics.wifiName != null) 'wifiSsid': _diagnostics.wifiName,
          if (_bluetoothStatus.localAddress != null)
            'bluetoothAddress': _bluetoothStatus.localAddress,
          'capabilities': localCapabilities.map((c) => c.name).toList(),
        },
        pairSecret: trusted.pairSecret,
        domain: BeaconCipher.identityDomain,
      );
      _sendEnvelope(MessageTypes.pairHello, {
        'v': 1,
        'encryptedIdentity': encryptedIdentity,
      });
    } on Exception catch (error) {
      if (userInitiated) {
        _pairingError = 'TLS connection failed: $error';
      }
    } finally {
      _connectingInProgress = false;
    }
    _safeNotifyListeners();
  }

  /// Initiates TLS pairing with a discovered peer using its displayed 6-digit PIN.
  Future<void> pairWithPeer({
    required PeerDevice peer,
    required String pin,
  }) async {
    _userPausedReconnect = false;
    await _disconnectInternal(userInitiated: false);
    _pairingError = null;
    try {
      final session = await _transportServer.connect(
        peer.address,
        peer.tcpPort,
        expectedFingerprint: peer.certFingerprint,
      );
      final serverFp =
          session.observedServerFingerprint ?? peer.certFingerprint;
      _activePeer = peer;
      _attachSession(session, pendingPeerMeta: peer);
      _sendEnvelope(MessageTypes.pairRequest, {
        'deviceId': localDeviceId,
        'deviceName': localDeviceName,
        'platform': localPlatform.name,
        'certFingerprint': localFingerprint,
        'pinProof': IdentityService.computePinProof(
          pin: pin.trim(),
          clientFingerprint: localFingerprint,
          serverFingerprint: serverFp,
        ),
        if (_bluetoothStatus.localAddress != null)
          'bluetoothAddress': _bluetoothStatus.localAddress,
        'capabilities': localCapabilities.map((c) => c.name).toList(),
      });
    } on Exception catch (error) {
      _pairingError = 'Pairing failed: $error';
    }
    _safeNotifyListeners();
  }

  /// Connects and pairs directly from a scanned QR [PairingPayload] JSON,
  /// trying every advertised LAN IP until one responds.
  Future<void> pairFromQrPayload(
    PairingPayload payload, {
    String? overrideHost,
  }) async {
    final candidates = overrideHost != null
        ? [overrideHost]
        : payload.addresses.where((a) => a.trim().isNotEmpty).toList();
    if (candidates.isEmpty) {
      _pairingError = 'QR payload has no reachable LAN IP address.';
      _safeNotifyListeners();
      return;
    }

    _userPausedReconnect = false;
    for (final host in candidates) {
      final peer = PeerDevice(
        deviceId: payload.deviceId,
        deviceName: payload.deviceName,
        platform: DevicePlatform.unknown,
        address: host,
        tcpPort: payload.port,
        certFingerprint: payload.fingerprint,
        capabilities: const {},
        lastSeen: DateTime.now(),
      );
      await pairWithPeer(peer: peer, pin: payload.pin);
      if (_activeSession != null && !(_activeSession!.isClosed)) {
        return;
      }
    }
  }

  /// Connects to a manual IP:port using provisional TLS + 6-digit PIN proof.
  Future<void> pairManualAddress({
    required String host,
    required int port,
    required String pin,
  }) async {
    await disconnect();
    _pairingError = null;
    try {
      final session = await _transportServer.connect(
        host.trim(),
        port,
        allowProvisionalTrust: true,
      );
      final serverFp = session.observedServerFingerprint;
      if (serverFp == null) {
        await session.close();
        _pairingError = 'Server did not present a TLS certificate.';
        _safeNotifyListeners();
        return;
      }
      final placeholderPeer = PeerDevice(
        deviceId: 'manual-$host:$port',
        deviceName: host,
        platform: DevicePlatform.unknown,
        address: host.trim(),
        tcpPort: port,
        certFingerprint: serverFp,
        capabilities: const {},
        lastSeen: DateTime.now(),
      );
      _activePeer = placeholderPeer;
      _attachSession(session, pendingPeerMeta: placeholderPeer);
      _sendEnvelope(MessageTypes.pairRequest, {
        'deviceId': localDeviceId,
        'deviceName': localDeviceName,
        'platform': localPlatform.name,
        'certFingerprint': localFingerprint,
        'pinProof': IdentityService.computePinProof(
          pin: pin.trim(),
          clientFingerprint: localFingerprint,
          serverFingerprint: serverFp,
        ),
        if (_bluetoothStatus.localAddress != null)
          'bluetoothAddress': _bluetoothStatus.localAddress,
        'capabilities': localCapabilities.map((c) => c.name).toList(),
      });
    } on Exception catch (error) {
      _pairingError = 'Manual pairing failed: $error';
    }
    _safeNotifyListeners();
  }

  Future<void> unpairDevice(String deviceId) async {
    if (_activePeer?.deviceId == deviceId && isConnected) {
      _sendEnvelope(MessageTypes.pairUnpair, {'deviceId': localDeviceId});
      await disconnect();
    }
    _trustedPeers.remove(deviceId);
    _discoveryService.updatePrivacyConfig(
      pairSecrets: _activePairSecrets,
      stealthMode: _stealthMode,
    );
    await _persistIdentityState();
    _syncDiscoveredPeersState();
    _safeNotifyListeners();
  }

  void _syncDiscoveredPeersState() {
    if (_discoveredPeers.isEmpty) return;
    _discoveredPeers = _discoveredPeers
        .map(
          (p) => p.copyWith(
            isPaired: _trustedPeers.containsKey(p.deviceId),
            isConnected: _activePeer?.deviceId == p.deviceId && isConnected,
          ),
        )
        .toList(growable: false);
  }

  Future<void> disconnect() => _disconnectInternal(userInitiated: true);

  Future<void> _disconnectInternal({required bool userInitiated}) async {
    if (userInitiated) {
      _userPausedReconnect = true;
    }
    _stopHeartbeat();
    _flushPendingInput();
    _latencyMs = null;
    await _sessionMessagesSub?.cancel();
    _sessionMessagesSub = null;
    await _sessionChunksSub?.cancel();
    _sessionChunksSub = null;
    await _sessionVideoSub?.cancel();
    _sessionVideoSub = null;
    await _activeSession?.close();
    _activeSession = null;
    if (userInitiated && _bluetoothConnected) {
      await _bluetoothBridge.disconnect();
      _bluetoothConnected = false;
      _bluetoothPeerDeviceId = null;
    }
    if (!_bluetoothConnected) {
      if (_activePeer != null) {
        _recordSessionLog(
          SessionLogCategory.session,
          'Session disconnected',
          detail: _activePeer!.deviceName,
        );
      }
      _activePeer = null;
    }
    _syncDiscoveredPeersState();
    _updateRecoveryAndBackgroundState();
    _safeNotifyListeners();
  }

  void _attachSession(PeerSession session, {PeerDevice? pendingPeerMeta}) {
    unawaited(_sessionMessagesSub?.cancel());
    unawaited(_sessionChunksSub?.cancel());
    unawaited(_sessionVideoSub?.cancel());
    _activeSession = session;
    _sessionMessagesSub = session.messages.listen(
      (message) => unawaited(
        _handleIncomingMessage(session, message, pendingPeerMeta),
      ),
    );
    _sessionChunksSub = session.binaryChunks.listen(
      (chunk) {
        if (!session.isAuthenticated) return;
        unawaited(_fileTransferManager.handleIncomingChunk(chunk));
      },
    );
    _sessionVideoSub = session.videoFrames.listen(
      (frame) {
        if (!session.isAuthenticated) return;
        _latestMirrorFrame = frame;
        _receivedMirrorFrames++;
        _recordSessionLog(
          SessionLogCategory.mirror,
          'Video frame received',
          detail: '${frame.width}x${frame.height} ${frame.codec.name} (${frame.bytes.length} bytes)',
          coalesceIfSameAction: true,
        );
        _safeNotifyListeners();
      },
    );
    _startHeartbeat(session);
    unawaited(session.onClosed.first.then((_) {
      if (_activeSession == session) {
        final lostName = _activePeer?.deviceName;
        _stopHeartbeat();
        _latencyMs = null;
        _activeSession = null;
        if (!_bluetoothConnected) {
          _activePeer = null;
        }
        if (lostName != null) {
          _recordSessionLog(
            SessionLogCategory.session,
            'Connection closed',
            detail: lostName,
          );
        }
        _syncDiscoveredPeersState();
        _updateRecoveryAndBackgroundState();
        _safeNotifyListeners();
        if (isControllerRole &&
            _autoReconnectEnabled &&
            !_userPausedReconnect &&
            _trustedPeers.isNotEmpty) {
          unawaited(_attemptAutoConnectTrustedPeers());
        }
      }
    }));
    _safeNotifyListeners();
  }

  Future<void> _handleIncomingMessage(
    PeerSession session,
    ProtocolMessage message,
    PeerDevice? pendingPeerMeta,
  ) async {
    // Unauthenticated sessions can only perform pairing or reconnect handshake.
    if (!session.isAuthenticated) {
      switch (message.type) {
        case MessageTypes.pairRequest:
          await _handlePairRequest(session, message);
        case MessageTypes.pairHello:
          _handlePairHello(session, message);
        case MessageTypes.pairResponse:
          await _handlePairResponse(session, message, pendingPeerMeta);
        default:
          await session.close();
      }
      return;
    }

    await _handleAuthenticatedMessage(
      message,
      session: session,
      senderPeerId: session.peerDeviceId ?? _activePeer?.deviceId ?? 'peer',
    );
  }

  Future<void> _handleAuthenticatedMessage(
    ProtocolMessage message, {
    PeerSession? session,
    required String senderPeerId,
  }) async {
    switch (message.type) {
      case MessageTypes.pairUnpair:
        final peerId = message.payload['deviceId'] as String?;
        _recordSessionLog(
          SessionLogCategory.security,
          'Peer unpaired',
          detail: peerId ?? senderPeerId,
        );
        if (peerId != null) {
          _trustedPeers.remove(peerId);
          await _persistIdentityState();
        }
        await disconnect();
      case MessageTypes.fileOffer:
      case MessageTypes.fileAccept:
      case MessageTypes.fileReject:
      case MessageTypes.fileCancel:
      case MessageTypes.fileComplete:
        if (session != null) {
          await _fileTransferManager.handleIncomingMessage(
            session,
            message,
            senderPeerId,
          );
        }
      case MessageTypes.inputPointerMove:
        final dx = (message.payload['dx'] as num?)?.toDouble() ?? 0;
        final dy = (message.payload['dy'] as num?)?.toDouble() ?? 0;
        _recordSessionLog(
          SessionLogCategory.input,
          'Pointer move',
          detail: 'dx=${dx.toStringAsFixed(1)}, dy=${dy.toStringAsFixed(1)}',
          coalesceIfSameAction: true,
        );
        unawaited(_nativeBridge.simulatePointerMove(dx, dy));
      case MessageTypes.inputPointerClick:
        final button = (message.payload['button'] as String?) ?? 'left';
        final action = (message.payload['action'] as String?) ?? 'tap';
        _recordSessionLog(
          SessionLogCategory.input,
          'Pointer click',
          detail: '$button ($action)',
        );
        unawaited(_nativeBridge.simulatePointerClick(button, action));
      case MessageTypes.inputScroll:
        final dx = (message.payload['dx'] as num?)?.toDouble() ?? 0;
        final dy = (message.payload['dy'] as num?)?.toDouble() ?? 0;
        _recordSessionLog(
          SessionLogCategory.input,
          'Scroll',
          detail: 'dx=${dx.toStringAsFixed(1)}, dy=${dy.toStringAsFixed(1)}',
          coalesceIfSameAction: true,
        );
        unawaited(_nativeBridge.simulateScroll(dx, dy));
      case MessageTypes.inputText:
        final text = message.payload['text'] as String?;
        if (text != null) {
          _recordSessionLog(
            SessionLogCategory.input,
            'Text input',
            detail: '${text.length} chars ("${_previewText(text)}")',
          );
          unawaited(_nativeBridge.simulateTextInput(text));
        }
      case MessageTypes.inputKeyEvent:
        final key = message.payload['key'] as String?;
        final action = (message.payload['action'] as String?) ?? 'press';
        final modsRaw = message.payload['modifiers'];
        final mods = modsRaw is List
            ? modsRaw.whereType<String>().toList(growable: false)
            : const <String>[];
        if (key != null) {
          final modLabel = mods.isEmpty ? '' : '${mods.join('+')}+';
          _recordSessionLog(
            SessionLogCategory.input,
            'Key event',
            detail: '$modLabel$key ($action)',
          );
          unawaited(
            _nativeBridge.simulateKeyEvent(
              key: key,
              action: action,
              modifiers: mods,
            ),
          );
        }
      case MessageTypes.clipboardUpdate:
        final text = message.payload['text'] as String?;
        if (text != null) {
          _sharedClipboardText = text;
          _recordClipboardHistory(text);
          _recordSessionLog(
            SessionLogCategory.sync,
            'Clipboard updated',
            detail: '${text.length} chars ("${_previewText(text)}")',
          );
          unawaited(Clipboard.setData(ClipboardData(text: text)));
          _safeNotifyListeners();
        }
      case MessageTypes.mediaCommand:
        final action = message.payload['action'] as String?;
        if (action != null) {
          _recordSessionLog(
            SessionLogCategory.sync,
            'Media command',
            detail: action,
          );
          unawaited(_nativeBridge.sendMediaCommand(action));
        }
      case MessageTypes.deviceVolume:
        final level = (message.payload['level'] as num?)?.toDouble();
        if (level != null) {
          _remoteVolume = level.clamp(0.0, 1.0);
          _recordSessionLog(
            SessionLogCategory.sync,
            'Volume set',
            detail: '${(_remoteVolume * 100).round()}%',
          );
          unawaited(_nativeBridge.setVolume(_remoteVolume));
          _safeNotifyListeners();
        }
      case MessageTypes.deviceBrightness:
        final level = (message.payload['level'] as num?)?.toDouble();
        if (level != null) {
          _remoteBrightness = level.clamp(0.0, 1.0);
          _recordSessionLog(
            SessionLogCategory.sync,
            'Brightness set',
            detail: '${(_remoteBrightness * 100).round()}%',
          );
          unawaited(_nativeBridge.setBrightness(_remoteBrightness));
          _safeNotifyListeners();
        }
      case MessageTypes.notificationPush:
        final app = (message.payload['appName'] as String?) ?? 'App';
        final title = (message.payload['title'] as String?) ?? '';
        final body = (message.payload['body'] as String?) ?? '';
        _recentNotifications.insert(
          0,
          '$app: $title ${body.isEmpty ? '' : '- $body'}'.trim(),
        );
        if (_recentNotifications.length > 20) {
          _recentNotifications.removeLast();
        }
        _recordSessionLog(
          SessionLogCategory.sync,
          'Notification forwarded',
          detail: '$app: ${_previewText('$title $body')}',
        );
        _safeNotifyListeners();
      case MessageTypes.mirrorStart:
        _mirroringActive = true;
        _recordSessionLog(SessionLogCategory.mirror, 'Mirroring started');
        _safeNotifyListeners();
      case MessageTypes.mirrorStop:
        _mirroringActive = false;
        _recordSessionLog(SessionLogCategory.mirror, 'Mirroring stopped');
        _safeNotifyListeners();
      case MessageTypes.ping:
        final sentAtMs = message.payload['sentAtMs'];
        if (session != null && !session.isClosed) {
          session.sendMessage(_buildEnvelope(MessageTypes.pong, {
            if (sentAtMs != null) 'sentAtMs': sentAtMs,
          }));
        }
      case MessageTypes.pong:
        _pongTimeoutTimer?.cancel();
        _pongTimeoutTimer = null;
        final sentAtMs = message.payload['sentAtMs'];
        if (sentAtMs is int) {
          final rtt = DateTime.now().millisecondsSinceEpoch - sentAtMs;
          _latencyMs = rtt < 0 ? 0 : rtt;
          _safeNotifyListeners();
        }
    }
  }

  Future<void> _handlePairRequest(
    PeerSession session,
    ProtocolMessage message,
  ) async {
    final peerId = message.payload['deviceId'] as String?;
    final peerName = (message.payload['deviceName'] as String?) ?? 'Peer';
    final platform = DevicePlatform.fromWire(
      message.payload['platform'] as String?,
    );
    final clientFp = message.payload['certFingerprint'] as String?;
    final pinProof = message.payload['pinProof'] as String?;

    if (peerId == null || clientFp == null || pinProof == null) {
      session.sendMessage(_buildEnvelope(MessageTypes.pairResponse, {
        'accepted': false,
        'reason': 'Malformed pairing request',
      }));
      await session.close();
      return;
    }

    final validPin = IdentityService.verifyPinProof(
      expectedPin: pairingPin,
      clientFingerprint: clientFp,
      serverFingerprint: localFingerprint,
      providedProof: pinProof,
    );

    if (!validPin) {
      _recordSessionLog(
        SessionLogCategory.security,
        'Pairing rejected',
        detail: '$peerName (${session.remoteAddress}) — invalid PIN',
      );
      session.sendMessage(_buildEnvelope(MessageTypes.pairResponse, {
        'accepted': false,
        'reason': 'Invalid pairing PIN',
      }));
      await session.close();
      return;
    }

    final wasFirstPair = _trustedPeers.isEmpty;
    final pairSecret = _identityService.generatePairSecret();
    final peerBtAddress = message.payload['bluetoothAddress'] as String?;
    final record = TrustedPeerRecord(
      deviceId: peerId,
      deviceName: peerName,
      platform: platform,
      certFingerprint: clientFp,
      lastKnownAddress: session.remoteAddress,
      lastKnownPort: session.remotePort,
      pairedAtMs: DateTime.now().millisecondsSinceEpoch,
      pairSecret: pairSecret,
      pairedWifiName: _diagnostics.wifiName,
      pairedSubnetPrefix: _capturePairedSubnet(session.remoteAddress),
      pairedBluetoothAddress:
          (peerBtAddress != null && peerBtAddress.isNotEmpty)
              ? peerBtAddress
              : null,
    );
    _trustedPeers[peerId] = record;
    if (wasFirstPair) {
      _stealthMode = true;
    }
    _discoveryService.updatePrivacyConfig(
      pairSecrets: _activePairSecrets,
      stealthMode: _stealthMode,
    );
    await _persistIdentityState();
    if (_disposed) return;

    session.isAuthenticated = true;
    session.peerDeviceId = peerId;
    _activePeer = PeerDevice(
      deviceId: peerId,
      deviceName: peerName,
      platform: platform,
      address: session.remoteAddress,
      tcpPort: session.remotePort,
      certFingerprint: clientFp,
      capabilities: const {},
      lastSeen: DateTime.now(),
      isPaired: true,
      isConnected: true,
    );
    _syncDiscoveredPeersState();
    _updateRecoveryAndBackgroundState();
    _recordSessionLog(
      SessionLogCategory.security,
      'Device paired',
      detail:
          '$peerName (${session.remoteAddress}) • ID Code ${IdentityService.derivePairIdentificationCode(pairSecret)}',
    );

    session.sendMessage(_buildEnvelope(MessageTypes.pairResponse, {
      'accepted': true,
      'deviceId': localDeviceId,
      'deviceName': localDeviceName,
      'platform': localPlatform.name,
      'certFingerprint': localFingerprint,
      'pairSecret': pairSecret,
      if (_bluetoothStatus.localAddress != null)
        'bluetoothAddress': _bluetoothStatus.localAddress,
      'capabilities': localCapabilities.map((c) => c.name).toList(),
    }));
    _safeNotifyListeners();
  }

  void _handlePairHello(PeerSession session, ProtocolMessage message) {
    final encryptedRaw = message.payload['encryptedIdentity'];
    if (encryptedRaw is! Map<String, dynamic>) {
      _recordSessionLog(
        SessionLogCategory.security,
        'Reconnect rejected',
        detail: '${session.remoteAddress} — unencrypted handshake',
      );
      session.sendMessage(_buildEnvelope(MessageTypes.pairResponse, {
        'accepted': false,
        'reason': 'Encrypted pair identification required',
      }));
      unawaited(session.close());
      return;
    }

    TrustedPeerRecord? matched;
    String? remoteBtAddress;
    String? remoteWifiSsid;
    for (final candidate in _trustedPeers.values) {
      if (candidate.pairSecret.isEmpty) continue;
      final decrypted = BeaconCipher.decrypt(
        encryptedRaw,
        pairSecret: candidate.pairSecret,
        domain: BeaconCipher.identityDomain,
      );
      if (decrypted == null) continue;

      final peerId = decrypted['deviceId'] as String?;
      final peerFp = decrypted['certFingerprint'] as String?;
      final authProof = decrypted['authProof'] as String?;
      final pairIdCode = decrypted['pairIdCode'] as String?;
      if (peerId != candidate.deviceId ||
          peerFp != candidate.certFingerprint ||
          authProof == null ||
          pairIdCode == null) {
        continue;
      }

      final expectedProof = IdentityService.computeReconnectProof(
        pairSecret: candidate.pairSecret,
        clientDeviceId: candidate.deviceId,
        serverFingerprint: localFingerprint,
      );
      final expectedCode = IdentityService.derivePairIdentificationCode(
        candidate.pairSecret,
      );
      if (IdentityService.constantTimeEquals(expectedProof, authProof) &&
          IdentityService.constantTimeEquals(expectedCode, pairIdCode)) {
        matched = candidate;
        remoteBtAddress = decrypted['bluetoothAddress'] as String?;
        remoteWifiSsid = decrypted['wifiSsid'] as String?;
        break;
      }
    }

    if (matched == null) {
      _recordSessionLog(
        SessionLogCategory.security,
        'Reconnect rejected',
        detail: '${session.remoteAddress} — unknown or unpaired device',
      );
      session.sendMessage(_buildEnvelope(MessageTypes.pairResponse, {
        'accepted': false,
        'reason': 'Unknown or unpaired device',
      }));
      unawaited(session.close());
      return;
    }

    final updatedRecord = matched.copyWith(
      lastKnownAddress: session.remoteAddress,
      pairedWifiName:
          (remoteWifiSsid != null && remoteWifiSsid.isNotEmpty)
              ? remoteWifiSsid
              : _diagnostics.wifiName,
      pairedSubnetPrefix: _capturePairedSubnet(session.remoteAddress),
      pairedBluetoothAddress:
          (remoteBtAddress != null && remoteBtAddress.isNotEmpty)
              ? remoteBtAddress
              : null,
    );
    _trustedPeers[matched.deviceId] = updatedRecord;
    unawaited(_persistIdentityState());

    session.isAuthenticated = true;
    session.peerDeviceId = matched.deviceId;
    _activePeer = PeerDevice(
      deviceId: matched.deviceId,
      deviceName: matched.deviceName,
      platform: matched.platform,
      address: session.remoteAddress,
      tcpPort: session.remotePort,
      certFingerprint: matched.certFingerprint,
      capabilities: const {},
      lastSeen: DateTime.now(),
      isPaired: true,
      isConnected: true,
    );
    _syncDiscoveredPeersState();
    _updateRecoveryAndBackgroundState();
    _recordSessionLog(
      SessionLogCategory.security,
      'Encrypted reconnect authenticated',
      detail:
          '${matched.deviceName} (${session.remoteAddress}) • ID Code ${IdentityService.derivePairIdentificationCode(matched.pairSecret)}',
    );
    session.sendMessage(_buildEnvelope(MessageTypes.pairResponse, {
      'accepted': true,
      'deviceId': localDeviceId,
      'deviceName': localDeviceName,
      'platform': localPlatform.name,
      'certFingerprint': localFingerprint,
      if (_bluetoothStatus.localAddress != null)
        'bluetoothAddress': _bluetoothStatus.localAddress,
      'capabilities': localCapabilities.map((c) => c.name).toList(),
    }));
    _safeNotifyListeners();
  }

  Future<void> _handlePairResponse(
    PeerSession session,
    ProtocolMessage message,
    PeerDevice? pendingPeerMeta,
  ) async {
    final accepted = message.payload['accepted'] == true;
    if (!accepted) {
      _pairingError =
          (message.payload['reason'] as String?) ?? 'Pairing rejected by peer.';
      await disconnect();
      return;
    }

    final peerId = message.payload['deviceId'] as String?;
    final peerFp = (message.payload['certFingerprint'] as String?) ??
        session.observedServerFingerprint;
    if (peerId == null || peerFp == null) {
      await disconnect();
      return;
    }

    final peerName = (message.payload['deviceName'] as String?) ??
        pendingPeerMeta?.deviceName ??
        'Peer';
    final platform = DevicePlatform.fromWire(
      message.payload['platform'] as String?,
    );
    final newSecret = message.payload['pairSecret'] as String?;
    final peerBtAddress = message.payload['bluetoothAddress'] as String?;
    final isNewPair = newSecret != null && newSecret.isNotEmpty;
    final wasFirstPair = _trustedPeers.isEmpty;
    final existing = _trustedPeers[peerId];
    final effectiveSecret =
        isNewPair ? newSecret : existing?.pairSecret ?? '';

    _trustedPeers[peerId] = TrustedPeerRecord(
      deviceId: peerId,
      deviceName: peerName,
      platform: platform != DevicePlatform.unknown
          ? platform
          : (pendingPeerMeta?.platform ?? DevicePlatform.unknown),
      certFingerprint: peerFp,
      lastKnownAddress: session.remoteAddress,
      lastKnownPort: pendingPeerMeta?.tcpPort ?? session.remotePort,
      pairedAtMs: existing?.pairedAtMs ?? DateTime.now().millisecondsSinceEpoch,
      pairSecret: effectiveSecret,
      pairedWifiName: _diagnostics.wifiName ?? existing?.pairedWifiName,
      pairedSubnetPrefix:
          _capturePairedSubnet(session.remoteAddress) ??
          existing?.pairedSubnetPrefix,
      pairedBluetoothAddress:
          (peerBtAddress != null && peerBtAddress.isNotEmpty)
              ? peerBtAddress
              : existing?.pairedBluetoothAddress,
    );
    if (isNewPair && wasFirstPair) {
      _stealthMode = true;
    }
    _discoveryService.updatePrivacyConfig(
      pairSecrets: _activePairSecrets,
      stealthMode: _stealthMode,
    );
    await _persistIdentityState();
    if (_disposed) return;

    session.isAuthenticated = true;
    session.peerDeviceId = peerId;
    _pairingError = null;
    _activePeer = PeerDevice(
      deviceId: peerId,
      deviceName: peerName,
      platform: platform,
      address: session.remoteAddress,
      tcpPort: session.remotePort,
      certFingerprint: peerFp,
      capabilities: const {},
      lastSeen: DateTime.now(),
      isPaired: true,
      isConnected: true,
    );
    _syncDiscoveredPeersState();
    _updateRecoveryAndBackgroundState();
    _safeNotifyListeners();
  }

  Future<void> _persistIdentityState() {
    if (_disposed) return _identityPersistQueue;
    final current = _identityState;
    if (current == null) return _identityPersistQueue;
    final updated = LocalIdentityState(
      deviceId: current.deviceId,
      certificatePem: current.certificatePem,
      privateKeyPem: current.privateKeyPem,
      sha256Fingerprint: current.sha256Fingerprint,
      stealthMode: _stealthMode,
      trustedPeers: Map<String, TrustedPeerRecord>.from(_trustedPeers),
      gestureMacros: {
        for (final entry in _gestureMacros.entries) entry.key.name: entry.value,
      },
    );
    _identityState = updated;
    _identityPersistQueue = _identityPersistQueue.then(
      (_) => _identityStore.save(updated),
    );
    return _identityPersistQueue;
  }

  void setSyncHardwareVolumeAndMedia(bool enabled) {
    _syncHardwareVolumeAndMedia = enabled;
    _updateRecoveryAndBackgroundState();
    _safeNotifyListeners();
  }

  void _handleHardwareControlEvent(HardwareControlEvent event) {
    if (!isControllerRole || !isConnected) return;
    if (event.type == 'system' && event.action == 'disconnect') {
      unawaited(disconnect());
      return;
    }
    if (!_syncHardwareVolumeAndMedia) return;
    sendMediaCommand(event.action);
    if (event.type == 'volume' && event.level != null) {
      _remoteVolume = event.level!.clamp(0.0, 1.0);
      _safeNotifyListeners();
    }
  }

  Future<void> setGestureMacro(
    ControllerGesture gesture,
    GestureMacro? macro,
  ) async {
    if (macro == null || !macro.isAssigned) {
      _gestureMacros.remove(gesture);
    } else {
      _gestureMacros[gesture] = macro;
    }
    _safeNotifyListeners();
    await _persistIdentityState();
  }

  Future<void> applyGestureProfile(GestureMacroProfile profile) async {
    _gestureMacros
      ..clear()
      ..addAll(profile.assignments);
    _lastTriggeredGestureLabel = 'Applied ${profile.name} profile';
    _safeNotifyListeners();
    await _persistIdentityState();
  }

  Future<void> triggerControllerGesture(ControllerGesture gesture) async {
    final macro = _gestureMacros[gesture];
    if (macro == null || !macro.isAssigned) {
      _lastTriggeredGestureLabel = '${gesture.label} (unassigned)';
      _safeNotifyListeners();
      return;
    }
    _lastTriggeredGestureLabel = '${gesture.label} → ${macro.name}';
    _safeNotifyListeners();
    await executeMacro(macro);
  }

  Future<void> executeMacro(GestureMacro macro) async {
    switch (macro.kind) {
      case MacroActionKind.none:
        return;
      case MacroActionKind.keyCombo:
        final key = macro.key;
        if (key != null && key.isNotEmpty) {
          sendKeyEvent(key, modifiers: macro.modifiers);
        }
      case MacroActionKind.mediaCommand:
        final action = macro.mediaAction;
        if (action != null && action.isNotEmpty) {
          sendMediaCommand(action);
        }
      case MacroActionKind.mouseClick:
        final button = macro.mouseButton ?? 'left';
        if (button == 'doubleLeft') {
          sendPointerClick('left');
          sendPointerClick('left');
        } else {
          sendPointerClick(button);
        }
      case MacroActionKind.textSnippet:
        final text = macro.text;
        if (text != null && text.isNotEmpty) {
          sendTextInput(text);
        }
      case MacroActionKind.macroSequence:
        for (var i = 0; i < macro.steps.length; i++) {
          await executeMacro(macro.steps[i]);
          if (i + 1 < macro.steps.length) {
            await Future<void>.delayed(const Duration(milliseconds: 25));
          }
        }
    }
  }

  void sendPointerMove(double dx, double dy) {
    if (!isConnected || (dx == 0 && dy == 0)) return;
    if (_moveCoalesceTimer == null) {
      _sendIfConnected(MessageTypes.inputPointerMove, {'dx': dx, 'dy': dy});
      _moveCoalesceTimer = Timer(const Duration(milliseconds: 8), () {
        _moveCoalesceTimer = null;
        if (_pendingMoveDx != 0 || _pendingMoveDy != 0) {
          final tx = _pendingMoveDx;
          final ty = _pendingMoveDy;
          _pendingMoveDx = 0;
          _pendingMoveDy = 0;
          _sendIfConnected(
            MessageTypes.inputPointerMove,
            {'dx': tx, 'dy': ty},
          );
        }
      });
    } else {
      _pendingMoveDx += dx;
      _pendingMoveDy += dy;
    }
  }

  void sendPointerClick(String button, {String action = 'tap'}) {
    _sendIfConnected(
      MessageTypes.inputPointerClick,
      {'button': button, 'action': action},
    );
  }

  void sendScroll(double dx, double dy) {
    if (!isConnected || (dx == 0 && dy == 0)) return;
    if (_scrollCoalesceTimer == null) {
      _sendIfConnected(MessageTypes.inputScroll, {'dx': dx, 'dy': dy});
      _scrollCoalesceTimer = Timer(const Duration(milliseconds: 8), () {
        _scrollCoalesceTimer = null;
        if (_pendingScrollDx != 0 || _pendingScrollDy != 0) {
          final tx = _pendingScrollDx;
          final ty = _pendingScrollDy;
          _pendingScrollDx = 0;
          _pendingScrollDy = 0;
          _sendIfConnected(MessageTypes.inputScroll, {'dx': tx, 'dy': ty});
        }
      });
    } else {
      _pendingScrollDx += dx;
      _pendingScrollDy += dy;
    }
  }

  void sendTextInput(String text) {
    if (text.isEmpty) return;
    _sendIfConnected(MessageTypes.inputText, {'text': text});
  }

  void sendKeyEvent(
    String key, {
    String action = 'press',
    List<String> modifiers = const [],
  }) {
    _sendIfConnected(MessageTypes.inputKeyEvent, {
      'key': key,
      'action': action,
      'modifiers': modifiers,
    });
  }

  Future<void> pushLocalClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text ?? '';
    pushClipboardText(text);
  }

  void pushClipboardText(String text) {
    _sharedClipboardText = text;
    _recordClipboardHistory(text);
    _sendIfConnected(MessageTypes.clipboardUpdate, {
      'text': text,
      'originDeviceId': localDeviceId,
    });
    _safeNotifyListeners();
  }

  void clearClipboardHistory() {
    _clipboardHistory.clear();
    _safeNotifyListeners();
  }

  void _recordClipboardHistory(String text) {
    if (text.isEmpty) return;
    _clipboardHistory.remove(text);
    _clipboardHistory.insert(0, text);
    if (_clipboardHistory.length > _maxClipboardHistory) {
      _clipboardHistory.removeLast();
    }
  }

  void setClipboardAutoSync(bool enabled) {
    _clipboardAutoSync = enabled;
    _clipboardPollTimer?.cancel();
    _clipboardPollTimer = null;
    if (enabled) {
      _clipboardPollTimer = Timer.periodic(
        const Duration(seconds: 2),
        (_) => unawaited(_pollClipboard()),
      );
    }
    _safeNotifyListeners();
  }

  Future<void> _pollClipboard() async {
    if (!isConnected || !_clipboardAutoSync) return;
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text ?? '';
      if (text.isNotEmpty && text != _sharedClipboardText) {
        _sharedClipboardText = text;
        _recordClipboardHistory(text);
        _sendIfConnected(MessageTypes.clipboardUpdate, {
          'text': text,
          'originDeviceId': localDeviceId,
        });
        _safeNotifyListeners();
      }
    } on PlatformException {
      // Ignore transient clipboard lock on mobile/desktop.
    }
  }

  void pushNotification({
    required String appName,
    required String title,
    String body = '',
  }) {
    _sendIfConnected(MessageTypes.notificationPush, {
      'appName': appName,
      'title': title,
      'body': body,
      'timestampMs': DateTime.now().millisecondsSinceEpoch,
    });
  }

  void clearNotifications() {
    _recentNotifications.clear();
    _safeNotifyListeners();
  }

  Future<void> refreshPermissions() async {
    _permissions = await _nativeBridge.checkPermissions();
    _safeNotifyListeners();
  }

  Future<void> requestRuntimePermissions() async {
    _permissions = await _nativeBridge.requestPermissions();
    _safeNotifyListeners();
  }

  void sendMediaCommand(String action) {
    _sendIfConnected(MessageTypes.mediaCommand, {'action': action});
  }

  void setRemoteVolume(double level) {
    _remoteVolume = level.clamp(0.0, 1.0);
    _sendIfConnected(MessageTypes.deviceVolume, {'level': _remoteVolume});
    _safeNotifyListeners();
  }

  void setRemoteBrightness(double level) {
    _remoteBrightness = level.clamp(0.0, 1.0);
    _sendIfConnected(
      MessageTypes.deviceBrightness,
      {'level': _remoteBrightness},
    );
    _safeNotifyListeners();
  }

  void setAutoAcceptFiles(bool enabled) {
    _fileTransferManager.autoAcceptFromTrusted = enabled;
    _safeNotifyListeners();
  }

  Future<void> sendFile(File file) async {
    await _fileTransferManager.enqueueAndOfferFile(
      file: file,
      session: isConnected ? _activeSession : null,
      peerId: _activePeer?.deviceId ?? 'unassigned',
    );
  }

  Future<void> acceptFileTransfer(String transferId) =>
      _fileTransferManager.acceptIncomingTransfer(transferId, _activeSession);

  Future<void> rejectFileTransfer(String transferId) =>
      _fileTransferManager.rejectIncomingTransfer(transferId, _activeSession);

  void pauseFileTransfer(String transferId) =>
      _fileTransferManager.pauseTransfer(transferId);

  void resumeFileTransfer(String transferId) =>
      _fileTransferManager.resumeTransfer(transferId, _activeSession);

  Future<void> cancelFileTransfer(String transferId) =>
      _fileTransferManager.cancelTransfer(transferId, _activeSession);

  void clearCompletedTransfers() =>
      _fileTransferManager.clearCompletedTransfers();

  Future<void> openFileLocation(String filePath) async {
    if (!localPlatform.isDesktop) return;
    final dirPath = File(filePath).parent.path;
    try {
      if (Platform.isLinux) {
        await Process.start('xdg-open', [dirPath]);
      } else if (Platform.isMacOS) {
        await Process.start('open', ['-R', filePath]);
      } else if (Platform.isWindows) {
        await Process.start('explorer.exe', ['/select,$filePath']);
      }
    } on ProcessException {
      // Ignore if desktop file manager launcher is unavailable.
    }
  }

  Future<void> toggleMirroring() async {
    if (_mirroringActive) {
      _mirroringActive = false;
      _sendIfConnected(MessageTypes.mirrorStop, {'streamId': 'primary'});
      await _nativeBridge.stopScreenMirror();
    } else {
      _mirroringActive = true;
      _sendIfConnected(MessageTypes.mirrorStart, {'streamId': 'primary'});
      await _nativeBridge.startAndroidScreenMirror();
    }
    _safeNotifyListeners();
  }

  void sendMirrorFrame(ScreenVideoFrame frame) {
    if (!isConnected) return;
    _activeSession?.sendVideoFrame(frame);
  }

  Future<void> refreshAdbStatus() async {
    _adbStatus = await _adbBridge.checkToolchain();
    if (_adbStatus.adbAvailable) {
      _adbDevices = await _adbBridge.listDevices();
    } else {
      _adbDevices = const [];
    }
    _safeNotifyListeners();
  }

  Future<void> connectAdbWireless(String host, {int port = 5555}) async {
    final (ok, msg) = await _adbBridge.connectWireless(host, port: port);
    _adbStatusMessage = msg;
    if (ok) {
      _adbDevices = await _adbBridge.listDevices();
    }
    _safeNotifyListeners();
  }

  Future<void> launchScrcpy({String? serial}) async {
    final (_, msg) = await _adbBridge.launchScrcpy(serial: serial);
    _adbStatusMessage = msg;
    _safeNotifyListeners();
  }

  void _sendIfConnected(String type, Map<String, dynamic> payload) {
    if (!isConnected) return;
    _sendEnvelope(type, payload);
  }

  ProtocolMessage _buildEnvelope(String type, Map<String, dynamic> payload) {
    return ProtocolMessage(
      id: _identityService.generateUuidV4(),
      type: type,
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      payload: payload,
    );
  }

  void _sendEnvelope(String type, Map<String, dynamic> payload) {
    final envelope = _buildEnvelope(type, payload);
    final session = _activeSession;
    if (session != null && !session.isClosed) {
      session.sendMessage(envelope);
      return;
    }
    if (_bluetoothConnected && _bluetoothPeerDeviceId != null) {
      final trusted = _trustedPeers[_bluetoothPeerDeviceId!];
      if (trusted != null && trusted.pairSecret.isNotEmpty) {
        final raw = _bluetoothBridge.encodeEncryptedFrame(
          pairSecret: trusted.pairSecret,
          senderDeviceId: localDeviceId,
          message: envelope,
          wifiSsid: _diagnostics.wifiName,
          lanAddress: _diagnostics.localAddresses.isNotEmpty
              ? _diagnostics.localAddresses.first
              : null,
          tcpPort: _transportServer.boundPort,
        );
        unawaited(_bluetoothBridge.sendRawFrame(raw));
      }
    }
  }

  String? _capturePairedSubnet(String remoteAddress) {
    if (remoteAddress == '127.0.0.1') return '127.0.0';
    if (_diagnostics.subnetPrefixes.isNotEmpty) {
      return _diagnostics.subnetPrefixes.first;
    }
    return NetworkDiagnostics.extractSubnetPrefix(remoteAddress);
  }

  Future<void> _attemptBluetoothFallback() async {
    if (!_bluetoothFallbackEnabled || _bluetoothConnected) return;
    await refreshBluetoothStatus();
    if (!_bluetoothStatus.enabled) return;

    for (final trusted in _trustedPeers.values) {
      final addr = trusted.pairedBluetoothAddress;
      if (addr != null && addr.isNotEmpty) {
        final ok = await connectBluetoothToPeer(trusted);
        if (ok) return;
      }
    }
  }

  Future<bool> connectBluetoothToPeer(
    TrustedPeerRecord trusted, {
    String? overrideAddress,
  }) async {
    final address = overrideAddress ?? trusted.pairedBluetoothAddress;
    if (address == null || address.isEmpty || trusted.pairSecret.isEmpty) {
      return false;
    }
    final connected = await _bluetoothBridge.connect(address);
    if (!connected) return false;

    if (trusted.pairedBluetoothAddress != address) {
      _trustedPeers[trusted.deviceId] = trusted.copyWith(
        pairedBluetoothAddress: address,
      );
      unawaited(_persistIdentityState());
    }

    _bluetoothConnected = true;
    _bluetoothPeerDeviceId = trusted.deviceId;
    _activePeer ??= PeerDevice(
      deviceId: trusted.deviceId,
      deviceName: trusted.deviceName,
      platform: trusted.platform,
      address: address,
      tcpPort: trusted.lastKnownPort,
      certFingerprint: trusted.certFingerprint,
      capabilities: const {},
      lastSeen: DateTime.now(),
      isPaired: true,
      isConnected: true,
    );

    final hello = _buildEnvelope(MessageTypes.pairHello, {
      'pairIdCode': IdentityService.derivePairIdentificationCode(
        trusted.pairSecret,
      ),
    });
    final raw = _bluetoothBridge.encodeEncryptedFrame(
      pairSecret: trusted.pairSecret,
      senderDeviceId: localDeviceId,
      message: hello,
      wifiSsid: _diagnostics.wifiName,
      lanAddress: _diagnostics.localAddresses.isNotEmpty
          ? _diagnostics.localAddresses.first
          : null,
      tcpPort: _transportServer.boundPort,
    );
    await _bluetoothBridge.sendRawFrame(raw);
    _updateRecoveryAndBackgroundState();
    _safeNotifyListeners();
    return true;
  }

  Future<void> _handleBluetoothRawFrame(Uint8List bytes) async {
    TrustedPeerRecord? matched;
    BluetoothDecodedEnvelope? decoded;
    for (final candidate in _trustedPeers.values) {
      if (candidate.pairSecret.isEmpty) continue;
      final env = _bluetoothBridge.decodeEncryptedFrame(
        bytes,
        pairSecret: candidate.pairSecret,
        expectedSenderDeviceId: candidate.deviceId,
      );
      if (env != null) {
        matched = candidate;
        decoded = env;
        break;
      }
    }
    if (matched == null || decoded == null) return;

    _bluetoothConnected = true;
    _bluetoothPeerDeviceId = matched.deviceId;
    var updated = matched;
    var changed = false;
    if (decoded.lanAddress != null &&
        decoded.lanAddress!.isNotEmpty &&
        decoded.lanAddress != matched.lastKnownAddress) {
      updated = updated.copyWith(lastKnownAddress: decoded.lanAddress);
      changed = true;
    }
    if (decoded.tcpPort != null && decoded.tcpPort != matched.lastKnownPort) {
      updated = updated.copyWith(lastKnownPort: decoded.tcpPort);
      changed = true;
    }
    if (decoded.wifiSsid != null &&
        decoded.wifiSsid!.isNotEmpty &&
        decoded.wifiSsid != matched.pairedWifiName) {
      updated = updated.copyWith(pairedWifiName: decoded.wifiSsid);
      changed = true;
    }
    if (changed) {
      _trustedPeers[matched.deviceId] = updated;
      unawaited(_persistIdentityState());
    }

    _activePeer ??= PeerDevice(
      deviceId: updated.deviceId,
      deviceName: updated.deviceName,
      platform: updated.platform,
      address: updated.lastKnownAddress,
      tcpPort: updated.lastKnownPort,
      certFingerprint: updated.certFingerprint,
      capabilities: const {},
      lastSeen: DateTime.now(),
      isPaired: true,
      isConnected: true,
    );

    if (decoded.message.type != MessageTypes.pairHello) {
      await _handleAuthenticatedMessage(
        decoded.message,
        senderPeerId: matched.deviceId,
      );
    } else {
      _recordSessionLog(
        SessionLogCategory.security,
        'Bluetooth pair authenticated',
        detail: '${matched.deviceName} • ID Code ${decoded.pairIdCode}',
      );
      if (isControllerRole &&
          !isWifiConnected &&
          isOnPairedWifiFor(updated)) {
        unawaited(_attemptAutoConnectTrustedPeers());
      }
    }
    _updateRecoveryAndBackgroundState();
    _safeNotifyListeners();
  }

  void _updateRecoveryAndBackgroundState() {
    if (isWifiConnected) {
      _recoveryState = ConnectionRecoveryState.connectedWifi;
      _waitingWifiName = null;
    } else if (_bluetoothConnected) {
      _recoveryState = ConnectionRecoveryState.connectedBluetooth;
    } else if (_trustedPeers.isEmpty || _userPausedReconnect) {
      _recoveryState = ConnectionRecoveryState.idle;
      _waitingWifiName = null;
    } else if (_recoveryState != ConnectionRecoveryState.waitingForSameWifi &&
        _recoveryState != ConnectionRecoveryState.reconnecting) {
      _recoveryState = ConnectionRecoveryState.reconnecting;
    }

    if (!isControllerRole || !_servicesRunning) return;

    final shouldRunBg = _backgroundKeepAlive &&
        (isConnected ||
            _recoveryState == ConnectionRecoveryState.waitingForSameWifi ||
            _recoveryState == ConnectionRecoveryState.reconnecting);
    final statusText = switch (_recoveryState) {
      ConnectionRecoveryState.connectedWifi =>
        'Connected to ${_activePeer?.deviceName ?? 'Receiver'} over Wi-Fi',
      ConnectionRecoveryState.connectedBluetooth =>
        'Connected to ${_activePeer?.deviceName ?? 'Receiver'} over Bluetooth',
      ConnectionRecoveryState.waitingForSameWifi =>
        'Out of range — waiting for Wi-Fi (${_waitingWifiName ?? 'paired network'})',
      ConnectionRecoveryState.reconnecting =>
        'Reconnecting to paired receiver...',
      ConnectionRecoveryState.idle => 'Idle',
    };
    unawaited(
      _nativeBridge.setHardwareSyncActive(
        isConnected && _syncHardwareVolumeAndMedia,
      ),
    );
    unawaited(
      _nativeBridge.setBackgroundServiceState(
        active: shouldRunBg,
        title: isConnected ? 'Control Active' : 'Control Waiting',
        statusText: statusText,
      ),
    );
  }

  static String _defaultDeviceName(DevicePlatform platform) {
    try {
      final host = Platform.localHostname;
      if (host.isNotEmpty) return host;
    } on UnsupportedError {
      // Fallback when localHostname is unavailable.
    }
    return '${platform.displayLabel} Device';
  }

  void _safeNotifyListeners() {
    if (!_disposed) {
      notifyListeners();
    }
  }
  void _startHeartbeat(PeerSession session) {
    _stopHeartbeat();
    _heartbeatTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (_disposed || _activeSession != session || session.isClosed) {
        _stopHeartbeat();
        return;
      }
      if (!session.isAuthenticated) return;
      session.sendMessage(_buildEnvelope(MessageTypes.ping, {
        'sentAtMs': DateTime.now().millisecondsSinceEpoch,
      }));
      _pongTimeoutTimer?.cancel();
      _pongTimeoutTimer = Timer(const Duration(seconds: 6), () {
        if (_activeSession == session && !session.isClosed) {
          unawaited(session.close());
        }
      });
    });
  }

  void _stopHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _pongTimeoutTimer?.cancel();
    _pongTimeoutTimer = null;
  }

  void _flushPendingInput() {
    _moveCoalesceTimer?.cancel();
    _moveCoalesceTimer = null;
    _scrollCoalesceTimer?.cancel();
    _scrollCoalesceTimer = null;
    _pendingMoveDx = 0;
    _pendingMoveDy = 0;
    _pendingScrollDx = 0;
    _pendingScrollDy = 0;
  }

  /// Awaits all open sockets, background writes, and file handles to close
  /// cleanly (needed on Windows before deleting temporary test directories).
  Future<void> disposeAsync() => _disposeFuture ??= _performDispose();

  Future<void> _performDispose() async {
    _disposed = true;
    _clipboardPollTimer?.cancel();
    _autoReconnectTimer?.cancel();
    _stopHeartbeat();
    _flushPendingInput();
    await _nativeNotificationSub?.cancel();
    await _networkEventSub?.cancel();
    await _bluetoothFrameSub?.cancel();
    await _hardwareEventSub?.cancel();
    await _nativeBridge.setHardwareSyncActive(false);
    await _discoverySub?.cancel();
    await _incomingSessionSub?.cancel();
    await _sessionMessagesSub?.cancel();
    await _sessionChunksSub?.cancel();
    await _sessionVideoSub?.cancel();
    await _fileTransferManager.dispose();
    await _activeSession?.close();
    await _bluetoothBridge.disconnect();
    await _discoveryService.stop();
    await _transportServer.stop();
    await _sessionLogWriteQueue.catchError((Object _) {});
    await _identityPersistQueue.catchError((Object _) {});
  }

  @override
  void dispose() {
    if (!_disposed) {
      unawaited(disposeAsync());
    }
    super.dispose();
  }
}
