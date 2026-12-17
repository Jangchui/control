import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/config/app_config.dart';
import '../../core/crypto/identity_service.dart';
import '../../core/models/transfer.dart';
import '../../core/protocol/protocol_message.dart';
import '../../core/transport/local_transport.dart';

class _IncomingSinkState {
  _IncomingSinkState({
    required this.partFile,
    required this.finalFile,
    required this.raf,
  });

  final File partFile;
  final File finalFile;
  final RandomAccessFile raf;
}

class _OutgoingState {
  _OutgoingState({required this.file});

  final File file;
  bool pauseRequested = false;
  bool cancelRequested = false;
  bool streaming = false;
}

/// Manages chunked LAN file offers, binary streaming, pause/resume, and
/// SHA-256 integrity verification over an authenticated [PeerSession].
class FileTransferManager {
  FileTransferManager({
    IdentityService? identityService,
    Directory? receiveDirectory,
    void Function()? onChanged,
    void Function(String action, String detail)? onLog,
  })  : _identityService = identityService ?? IdentityService(),
        _explicitReceiveDir = receiveDirectory,
        _onChanged = onChanged,
        _onLog = onLog;

  final IdentityService _identityService;
  final Directory? _explicitReceiveDir;
  final void Function()? _onChanged;
  final void Function(String action, String detail)? _onLog;

  final List<FileTransferItem> _items = [];
  final Map<String, _OutgoingState> _outgoingById = {};
  final Map<String, _IncomingSinkState> _incomingById = {};
  final Map<String, Future<void>> _incomingQueues = {};
  final Set<Future<void>> _activeOutgoingOps = {};
  DateTime? _lastProgressNotify;
  bool _disposed = false;

  bool autoAcceptFromTrusted = false;

  List<FileTransferItem> get items => List.unmodifiable(_items);

  /// Strips directory separators and traversal segments from untrusted names.
  static String sanitizeFileName(String rawName) {
    final normalized = rawName.replaceAll('\\', '/');
    final segments = normalized.split('/').where((s) => s.isNotEmpty).toList();
    final base = segments.isNotEmpty ? segments.last.trim() : '';
    if (base.isEmpty || base == '.' || base == '..') {
      return 'received_file';
    }
    final cleaned = base
        .replaceAll('..', '_')
        .replaceAll(RegExp(r'[\x00-\x1f<>:"|?*]'), '_')
        .trim();
    return cleaned.isEmpty ? 'received_file' : cleaned;
  }

  /// Computes a streaming SHA-256 hex digest without buffering the full file.
  static Future<String> computeFileSha256(File file) async {
    final digest = await crypto.sha256.bind(file.openRead()).first;
    return digest.toString();
  }

  Future<FileTransferItem> enqueueAndOfferFile({
    required File file,
    required PeerSession? session,
    required String peerId,
  }) async {
    final sizeBytes = await file.length();
    final sha256 = await computeFileSha256(file);
    final transferId = _identityService.generateUuidV4();
    final fileName = sanitizeFileName(file.path);

    final item = FileTransferItem(
      transferId: transferId,
      peerId: peerId,
      fileName: fileName,
      sizeBytes: sizeBytes,
      bytesTransferred: 0,
      direction: TransferDirection.send,
      status: session != null && !session.isClosed
          ? TransferStatus.pending
          : TransferStatus.paused,
      localPath: file.path,
      sha256: sha256,
      chunkSize: AppConfig.fileChunkSizeBytes,
    );

    _items.insert(0, item);
    _outgoingById[transferId] = _OutgoingState(file: file);
    _sendOffer(session, item);
    _onLog?.call('File offer sent', '${item.fileName} (${item.sizeBytes} bytes)');
    _notify();
    return item;
  }

  void _sendOffer(PeerSession? session, FileTransferItem item) {
    if (session == null || session.isClosed) return;
    session.sendMessage(_buildEnvelope(MessageTypes.fileOffer, {
      'transferId': item.transferId,
      'fileName': item.fileName,
      'sizeBytes': item.sizeBytes,
      'sha256': item.sha256,
      'chunkSize': item.chunkSize,
    }));
  }

