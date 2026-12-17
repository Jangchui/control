import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:control/core/crypto/identity_store.dart';
import 'package:control/core/discovery/discovery_service.dart';
import 'package:control/core/models/device.dart';
import 'package:control/core/models/transfer.dart';
import 'package:control/core/protocol/protocol_message.dart';
import 'package:control/core/state/control_controller.dart';
import 'package:control/core/transport/local_transport.dart';
import 'package:control/features/files/file_transfer_manager.dart';
import 'package:flutter_test/flutter_test.dart';

class _NoopDiscoveryService implements DiscoveryService {
  final StreamController<List<PeerDevice>> _controller =
      StreamController<List<PeerDevice>>.broadcast();

  @override
  bool get isMdnsActive => false;

  @override
  bool get isUdpActive => false;

  @override
  Stream<List<PeerDevice>> get peersStream => _controller.stream;

  @override
  Future<void> start({
    required String localDeviceId,
    required String localDeviceName,
    required DevicePlatform localPlatform,
    required int tcpPort,
    required String certFingerprint,
    required Set<DeviceCapability> capabilities,
    List<String> pairSecrets = const [],
    bool stealthMode = false,
  }) async {}

  @override
  void updatePrivacyConfig({
    required List<String> pairSecrets,
    required bool stealthMode,
  }) {}

  @override
  Future<void> stop() async {}
}

Future<(ControlController, ControlController)> _createPairedControllers({
  required Directory serverDir,
  required Directory clientDir,
  required Directory serverRecvDir,
  required Directory clientRecvDir,
}) async {
  final server = ControlController(
    identityStore: IdentityStore(storageDirectory: serverDir),
    discoveryService: _NoopDiscoveryService(),
    transportServer: LocalTransportServer(port: 0),
    receiveDirectory: serverRecvDir,
    localPlatform: DevicePlatform.linux,
    localDeviceName: 'ServerPC',
  );
  final client = ControlController(
    identityStore: IdentityStore(storageDirectory: clientDir),
    discoveryService: _NoopDiscoveryService(),
    transportServer: LocalTransportServer(port: 0),
    receiveDirectory: clientRecvDir,
    localPlatform: DevicePlatform.android,
    localDeviceName: 'ClientPhone',
  );

  await server.startServices(bindAddress: InternetAddress.loopbackIPv4);
  await client.startServices(bindAddress: InternetAddress.loopbackIPv4);

  final qr = server.buildPairingPayload();
  await client.pairFromQrPayload(
    qr,
    overrideHost: InternetAddress.loopbackIPv4.address,
  );
  await Future<void>.delayed(const Duration(milliseconds: 150));
  expect(client.isConnected, isTrue);
  expect(server.isConnected, isTrue);

  return (server, client);
}

