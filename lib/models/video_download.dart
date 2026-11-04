enum DownloadStatus { pending, downloading, paused, completed, failed }

class DownloadTaskInfo {
  DownloadTaskInfo({
    required this.id,
    required this.title,
    required this.videoUrl,
    this.headers,
    this.status = DownloadStatus.pending,
    this.progress = 0,
    this.downloadedSegments = 0,
    this.totalSegments = 0,
    this.totalBytes = 0,
    this.speed = 0,
    this.localPath,
    this.errorMessage,
  });

  final String id;
  final String title;
  final String videoUrl;
  final Map<String, String>? headers;

  DownloadStatus status;
  double progress;
  int downloadedSegments;
  int totalSegments;
  int totalBytes;
  double speed;
  String? localPath;
  String? errorMessage;

  factory DownloadTaskInfo.fromJson(Map<String, dynamic> json) {
    return DownloadTaskInfo(
      id: json['id'] as String? ?? '',
      title: json['title'] as String? ?? '',
      videoUrl: json['videoUrl'] as String? ?? '',
      headers: _stringMapFromJson(json['headers']),
      status: _statusFromJson(json['status']),
      progress: _toDouble(json['progress']),
      downloadedSegments: _toInt(json['downloadedSegments']),
      totalSegments: _toInt(json['totalSegments']),
      totalBytes: _toInt(json['totalBytes']),
      speed: _toDouble(json['speed']),
      localPath: json['localPath'] as String?,
      errorMessage: json['errorMessage'] as String?,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'title': title,
      'videoUrl': videoUrl,
      'headers': headers,
      'status': status.name,
      'progress': progress,
      'downloadedSegments': downloadedSegments,
      'totalSegments': totalSegments,
      'totalBytes': totalBytes,
      'speed': speed,
      'localPath': localPath,
      'errorMessage': errorMessage,
    };
  }

  static DownloadStatus _statusFromJson(dynamic value) {
    if (value is DownloadStatus) return value;
    if (value is String) {
      for (final status in DownloadStatus.values) {
        if (status.name == value) return status;
      }
    }
    return DownloadStatus.pending;
  }

  static Map<String, String>? _stringMapFromJson(dynamic value) {
    if (value == null) return null;
    if (value is Map) {
      return value.map(
        (key, val) => MapEntry(key.toString(), val?.toString() ?? ''),
      );
    }
    return null;
  }

  static int _toInt(dynamic value) => value is num ? value.toInt() : 0;

  static double _toDouble(dynamic value) => value is num ? value.toDouble() : 0;
}