  Future<void> handleIncomingMessage(
    PeerSession session,
    ProtocolMessage message,
    String peerId,
  ) async {
    switch (message.type) {
      case MessageTypes.fileOffer:
        await _onFileOffer(session, message, peerId);
      case MessageTypes.fileAccept:
        unawaited(_onFileAccept(session, message));
      case MessageTypes.fileReject:
        _onFileRejected(message);
      case MessageTypes.fileCancel:
        await _onFileCancelled(message);
      case MessageTypes.fileComplete:
        await _onFileComplete(message);
    }
  }

  Future<void> handleIncomingChunk(BinaryFileChunk chunk) {
    return _enqueueIncomingOp(chunk.transferId, () async {
      final idx = _findIndex(chunk.transferId);
      final sinkState = _incomingById[chunk.transferId];
      if (idx == -1 || sinkState == null) return;

      final current = _items[idx];
      if (current.status != TransferStatus.active) return;

      try {
        await sinkState.raf.setPosition(chunk.offset);
        await sinkState.raf.writeFrom(chunk.data);

        final updatedBytes = chunk.offset + chunk.data.length;
        final clampedBytes = updatedBytes > current.bytesTransferred
            ? updatedBytes
            : current.bytesTransferred;
        _items[idx] = current.copyWith(bytesTransferred: clampedBytes);
        _notifyThrottled();
      } on FileSystemException catch (error) {
        await _cleanupIncomingSink(chunk.transferId, deletePart: true);
        _items[idx] = current.copyWith(
          status: TransferStatus.failed,
          errorMessage: 'Write failed: ${error.message}',
        );
        _notify();
      }
    });
  }

  Future<void> acceptIncomingTransfer(
    String transferId,
    PeerSession? session,
  ) async {
    final idx = _findIndex(transferId);
    if (idx == -1 || session == null || session.isClosed) return;

    final item = _items[idx];
    if (!item.canAcceptOrReject) return;

    final dir = await _resolveReceiveDirectory();
    await dir.create(recursive: true);

    final finalFile = await _uniqueDestinationFile(dir, item.fileName);
    final partFile = File('${dir.path}/.${item.transferId}.part');
    final resumeOffset = await partFile.exists() ? await partFile.length() : 0;
    final raf = await partFile.open(mode: FileMode.writeOnlyAppend);

    _incomingById[transferId] = _IncomingSinkState(
      partFile: partFile,
      finalFile: finalFile,
      raf: raf,
    );

    _items[idx] = item.copyWith(
      status: TransferStatus.active,
      bytesTransferred: resumeOffset,
      localPath: finalFile.path,
    );
    _onLog?.call(
      'File accepted',
      '${item.fileName} (offset $resumeOffset bytes)',
    );
    _notify();

    session.sendMessage(_buildEnvelope(MessageTypes.fileAccept, {
      'transferId': transferId,
      'resumeOffset': resumeOffset,
    }));
  }

  Future<void> rejectIncomingTransfer(
    String transferId,
    PeerSession? session, {
    String reason = 'Declined by user',
  }) async {
    final idx = _findIndex(transferId);
    if (idx == -1) return;
    _items[idx] = _items[idx].copyWith(
      status: TransferStatus.rejected,
      errorMessage: reason,
    );
    if (session != null && !session.isClosed) {
      session.sendMessage(_buildEnvelope(MessageTypes.fileReject, {
        'transferId': transferId,
        'reason': reason,
      }));
    }
    _notify();
  }

  void pauseTransfer(String transferId) {
    final idx = _findIndex(transferId);
    if (idx == -1) return;
    final state = _outgoingById[transferId];
    if (state == null || _items[idx].status != TransferStatus.active) return;

    state.pauseRequested = true;
    _items[idx] = _items[idx].copyWith(status: TransferStatus.paused);
    _notify();
  }

