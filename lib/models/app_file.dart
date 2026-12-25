import 'package:file_picker/file_picker.dart' show PlatformFile;

enum FileUploadStatus {
  preparing,
  encrypting,
  uploading,
  scanning,
  validating,
  parsing,
  ready,
  failed,
  paused,
  quarantined
}

/// Upgraded App file model supporting optimistic shims, real-time progress metrics, and retries.
class AppFile {
  final String fileId;
  final String fileName;
  final String language;
  final int size;
  final DateTime? createdAt;
  
  // Progress metrics for advanced UX/UI
  final FileUploadStatus status;
  final double progress; // 0.0 to 1.0
  final String? errorMessage;
  final String uploadSpeed;
  final String timeRemaining;
  final PlatformFile? platformFile;
  final List<String> warnings;

  AppFile({
    required this.fileId,
    required this.fileName,
    required this.language,
    required this.size,
    this.createdAt,
    this.status = FileUploadStatus.ready,
    this.progress = 1.0,
    this.errorMessage,
    this.uploadSpeed = '',
    this.timeRemaining = '',
    this.platformFile,
    this.warnings = const [],
  });

  static FileUploadStatus parseStatus(dynamic raw) {
    switch (raw?.toString().toLowerCase()) {
      case 'preparing':
        return FileUploadStatus.preparing;
      case 'encrypting':
        return FileUploadStatus.encrypting;
      case 'uploading':
        return FileUploadStatus.uploading;
      case 'validating':
        return FileUploadStatus.validating;
      case 'scanning':
        return FileUploadStatus.scanning;
      case 'parsing':
        return FileUploadStatus.parsing;
      case 'quarantined':
        return FileUploadStatus.quarantined;
      case 'blocked':
      case 'failed':
        return FileUploadStatus.failed;
      case 'paused':
        return FileUploadStatus.paused;
      case 'safe':
      case 'ready':
      default:
        return FileUploadStatus.ready;
    }
  }

  factory AppFile.fromJson(Map<String, dynamic> json) {
    final status = json.containsKey('status')
        ? parseStatus(json['status'])
        : FileUploadStatus.ready;
    final done = status == FileUploadStatus.ready ||
        status == FileUploadStatus.quarantined;
    return AppFile(
      fileId: json['file_id'] ?? '',
      fileName: json['file_name'] ?? '',
      language: json['language'] ?? 'text',
      size: json['size'] ?? 0,
      createdAt: json['created_at'] != null
          ? DateTime.parse(json['created_at'])
          : null,
      status: status,
      progress: done
          ? 1.0
          : (status == FileUploadStatus.failed
              ? 0.0
              : (status == FileUploadStatus.parsing
                  ? 0.9
                  : (status == FileUploadStatus.scanning ? 0.75 : 0.4))),
      errorMessage: json['quarantine_reason']?.toString(),
      warnings: (json['warnings'] as List?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
    );
  }

  AppFile copyWith({
    String? fileId,
    String? fileName,
    String? language,
    int? size,
    DateTime? createdAt,
    FileUploadStatus? status,
    double? progress,
    String? errorMessage,
    String? uploadSpeed,
    String? timeRemaining,
    PlatformFile? platformFile,
    List<String>? warnings,
  }) {
    return AppFile(
      fileId: fileId ?? this.fileId,
      fileName: fileName ?? this.fileName,
      language: language ?? this.language,
      size: size ?? this.size,
      createdAt: createdAt ?? this.createdAt,
      status: status ?? this.status,
      progress: progress ?? this.progress,
      errorMessage: errorMessage ?? this.errorMessage,
      uploadSpeed: uploadSpeed ?? this.uploadSpeed,
      timeRemaining: timeRemaining ?? this.timeRemaining,
      platformFile: platformFile ?? this.platformFile,
      warnings: warnings ?? this.warnings,
    );
  }

  String get sizeString {
    if (size < 1024) return '$size B';
    if (size < 1024 * 1024) return '${(size / 1024).toStringAsFixed(1)} KB';
    return '${(size / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}
