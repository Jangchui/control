import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import '../config/app_config.dart';
import '../crypto/identity_service.dart';
import '../protocol/frame_codec.dart';
import '../protocol/protocol_message.dart';

/// Represents an active framed TLS connection to a LAN peer.
class PeerSession {
  PeerSession({
    required Socket socket,
    FrameCodec? codec,
    this.observedServerFingerprint,
    this.isIncoming = false,
  })  : _socket = socket,
        _codec = codec ?? const FrameCodec(),
        remoteAddress = socket.remoteAddress.address,
        remotePort = socket.remotePort {
    _subscription = _socket.listen(
      _onData,
      onError: (Object error, StackTrace stack) {
        if (!_messagesController.isClosed) {
          _messagesController.addError(error, stack);
        }
      },
      onDone: close,
      cancelOnError: true,
    );
  }

  final Socket _socket;
  final FrameCodec _codec;
  final FrameDecoder _decoder = FrameDecoder();
  final String remoteAddress;
  final int remotePort;
  final String? observedServerFingerprint;
  final bool isIncoming;

  /// Becomes `true` once mutual pairing or reconnect proof is verified.
  bool isAuthenticated = false;
  String? peerDeviceId;

  final StreamController<ProtocolMessage> _messagesController =
      StreamController<ProtocolMessage>.broadcast();
  final StreamController<BinaryFileChunk> _chunksController =
      StreamController<BinaryFileChunk>.broadcast();
  final StreamController<ScreenVideoFrame> _videoController =
      StreamController<ScreenVideoFrame>.broadcast();
  final StreamController<void> _closedController =
      StreamController<void>.broadcast();

  StreamSubscription<Uint8List>? _subscription;
  bool _isClosed = false;

  bool get isClosed => _isClosed;
  Stream<ProtocolMessage> get messages => _messagesController.stream;
  Stream<BinaryFileChunk> get binaryChunks => _chunksController.stream;
  Stream<ScreenVideoFrame> get videoFrames => _videoController.stream;
  Stream<void> get onClosed => _closedController.stream;

  void sendMessage(ProtocolMessage message) {
    if (_isClosed) {
      throw StateError('Cannot send message on a closed PeerSession.');
    }
    final framed = _codec.encode(FrameType.json, message.encodeUtf8());
    _socket.add(framed);
  }

  void sendBinaryChunk(BinaryFileChunk chunk) {
    if (_isClosed) {
      throw StateError('Cannot send binary chunk on a closed PeerSession.');
    }
    final framed = _codec.encode(FrameType.binary, chunk.encode());
    _socket.add(framed);
  }

  void sendVideoFrame(ScreenVideoFrame frame) {
    if (_isClosed) {
      throw StateError('Cannot send video frame on a closed PeerSession.');
    }
    final framed = _codec.encode(FrameType.video, frame.encode());
    _socket.add(framed);
  }

  /// Flushes buffered socket writes (used to pace large transfers).
  Future<void> flush() async {
    if (_isClosed) return;
    try {
      await _socket.flush();
    } on SocketException {
      // Ignore flush errors on closing sockets.
    } on StateError {
      // Ignore when socket is already closed.
    }
  }

  void _onData(Uint8List data) {
    try {
      final frames = _decoder.addChunk(data);
      for (final frame in frames) {
        switch (frame.type) {
          case FrameType.json:
            final message = ProtocolMessage.decodeUtf8(frame.payload);
            if (!_messagesController.isClosed) {
              _messagesController.add(message);
            }
          case FrameType.binary:
            final chunk = BinaryFileChunk.decode(frame.payload);
            if (!_chunksController.isClosed) {
              _chunksController.add(chunk);
            }
          case FrameType.video:
            final videoFrame = ScreenVideoFrame.decode(frame.payload);
            if (!_videoController.isClosed) {
              _videoController.add(videoFrame);
            }
        }
      }
    } on FormatException catch (error, stack) {
      if (!_messagesController.isClosed) {
        _messagesController.addError(error, stack);
      }
      unawaited(close());
    }
  }

