import '../config/app_config.dart';

/// Direction of a LAN file transfer relative to this device.
enum TransferDirection { send, receive }

/// Lifecycle state of an active or completed file transfer.
enum TransferStatus {
  pending,
  active,
  paused,
  completed,
  rejected,
  failed,
  cancelled,
}

/// Tracks metadata and byte progress for a chunked file transfer.
class FileTransferItem {
  const FileTransferItem({
    required this.transferId,
    required this.peerId,
    required this.fileName,
    required this.sizeBytes,
    required this.bytesTransferred,
    required this.direction,
    required this.status,
    this.localPath,
    this.sha256,
    this.chunkSize = AppConfig.fileChunkSizeBytes,
    this.errorMessage,
  });

  final String transferId;
  final String peerId;
  final String fileName;
  final int sizeBytes;
  final int bytesTransferred;
  final TransferDirection direction;
  final TransferStatus status;

  /// Source file path when sending, or saved destination path when receiving.
  final String? localPath;
  final String? sha256;
  final int chunkSize;
  final String? errorMessage;

  double get progress {
    if (sizeBytes <= 0) return status == TransferStatus.completed ? 1.0 : 0.0;
    return (bytesTransferred / sizeBytes).clamp(0.0, 1.0);
  }

  bool get isTerminal =>
      status == TransferStatus.completed ||
      status == TransferStatus.rejected ||
      status == TransferStatus.failed ||
      status == TransferStatus.cancelled;

  bool get canAcceptOrReject =>
      direction == TransferDirection.receive && status == TransferStatus.pending;

  bool get canPause =>
      direction == TransferDirection.send && status == TransferStatus.active;

  bool get canResume =>
      direction == TransferDirection.send && status == TransferStatus.paused;

  bool get canCancel => !isTerminal && !canAcceptOrReject;

  String get formattedProgress {
    return '${formatBytes(bytesTransferred)} / ${formatBytes(sizeBytes)}';
  }

  static String formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  FileTransferItem copyWith({
    int? bytesTransferred,
    TransferStatus? status,
    String? localPath,
    String? sha256,
    int? chunkSize,
    String? errorMessage,
  }) {
    return FileTransferItem(
      transferId: transferId,
      peerId: peerId,
      fileName: fileName,
      sizeBytes: sizeBytes,
      bytesTransferred: bytesTransferred ?? this.bytesTransferred,
      direction: direction,
      status: status ?? this.status,
      localPath: localPath ?? this.localPath,
      sha256: sha256 ?? this.sha256,
      chunkSize: chunkSize ?? this.chunkSize,
      errorMessage: errorMessage ?? this.errorMessage,
    );
  }
}