  void resumeTransfer(String transferId, PeerSession? session) {
    final idx = _findIndex(transferId);
    if (idx == -1 || session == null || session.isClosed) return;
    final item = _items[idx];
    final state = _outgoingById[transferId];
    if (!item.canResume || state == null) return;

    state.pauseRequested = false;
    _items[idx] = item.copyWith(status: TransferStatus.pending);
    _sendOffer(session, _items[idx]);
    _notify();
  }

  Future<void> cancelTransfer(String transferId, PeerSession? session) async {
    final idx = _findIndex(transferId);
    if (idx == -1) return;

    final outgoing = _outgoingById[transferId];
    if (outgoing != null) {
      outgoing.cancelRequested = true;
    }
    await _cleanupIncomingSink(transferId, deletePart: true);

    _items[idx] = _items[idx].copyWith(status: TransferStatus.cancelled);
    if (session != null && !session.isClosed) {
      session.sendMessage(_buildEnvelope(MessageTypes.fileCancel, {
        'transferId': transferId,
      }));
    }
    _notify();
  }

  Future<void> _onFileOffer(
    PeerSession session,
    ProtocolMessage message,
    String peerId,
  ) async {
    final transferId = message.payload['transferId'] as String?;
    final rawName = message.payload['fileName'] as String?;
    final sizeBytes = message.payload['sizeBytes'] as int?;
    if (transferId == null || rawName == null || sizeBytes == null) return;

    final safeName = sanitizeFileName(rawName);
    final sha256 = message.payload['sha256'] as String?;
    final chunkSize =
        (message.payload['chunkSize'] as int?) ?? AppConfig.fileChunkSizeBytes;

    final existingIdx = _findIndex(transferId);
    final item = FileTransferItem(
      transferId: transferId,
      peerId: peerId,
      fileName: safeName,
      sizeBytes: sizeBytes,
      bytesTransferred: 0,
      direction: TransferDirection.receive,
      status: TransferStatus.pending,
      sha256: sha256,
      chunkSize: chunkSize,
    );

    if (existingIdx >= 0) {
      _items[existingIdx] = item;
    } else {
      _items.insert(0, item);
    }
    _onLog?.call(
      'File offer received',
      '${item.fileName} (${item.sizeBytes} bytes)',
    );
    _notify();

    if (autoAcceptFromTrusted) {
      await acceptIncomingTransfer(transferId, session);
    }
  }

  Future<void> _onFileAccept(PeerSession session, ProtocolMessage message) async {
    late final Future<void> op;
    op = _runOutgoingTransfer(session, message).whenComplete(() {
      _activeOutgoingOps.remove(op);
    });
    _activeOutgoingOps.add(op);
    await op;
  }