  Future<void> close() async {
    if (_isClosed) return;
    _isClosed = true;
    await _subscription?.cancel();
    _socket.destroy();
    if (!_closedController.isClosed) {
      _closedController.add(null);
      await _closedController.close();
    }
    await _messagesController.close();
    await _chunksController.close();
    await _videoController.close();
  }
}

/// Exception thrown when a peer presents an unexpected TLS certificate.
class CertificatePinningException implements Exception {
  CertificatePinningException({
    required this.expectedFingerprint,
    required this.actualFingerprint,
  });

  final String expectedFingerprint;
  final String actualFingerprint;

  @override
  String toString() =>
      'CertificatePinningException(expected: $expectedFingerprint, actual: $actualFingerprint)';
}

/// Local TLS 1.3 server/client transport with SHA-256 certificate pinning.
class LocalTransportServer {
  LocalTransportServer({this.port = AppConfig.transportPort});

  final int port;
  SecureServerSocket? _server;

  final StreamController<PeerSession> _incomingSessions =
      StreamController<PeerSession>.broadcast();

  Stream<PeerSession> get incomingSessions => _incomingSessions.stream;
  int? get boundPort => _server?.port;

  Future<void> start({
    required SecurityContext securityContext,
    InternetAddress? bindAddress,
  }) async {
    await stop();
    final targetAddress = bindAddress ?? InternetAddress.anyIPv4;
    late final SecureServerSocket server;
    try {
      server = await SecureServerSocket.bind(
        targetAddress,
        port,
        securityContext,
        shared: true,
      );
    } on SocketException {
      if (port == 0) rethrow;
      // Fallback to an available ephemeral port if default port is excluded/busy.
      server = await SecureServerSocket.bind(
        targetAddress,
        0,
        securityContext,
        shared: true,
      );
    }
    _server = server;
    server.listen(
      (SecureSocket socket) {
        if (!_incomingSessions.isClosed) {
          _incomingSessions.add(
            PeerSession(socket: socket, isIncoming: true),
          );
        } else {
          socket.destroy();
        }
      },
      onError: (Object error, StackTrace stack) {
        // Ignore aborted client TLS handshakes (e.g. failed cert pinning or port probes)
        // so one bad peer does not bring down the LAN listener.
      },
    );
  }

  /// Connects over TLS to [host]:[remotePort].
  ///
  /// When [expectedFingerprint] is provided (paired peer or QR pairing),
  /// connections whose TLS certificate SHA-256 does not match are aborted at
  /// handshake time. When [allowProvisionalTrust] is true (PIN pairing), the
  /// observed server fingerprint is attached to the returned [PeerSession] so
  /// the pairing proof can bind to it.
  Future<PeerSession> connect(
    String host,
    int remotePort, {
    String? expectedFingerprint,
    bool allowProvisionalTrust = false,
    Duration timeout = const Duration(seconds: 5),
  }) async {
    String? observedFingerprint;
    CertificatePinningException? pinningError;

    final SecureSocket socket;
    try {
      socket = await SecureSocket.connect(
        host,
        remotePort,
        context: SecurityContext(withTrustedRoots: false),
        timeout: timeout,
        onBadCertificate: (X509Certificate cert) {
          final actual = IdentityService.fingerprintFromCertificate(cert);
          observedFingerprint = actual;
          if (expectedFingerprint != null) {
            final matches = IdentityService.constantTimeEquals(
              actual,
              expectedFingerprint,
            );
            if (!matches) {
              pinningError = CertificatePinningException(
                expectedFingerprint: expectedFingerprint,
                actualFingerprint: actual,
              );
            }
            return matches;
          }
          return allowProvisionalTrust;
        },
      );
    } on HandshakeException {
      if (pinningError != null) {
        throw pinningError!;
      }
      rethrow;
    }

    if (pinningError != null) {
      socket.destroy();
      throw pinningError!;
    }

    if (observedFingerprint == null && socket.peerCertificate != null) {
      observedFingerprint = IdentityService.fingerprintFromCertificate(
        socket.peerCertificate!,
      );
    }

    return PeerSession(
      socket: socket,
      observedServerFingerprint: observedFingerprint,
      isIncoming: false,
    );
  }

  Future<void> stop() async {
    await _server?.close();
    _server = null;
  }

  Future<void> dispose() async {
    await stop();
    await _incomingSessions.close();
  }
}