void main() {
  group('FileTransferManager unit checks', () {
    test('sanitizes untrusted filenames against path traversal', () {
      expect(
        FileTransferManager.sanitizeFileName('../../etc/passwd'),
        'passwd',
      );
      expect(
        FileTransferManager.sanitizeFileName(r'C:\Users\alice\report.pdf'),
        'report.pdf',
      );
      expect(
        FileTransferManager.sanitizeFileName('..'),
        'received_file',
      );
    });

    test('rejects transfer when SHA-256 verification fails', () async {
      final recvDir = await Directory.systemTemp.createTemp('ft_bad_sha_');
      addTearDown(() => recvDir.delete(recursive: true));

      final manager = FileTransferManager(receiveDirectory: recvDir);
      addTearDown(manager.dispose);
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final acceptFuture = server.first;
      final clientSock = await Socket.connect(
        InternetAddress.loopbackIPv4,
        server.port,
      );
      final serverSock = await acceptFuture;
      final session = PeerSession(socket: serverSock);
      addTearDown(() async {
        await session.close();
        clientSock.destroy();
      });

      const id = '33333333-3333-4333-8333-333333333333';
      await manager.handleIncomingMessage(
        session,
        const ProtocolMessage(
          id: 'm1',
          type: MessageTypes.fileOffer,
          timestampMs: 1,
          payload: {
            'transferId': id,
            'fileName': 'corrupt.bin',
            'sizeBytes': 4,
            'sha256': '0000000000000000000000000000000000000000000000000000000000000000',
          },
        ),
        'peer-1',
      );
      await manager.acceptIncomingTransfer(id, session);
      await manager.handleIncomingChunk(
        BinaryFileChunk(
          transferId: id,
          offset: 0,
          data: Uint8List.fromList([1, 2, 3, 4]),
        ),
      );
      await manager.handleIncomingMessage(
        session,
        const ProtocolMessage(
          id: 'm2',
          type: MessageTypes.fileComplete,
          timestampMs: 2,
          payload: {'transferId': id},
        ),
        'peer-1',
      );

      expect(manager.items.single.status, TransferStatus.failed);
      expect(manager.items.single.errorMessage, contains('SHA-256'));
      expect(recvDir.listSync(), isEmpty);
    });
  });

  group('End-to-End TLS Chunked File Transfer', () {
    test('streams multi-chunk file, verifies SHA-256, and supports reject & resume',
        () async {
      final root = await Directory.systemTemp.createTemp('ft_e2e_');
      addTearDown(() => root.delete(recursive: true));

      final serverIdDir = Directory('${root.path}/srv_id')..createSync();
      final clientIdDir = Directory('${root.path}/cli_id')..createSync();
      final serverRecvDir = Directory('${root.path}/srv_recv')..createSync();
      final clientRecvDir = Directory('${root.path}/cli_recv')..createSync();

      final (server, client) = await _createPairedControllers(
        serverDir: serverIdDir,
        clientDir: clientIdDir,
        serverRecvDir: serverRecvDir,
        clientRecvDir: clientRecvDir,
      );
      addTearDown(() async {
        await server.disposeAsync();
        await client.disposeAsync();
      });

      // Create a 200 KiB deterministic payload (>3 chunks at 64 KiB).
      final payloadBytes = Uint8List.fromList(
        List<int>.generate(200 * 1024, (i) => (i * 31 + 7) & 0xff),
      );
      final sourceFile = File('${root.path}/sample_bundle.bin')
        ..writeAsBytesSync(payloadBytes);

      // 1. Send and accept full multi-chunk file from client -> server.
      await client.sendFile(sourceFile);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(server.transfers, hasLength(1));
      expect(server.transfers.first.status, TransferStatus.pending);

      await server.acceptFileTransfer(server.transfers.first.transferId);
      await Future<void>.delayed(const Duration(milliseconds: 350));

      final completedRecv = server.transfers.first;
      expect(completedRecv.status, TransferStatus.completed);
      expect(completedRecv.bytesTransferred, payloadBytes.length);
      expect(client.transfers.first.status, TransferStatus.completed);

      final savedFile = File(completedRecv.localPath!);
      expect(savedFile.existsSync(), isTrue);
      expect(savedFile.readAsBytesSync(), payloadBytes);

      // 2. Reject a file offer from client -> server.
      await client.sendFile(sourceFile);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final rejectedId = server.transfers.first.transferId;
      await server.rejectFileTransfer(rejectedId);
      await Future<void>.delayed(const Duration(milliseconds: 100));

      expect(server.transfers.first.status, TransferStatus.rejected);
      expect(client.transfers.first.status, TransferStatus.rejected);

      // 3. Resume from an existing partial .part file on receiver.
      await client.sendFile(sourceFile);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final resumeId = server.transfers.first.transferId;
      File('${serverRecvDir.path}/.$resumeId.part')
        ..createSync(recursive: true)
        ..writeAsBytesSync(payloadBytes.sublist(0, 65536));

      await server.acceptFileTransfer(resumeId);
      await Future<void>.delayed(const Duration(milliseconds: 350));

      final resumedItem = server.transfers.first;
      expect(resumedItem.status, TransferStatus.completed);
      expect(File(resumedItem.localPath!).readAsBytesSync(), payloadBytes);
    });
  });
}