  Future<void> _runOutgoingTransfer(
    PeerSession session,
    ProtocolMessage message,
  ) async {
    if (_disposed) return;
    final transferId = message.payload['transferId'] as String?;
    if (transferId == null) return;

    final idx = _findIndex(transferId);
    final outgoing = _outgoingById[transferId];
    if (idx == -1 || outgoing == null || outgoing.streaming) return;

    final resumeOffset = (message.payload['resumeOffset'] as int?) ?? 0;
    outgoing.streaming = true;
    outgoing.pauseRequested = false;
    outgoing.cancelRequested = false;

    final item = _items[idx];
    _items[idx] = item.copyWith(
      status: TransferStatus.active,
      bytesTransferred: resumeOffset,
    );
    _notify();

    RandomAccessFile? raf;
    try {
      raf = await outgoing.file.open(mode: FileMode.read);
      final totalSize = await raf.length();
      var offset = resumeOffset.clamp(0, totalSize);
      await raf.setPosition(offset);

      final chunkSize = item.chunkSize > 0
          ? item.chunkSize
          : AppConfig.fileChunkSizeBytes;
      var chunksSent = 0;

      while (offset < totalSize) {
        if (_disposed || outgoing.cancelRequested || session.isClosed) {
          break;
        }
        if (outgoing.pauseRequested) {
          return;
        }

        final remaining = totalSize - offset;
        final toRead = remaining < chunkSize ? remaining : chunkSize;
        final data = await raf.read(toRead);
        if (data.isEmpty) break;

        session.sendBinaryChunk(
          BinaryFileChunk(
            transferId: transferId,
            offset: offset,
            data: Uint8List.fromList(data),
          ),
        );
        offset += data.length;
        chunksSent++;

        final currentIdx = _findIndex(transferId);
        if (currentIdx != -1) {
          _items[currentIdx] = _items[currentIdx].copyWith(
            bytesTransferred: offset,
          );
          _notifyThrottled();
        }
        // Pace socket backpressure every 1 MiB and yield to keep UI responsive.
        if (chunksSent % 16 == 0) {
          await session.flush();
        } else {
          await Future<void>.delayed(Duration.zero);
        }
      }

      if (outgoing.cancelRequested || outgoing.pauseRequested || session.isClosed) {
        return;
      }

      session.sendMessage(_buildEnvelope(MessageTypes.fileComplete, {
        'transferId': transferId,
        'sha256': item.sha256,
      }));
      final doneIdx = _findIndex(transferId);
      if (doneIdx != -1) {
        _items[doneIdx] = _items[doneIdx].copyWith(
          bytesTransferred: totalSize,
          status: TransferStatus.completed,
        );
        _onLog?.call('File sent', '${item.fileName} ($totalSize bytes)');
        _notify();
      }
    } on FileSystemException catch (error) {
      final errIdx = _findIndex(transferId);
      if (errIdx != -1) {
        _items[errIdx] = _items[errIdx].copyWith(
          status: TransferStatus.failed,
          errorMessage: 'Read failed: ${error.message}',
        );
        _notify();
      }
    } finally {
      outgoing.streaming = false;
      await raf?.close();
    }
  }

  void _onFileRejected(ProtocolMessage message) {
    final transferId = message.payload['transferId'] as String?;
    if (transferId == null) return;
    final idx = _findIndex(transferId);
    if (idx == -1) return;
    _items[idx] = _items[idx].copyWith(
      status: TransferStatus.rejected,
      errorMessage: (message.payload['reason'] as String?) ?? 'Rejected',
    );
    _onLog?.call('File rejected', _items[idx].fileName);
    _notify();
  }

  Future<void> _onFileCancelled(ProtocolMessage message) async {
    final transferId = message.payload['transferId'] as String?;
    if (transferId == null) return;
    final idx = _findIndex(transferId);
    if (idx == -1) return;
    final outgoing = _outgoingById[transferId];
    if (outgoing != null) {
      outgoing.cancelRequested = true;
    }
    await _cleanupIncomingSink(transferId, deletePart: true);
    _items[idx] = _items[idx].copyWith(status: TransferStatus.cancelled);
    _onLog?.call('File cancelled', _items[idx].fileName);
    _notify();
  }

  Future<void> _onFileComplete(ProtocolMessage message) async {
    final transferId = message.payload['transferId'] as String?;
    if (transferId == null) return;
    await _enqueueIncomingOp(transferId, () async {
      final idx = _findIndex(transferId);
      final sinkState = _incomingById.remove(transferId);
      if (idx == -1 || sinkState == null) return;

      await sinkState.raf.flush();
      await sinkState.raf.close();

      final item = _items[idx];
      final expectedSha =
          (message.payload['sha256'] as String?) ?? item.sha256;

      if (expectedSha != null && expectedSha.isNotEmpty) {
        final actualSha = await computeFileSha256(sinkState.partFile);
        if (!IdentityService.constantTimeEquals(actualSha, expectedSha)) {
          if (await sinkState.partFile.exists()) {
            await sinkState.partFile.delete();
          }
          _items[idx] = item.copyWith(
            status: TransferStatus.failed,
            errorMessage: 'SHA-256 verification failed',
          );
          _onLog?.call('File verification failed', item.fileName);
          _notify();
          return;
        }
      }

      final savedFile =
          await sinkState.partFile.rename(sinkState.finalFile.path);
      final actualSize = await savedFile.length();
      _items[idx] = item.copyWith(
        bytesTransferred: actualSize,
        status: TransferStatus.completed,
        localPath: savedFile.path,
      );
      _onLog?.call(
        'File received & verified',
        '${item.fileName} ($actualSize bytes) -> ${savedFile.path}',
      );
      _notify();
    });
    final _ = _incomingQueues.remove(transferId);
  }

