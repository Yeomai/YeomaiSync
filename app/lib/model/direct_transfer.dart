enum DirectTransferStatus {
  waiting,
  transferring,
  verifying,
  completed,
  rejected,
  canceled,
  failed,
  expired,
}

DirectTransferStatus directTransferStatusFromJson(String value) {
  return DirectTransferStatus.values.firstWhere(
    (status) => status.name == value,
    orElse: () => DirectTransferStatus.failed,
  );
}

class DirectTransferFile {
  const DirectTransferFile({
    required this.id,
    required this.name,
    required this.mime,
    required this.size,
    required this.sha256,
  });

  final String id;
  final String name;
  final String mime;
  final int size;
  final String sha256;

  factory DirectTransferFile.fromJson(Map<String, dynamic> json) {
    return DirectTransferFile(
      id: json['id'] as String,
      name: json['name'] as String,
      mime: json['mime'] as String,
      size: (json['size'] as num).toInt(),
      sha256: json['sha256'] as String,
    );
  }
}

class DirectTransferDevice {
  const DirectTransferDevice({
    required this.id,
    required this.name,
    required this.platform,
  });

  final String id;
  final String name;
  final String platform;

  factory DirectTransferDevice.fromJson(Map<String, dynamic> json) {
    return DirectTransferDevice(
      id: json['id'] as String,
      name: json['name'] as String,
      platform: json['platform'] as String,
    );
  }
}

class DirectTransfer {
  const DirectTransfer({
    required this.transferId,
    required this.status,
    required this.sender,
    required this.recipient,
    required this.text,
    required this.files,
    required this.createdAt,
    required this.updatedAt,
    required this.completedAt,
    required this.errorCode,
    required this.errorMessage,
  });

  final String transferId;
  final DirectTransferStatus status;
  final DirectTransferDevice sender;
  final DirectTransferDevice recipient;
  final String text;
  final List<DirectTransferFile> files;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? completedAt;
  final String? errorCode;
  final String? errorMessage;

  int get totalSize => files.fold(0, (sum, file) => sum + file.size);

  factory DirectTransfer.fromJson(Map<String, dynamic> json) {
    return DirectTransfer(
      transferId: json['transferId'] as String,
      status: directTransferStatusFromJson(json['status'] as String),
      sender: DirectTransferDevice.fromJson(
        json['sender'] as Map<String, dynamic>,
      ),
      recipient: DirectTransferDevice.fromJson(
        json['recipient'] as Map<String, dynamic>,
      ),
      text: json['text'] as String? ?? '',
      files: (json['files'] as List<dynamic>)
          .map(
            (item) => DirectTransferFile.fromJson(item as Map<String, dynamic>),
          )
          .toList(growable: false),
      createdAt: DateTime.parse(json['createdAt'] as String).toLocal(),
      updatedAt: DateTime.parse(json['updatedAt'] as String).toLocal(),
      completedAt: json['completedAt'] is String
          ? DateTime.parse(json['completedAt'] as String).toLocal()
          : null,
      errorCode: json['errorCode'] as String?,
      errorMessage: json['errorMessage'] as String?,
    );
  }
}