  Future<void> _enqueueIncomingOp(
    String transferId,
    Future<void> Function() op,
  ) {
    final prev = _incomingQueues[transferId] ?? Future<void>.value();
    final next = prev.then((_) => op());
    _incomingQueues[transferId] = next.catchError((Object _) {});
    return next;
  }

  Future<void> _cleanupIncomingSink(
    String transferId, {
    required bool deletePart,
  }) async {
    final sinkState = _incomingById.remove(transferId);
    if (sinkState == null) return;
    await sinkState.raf.close();
    if (deletePart && await sinkState.partFile.exists()) {
      await sinkState.partFile.delete();
    }
  }

  Future<Directory> _resolveReceiveDirectory() async {
    if (_explicitReceiveDir != null) return _explicitReceiveDir;
    try {
      final downloads = await getDownloadsDirectory();
      if (downloads != null) return Directory('${downloads.path}/Control');
    } on MissingPluginException {
      // Fallback below when running in headless tests or unsupported platforms.
    } on UnsupportedError {
      // Fallback below.
    }
    try {
      final docs = await getApplicationDocumentsDirectory();
      return Directory('${docs.path}/ControlReceived');
    } on MissingPluginException {
      return Directory('${Directory.systemTemp.path}/control_received');
    } on UnsupportedError {
      return Directory('${Directory.systemTemp.path}/control_received');
    }
  }

  Future<File> _uniqueDestinationFile(Directory dir, String safeName) async {
    var candidate = File('${dir.path}/$safeName');
    if (!await candidate.exists()) return candidate;

    final dot = safeName.lastIndexOf('.');
    final stem = dot > 0 ? safeName.substring(0, dot) : safeName;
    final ext = dot > 0 ? safeName.substring(dot) : '';

    var counter = 1;
    while (await candidate.exists()) {
      candidate = File('${dir.path}/$stem ($counter)$ext');
      counter++;
    }
    return candidate;
  }

  int _findIndex(String transferId) =>
      _items.indexWhere((element) => element.transferId == transferId);

  ProtocolMessage _buildEnvelope(String type, Map<String, dynamic> payload) {
    return ProtocolMessage(
      id: _identityService.generateUuidV4(),
      type: type,
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      payload: payload,
    );
  }

  void clearCompletedTransfers() {
    final before = _items.length;
    _items.removeWhere((item) {
      final removable = item.status == TransferStatus.completed ||
          item.status == TransferStatus.failed ||
          item.status == TransferStatus.cancelled ||
          item.status == TransferStatus.rejected;
      if (removable) {
        _outgoingById.remove(item.transferId);
      }
      return removable;
    });
    if (_items.length != before) {
      _notify();
    }
  }

  void _notifyThrottled() {
    if (_disposed) return;
    final now = DateTime.now();
    if (_lastProgressNotify != null &&
        now.difference(_lastProgressNotify!).inMilliseconds < 80) {
      return;
    }
    _lastProgressNotify = now;
    _onChanged?.call();
  }

  void _notify() {
    if (_disposed) return;
    _lastProgressNotify = DateTime.now();
    _onChanged?.call();
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    for (final state in _outgoingById.values) {
      state.cancelRequested = true;
    }
    if (_activeOutgoingOps.isNotEmpty) {
      await Future.wait(_activeOutgoingOps.toList(growable: false));
    }
    if (_incomingQueues.isNotEmpty) {
      await Future.wait(
        _incomingQueues.values.map((f) => f.catchError((Object _) {})),
      );
    }
    for (final id in _incomingById.keys.toList()) {
      await _cleanupIncomingSink(id, deletePart: false);
    }
    _outgoingById.clear();
  }
}
