import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:get/get.dart' hide Response;
import 'package:miru_app/models/video_download.dart';
import 'package:miru_app/utils/log.dart';
import 'package:miru_app/utils/m3u8_ad_filter.dart';
import 'package:miru_app/utils/m3u8_parser.dart';
import 'package:miru_app/utils/miru_storage.dart';
import 'package:miru_app/utils/request.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

/// Thrown when the probed URL is not an M3U8 playlist.
class _NotM3u8Exception implements Exception {
  const _NotM3u8Exception();

  @override
  String toString() => 'URL is not an M3U8 playlist';
}

/// Tracks download throughput in bytes per second.
class _SpeedTracker {
  int _lastBytes = 0;
  DateTime _lastTime = DateTime.now();
  double currentSpeed = 0;

  void update(int totalBytes) {
    final now = DateTime.now();
    final elapsed = now.difference(_lastTime).inMilliseconds;
    if (elapsed > 500) {
      final downloaded = totalBytes - _lastBytes;
      currentSpeed = downloaded >= 0 ? downloaded / (elapsed / 1000) : 0;
      _lastBytes = totalBytes;
      _lastTime = now;
    }
  }
}

/// Simple counting semaphore used to cap concurrent segment downloads.
class _Semaphore {
  _Semaphore(this.maxCount);

  final int maxCount;
  int _currentCount = 0;
  final _waitQueue = <Completer<void>>[];

  Future<void> acquire() async {
    if (_currentCount < maxCount) {
      _currentCount++;
      return;
    }
    final completer = Completer<void>();
    _waitQueue.add(completer);
    return completer.future;
  }

  void release() {
    if (_waitQueue.isNotEmpty) {
      final completer = _waitQueue.removeAt(0);
      completer.complete();
    } else {
      _currentCount--;
    }
  }
}

/// Downloads videos, either as plain files (e.g. MP4) or as M3U8 playlists
/// whose TS segments are fetched in parallel and rewritten to a local
/// playlist. Ported from Kazumi's download engine.
class VideoDownloadManager {
  VideoDownloadManager._();

  static final VideoDownloadManager instance = VideoDownloadManager._();

  static const int _maxParallelSegments = 3;
  static const int _maxPlaylistBytes = 2 * 1024 * 1024;

  final RxList<DownloadTaskInfo> tasks = <DownloadTaskInfo>[].obs;

  final Map<String, CancelToken> _cancelTokens = {};
  final Map<String, _SpeedTracker> _speedTrackers = {};

  Directory? _downloadsDir;
  bool _tasksRestored = false;

  /// Starts [task] and resolves when the download finishes (or fails).
  ///
  /// Progress is published by mutating the task inside [tasks]; callers can
  /// await the returned future to learn the final outcome.
  Future<void> startDownload(DownloadTaskInfo task) async {
    ensureTasksRestored();
    final existingIndex = tasks.indexWhere((t) => t.id == task.id);
    if (existingIndex >= 0) {
      final existing = tasks[existingIndex];
      if (existing.status == DownloadStatus.downloading) return;
      tasks.removeAt(existingIndex);
    }
    tasks.add(task);
    await _persistTasks();
    await _runDownload(task);
  }

  /// Cancels the active request for [id] and marks the task paused.
  void pauseDownload(String id) {
    final task = _findTask(id);
    if (task == null) return;
    if (task.status == DownloadStatus.completed ||
        task.status == DownloadStatus.failed) {
      return;
    }
    _cancelTokens[id]?.cancel('paused');
    task.status = DownloadStatus.paused;
    _notify(task);
    unawaited(_persistTasks());
  }

  /// Resumes a paused or failed task, reusing any segments already on disk.
  Future<void> resumeDownload(String id) async {
    final task = _findTask(id);
    if (task == null) return;
    if (task.status == DownloadStatus.completed ||
        task.status == DownloadStatus.downloading) {
      return;
    }
    task.errorMessage = null;
    task.speed = 0;
    await _runDownload(task);
  }

  /// Stops the download for [id], removes it from the task list and cleans up
  /// any files it has already written to disk.
  void cancelDownload(String id) {
    final task = _findTask(id);
    _cancelTokens[id]?.cancel('cancelled');
    _cancelTokens.remove(id);
    _speedTrackers.remove(id);
    tasks.removeWhere((t) => t.id == id);
    unawaited(_removeTaskFiles(id, localPath: task?.localPath));
    unawaited(_persistTasks());
  }

  /// Deletes [id] from the task list and removes its files from disk.
  Future<void> deleteTask(String id) async {
    ensureTasksRestored();
    final localPath = getCompletedLocalPath(id);
    final task = _findTask(id);
    if (task != null &&
        (task.status == DownloadStatus.downloading ||
            task.status == DownloadStatus.pending)) {
      _cancelTokens[id]?.cancel('deleted');
    }
    _cancelTokens.remove(id);
    _speedTrackers.remove(id);
    tasks.removeWhere((t) => t.id == id);
    await _removeTaskFiles(id, localPath: localPath);
    await _persistTasks();
  }

  /// Restores previously persisted tasks. Tasks that were still downloading
  /// when the app closed are reset to paused because their network session
  /// cannot survive a restart.
  void ensureTasksRestored() {
    if (_tasksRestored) return;
    _tasksRestored = true;
    try {
      final raw = MiruStorage.getSetting(SettingKey.downloadTasks);
      if (raw is! String || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      for (final item in decoded) {
        if (item is! Map) continue;
        final task = DownloadTaskInfo.fromJson(
          Map<String, dynamic>.from(item),
        );
        if (task.id.isEmpty) continue;
        if (task.status == DownloadStatus.downloading ||
            task.status == DownloadStatus.pending) {
          task.status = DownloadStatus.paused;
        }
        tasks.add(task);
      }
    } catch (e) {
      logger.warning('Failed to restore download tasks', e);
    }
  }

  /// The directory where offline downloads are stored.
  Future<Directory> get downloadDir => _getDownloadDir();

  /// Returns the total size in bytes of every file in [downloadDir].
  Future<int> getTotalDiskUsage() async {
    final dir = await _getDownloadDir();
    if (!await dir.exists()) return 0;
    var total = 0;
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      try {
        total += await entity.length();
      } catch (_) {
        // Ignore files that disappear while the directory is being walked.
      }
    }
    return total;
  }

  /// Returns the local file path for a completed download that still exists
  /// on disk, otherwise null.
  String? getCompletedLocalPath(String id) {
    ensureTasksRestored();
    final task = _findTask(id);
    if (task == null || task.status != DownloadStatus.completed) return null;
    final localPath = task.localPath;
    if (localPath == null || localPath.isEmpty) return null;
    if (!File(localPath).existsSync()) return null;
    return localPath;
  }

  DownloadTaskInfo? _findTask(String id) {
    for (final task in tasks) {
      if (task.id == id) return task;
    }
    return null;
  }

  void _notify(DownloadTaskInfo task) {
    // The task fields are mutable, so refresh the list to notify listeners.
    tasks.refresh();
  }

  Future<void> _removeTaskFiles(String id, {String? localPath}) async {
    if (localPath != null && localPath.isNotEmpty) {
      final file = File(localPath);
      if (await file.exists()) {
        try {
          await file.delete();
        } catch (_) {
          // The directory cleanup below still removes the remaining data.
        }
      }
    }

    try {
      final baseDir = await _getDownloadDir();
      final taskDir = Directory(path.join(baseDir.path, id));
      if (await taskDir.exists()) {
        await taskDir.delete(recursive: true);
      }
    } catch (e) {
      logger.warning('Failed to remove downloaded files for $id', e);
    }
  }

  Future<void> _persistTasks() async {
    try {
      await MiruStorage.setSetting(
        SettingKey.downloadTasks,
        jsonEncode([for (final task in tasks) task.toJson()]),
      );
    } catch (e) {
      logger.warning('Failed to save download tasks', e);
    }
  }

  Future<Directory> _getDownloadDir() async {
    final cached = _downloadsDir;
    if (cached != null) return cached;
    final supportDir = await getApplicationSupportDirectory();
    final dir = Directory(path.join(supportDir.path, 'miru_downloads'));
    await dir.create(recursive: true);
    _downloadsDir = dir;
    return dir;
  }

  Future<void> _runDownload(DownloadTaskInfo task) async {
    final cancelToken = CancelToken();
    _cancelTokens[task.id] = cancelToken;
    _speedTrackers[task.id] = _SpeedTracker();

    try {
      if (!MiruRequest.isInitialized) {
        await MiruRequest.ensureInitialized();
      }

      final baseDir = await _getDownloadDir();
      final taskDir = Directory(path.join(baseDir.path, task.id));
      await taskDir.create(recursive: true);

      task.status = DownloadStatus.downloading;
      task.errorMessage = null;
      task.speed = 0;
      _notify(task);

      String? m3u8Content;
      try {
        m3u8Content = await _fetchM3u8Content(
          task.videoUrl,
          task.headers,
          cancelToken,
        );
      } on _NotM3u8Exception {
        m3u8Content = null;
      }

      if (m3u8Content == null) {
        await _downloadDirectFile(task, taskDir, cancelToken);
      } else {
        await _downloadM3u8(task, taskDir, m3u8Content, cancelToken);
      }

      if (cancelToken.isCancelled) {
        task.status = DownloadStatus.paused;
        _notify(task);
        await _persistTasks();
        return;
      }

      task.status = DownloadStatus.completed;
      task.progress = 1.0;
      task.speed = 0;
      _notify(task);
      await _persistTasks();
      logger.info('Download completed: ${task.title} (${task.id})');
    } on DioException catch (e) {
      if (cancelToken.isCancelled || CancelToken.isCancel(e)) {
        task.status = DownloadStatus.paused;
      } else {
        task.status = DownloadStatus.failed;
        task.errorMessage = _dioErrorMessage(e);
        logger.warning('Download failed: ${task.title} (${task.id})', e);
      }
      _notify(task);
      await _persistTasks();
    } catch (e) {
      task.status = DownloadStatus.failed;
      task.errorMessage = e.toString().replaceFirst('Exception: ', '');
      logger.severe('Download failed: ${task.title} (${task.id})', e);
      _notify(task);
      await _persistTasks();
    } finally {
      if (identical(_cancelTokens[task.id], cancelToken)) {
        _cancelTokens.remove(task.id);
      }
      _speedTrackers.remove(task.id);
    }
  }

  /// Fetches an M3U8 playlist while probing whether the URL points at one.
  ///
  /// The response body is capped at ~2 MB; larger bodies are treated as a
  /// plain video file rather than a playlist.
  Future<String> _fetchM3u8Content(
    String url,
    Map<String, String>? headers,
    CancelToken cancelToken,
  ) async {
    if (cancelToken.isCancelled) {
      throw DioException(
        requestOptions: RequestOptions(path: url),
        type: DioExceptionType.cancel,
      );
    }

    final probeToken = CancelToken();
    try {
      final response = await dio.get<List<int>>(
        url,
        options: Options(
          responseType: ResponseType.bytes,
          headers: headers,
          receiveTimeout: const Duration(seconds: 15),
        ),
        cancelToken: probeToken,
        onReceiveProgress: (received, total) {
          if (cancelToken.isCancelled) {
            probeToken.cancel('task cancelled');
          } else if (received > _maxPlaylistBytes) {
            probeToken.cancel('too large');
          }
        },
      );

      final bytes = response.data ?? const <int>[];
      if (!_startsWithExtM3u(bytes)) {
        throw const _NotM3u8Exception();
      }

      var content = utf8.decode(bytes, allowMalformed: true);
      if (content.startsWith('\uFEFF')) {
        content = content.substring(1);
      }
      return content;
    } on DioException catch (e) {
      if (cancelToken.isCancelled) rethrow;
      if (CancelToken.isCancel(e)) {
        // The probe exceeded the playlist size cap.
        throw const _NotM3u8Exception();
      }
      rethrow;
    }
  }

  /// Returns true when [bytes] starts with "#EXTM3U", ignoring a UTF-8 BOM
  /// and leading whitespace.
  static bool _startsWithExtM3u(List<int> bytes) {
    var i = 0;
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      i = 3;
    }
    while (i < bytes.length) {
      final byte = bytes[i];
      if (byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D) {
        i++;
      } else {
        break;
      }
    }
    const marker = <int>[0x23, 0x45, 0x58, 0x54, 0x4D, 0x33, 0x55]; // #EXTM3U
    if (bytes.length - i < marker.length) return false;
    for (var j = 0; j < marker.length; j++) {
      if (bytes[i + j] != marker[j]) return false;
    }
    return true;
  }

  Future<void> _downloadM3u8(
    DownloadTaskInfo task,
    Directory taskDir,
    String m3u8Content,
    CancelToken cancelToken,
  ) async {
    final type = M3u8Parser.detectType(m3u8Content);
    var mediaM3u8Content = m3u8Content;
    var mediaM3u8Url = task.videoUrl;

    if (type == M3u8Type.master) {
      final master = M3u8Parser.parseMasterPlaylist(m3u8Content, task.videoUrl);
      if (master.variants.isEmpty) {
        throw const FormatException('M3U8 master playlist has no variants');
      }
      mediaM3u8Url = master.bestVariant.uri;
      mediaM3u8Content = await _fetchM3u8Content(
        mediaM3u8Url,
        task.headers,
        cancelToken,
      );
    }

    final playlist = M3u8Parser.parseMediaPlaylist(
      mediaM3u8Content,
      mediaM3u8Url,
    );
    if (!playlist.isVod) {
      throw Exception('Live streams are not supported for download');
    }

    final resolvedSegments = await M3u8Parser.resolveNestedSegments(
      playlist.segments,
      (url) => _fetchM3u8Content(url, task.headers, cancelToken),
    );

    final segments = M3u8AdFilter.filterAds(resolvedSegments);
    if (segments.isEmpty) {
      throw Exception('No downloadable segments found in the M3U8 playlist');
    }

    final keys = M3u8Parser.extractUniqueKeys(
      M3u8MediaPlaylist(
        segments: segments,
        targetDuration: playlist.targetDuration,
        isVod: true,
      ),
    );
    final keyUriToLocal = <String, String>{};
    for (var i = 0; i < keys.length; i++) {
      if (keys[i].uri.isEmpty) continue;
      final fileName = 'key_$i.key';
      await _downloadBinary(
        keys[i].uri,
        path.join(taskDir.path, fileName),
        task.headers,
        cancelToken,
      );
      keyUriToLocal[keys[i].uri] = fileName;
    }

    task.totalSegments = segments.length;
    task.downloadedSegments = 0;
    task.progress = 0;
    task.totalBytes = 0;

    final existingSegments = <int>{};
    var existingBytes = 0;
    for (var i = 0; i < segments.length; i++) {
      final file = File(_segmentPath(taskDir, i));
      if (await file.exists()) {
        final size = await file.length();
        if (size > 0) {
          existingSegments.add(i);
          existingBytes += size;
        }
      }
    }

    task.downloadedSegments = existingSegments.length;
    task.totalBytes = existingBytes;
    task.progress = task.downloadedSegments / task.totalSegments;
    _notify(task);

    final pendingIndices = <int>[
      for (var i = 0; i < segments.length; i++)
        if (!existingSegments.contains(i)) i,
    ];

    var sessionBytes = 0;
    var completedCount = 0;
    var failedCount = 0;
    final completer = Completer<void>();
    final semaphore = _Semaphore(_maxParallelSegments);
    _speedTrackers[task.id] = _SpeedTracker();

    Future<void> downloadOne(int index) async {
      try {
        final bytes = await _downloadSegmentWithRetry(
          segments[index].uri,
          _segmentPath(taskDir, index),
          task.headers,
          cancelToken,
        );
        sessionBytes += bytes;
        completedCount++;
        task.downloadedSegments++;
        task.totalBytes = existingBytes + sessionBytes;
        task.progress = task.downloadedSegments / task.totalSegments;
        final tracker = _speedTrackers[task.id];
        if (tracker != null) {
          tracker.update(sessionBytes);
          task.speed = tracker.currentSpeed;
        }
        _notify(task);
      } catch (_) {
        failedCount++;
      } finally {
        semaphore.release();
        if (completedCount + failedCount == pendingIndices.length &&
            !completer.isCompleted) {
          completer.complete();
        }
      }
    }

    for (final index in pendingIndices) {
      if (cancelToken.isCancelled) break;
      await semaphore.acquire();
      if (cancelToken.isCancelled) {
        semaphore.release();
        break;
      }
      unawaited(downloadOne(index));
    }

    if (!cancelToken.isCancelled && pendingIndices.isNotEmpty) {
      await completer.future;
    }

    if (cancelToken.isCancelled) return;

    if (failedCount > 0) {
      throw Exception('$failedCount segment(s) failed to download');
    }

    final targetDuration = M3u8AdFilter.calculateTargetDuration(segments);
    final localM3u8 = M3u8Parser.buildLocalM3u8(
      segments,
      targetDuration: targetDuration,
      keyUriToLocal: keyUriToLocal,
    );
    final playlistPath = path.join(taskDir.path, 'playlist.m3u8');
    await File(playlistPath).writeAsString(localM3u8);

    var totalBytes = 0;
    for (var i = 0; i < segments.length; i++) {
      final file = File(_segmentPath(taskDir, i));
      if (await file.exists()) {
        totalBytes += await file.length();
      }
    }

    task.totalBytes =
        totalBytes > 0 ? totalBytes : existingBytes + sessionBytes;
    task.downloadedSegments = segments.length;
    task.progress = 1.0;
    task.speed = 0;
    task.localPath = playlistPath;
    _notify(task);
  }

  Future<void> _downloadDirectFile(
    DownloadTaskInfo task,
    Directory taskDir,
    CancelToken cancelToken,
  ) async {
    final filePath = path.join(taskDir.path, 'video.mp4');
    final tmpPath = '$filePath.tmp';
    final tmpFile = File(tmpPath);
    var existingBytes = 0;
    if (await tmpFile.exists()) {
      existingBytes = await tmpFile.length();
    }

    task.totalSegments = 1;
    task.downloadedSegments = 0;
    task.progress = 0;
    task.totalBytes = existingBytes;
    _notify(task);

    final requestHeaders = <String, String>{
      if (task.headers != null) ...task.headers!,
    };
    if (existingBytes > 0) {
      requestHeaders['Range'] = 'bytes=$existingBytes-';
    }

    Response<ResponseBody> response;
    try {
      response = await dio.get<ResponseBody>(
        task.videoUrl,
        options: Options(
          responseType: ResponseType.stream,
          headers: requestHeaders,
          receiveTimeout: const Duration(minutes: 30),
        ),
        cancelToken: cancelToken,
      );
    } on DioException catch (e) {
      if (existingBytes > 0 && e.response?.statusCode == 416) {
        // 416 Range Not Satisfiable: restart from the beginning.
        if (await tmpFile.exists()) {
          await tmpFile.delete();
        }
        existingBytes = 0;
        requestHeaders.remove('Range');
        response = await dio.get<ResponseBody>(
          task.videoUrl,
          options: Options(
            responseType: ResponseType.stream,
            headers: requestHeaders,
            receiveTimeout: const Duration(minutes: 30),
          ),
          cancelToken: cancelToken,
        );
      } else {
        rethrow;
      }
    }

    final contentRange = response.headers.value('content-range');
    final contentLength = int.tryParse(
            response.headers.value(Headers.contentLengthHeader) ?? '') ??
        0;
    final serverResumed = response.statusCode == 206 || contentRange != null;

    var resumeFrom = 0;
    if (serverResumed) {
      final rangeStartMatch = contentRange == null
          ? null
          : RegExp(r'bytes\s*(\d+)-').firstMatch(contentRange);
      resumeFrom = rangeStartMatch != null
          ? int.parse(rangeStartMatch.group(1)!)
          : existingBytes;
    }

    var totalSize = 0;
    if (contentRange != null) {
      final totalMatch = RegExp(r'/(\d+)').firstMatch(contentRange);
      totalSize = totalMatch != null ? int.parse(totalMatch.group(1)!) : 0;
    } else {
      totalSize = contentLength;
    }

    final raf = await tmpFile.open(
      mode: resumeFrom > 0 ? FileMode.append : FileMode.write,
    );
    var received = resumeFrom;
    _speedTrackers[task.id] = _SpeedTracker();

    try {
      await for (final chunk in response.data!.stream) {
        if (cancelToken.isCancelled) break;
        await raf.writeFrom(chunk);
        received += chunk.length;
        task.totalBytes = received;
        task.progress = totalSize > 0 ? received / totalSize : 0;
        final tracker = _speedTrackers[task.id];
        if (tracker != null) {
          tracker.update(received);
          task.speed = tracker.currentSpeed;
        }
        _notify(task);
      }
    } finally {
      await raf.close();
    }

    if (cancelToken.isCancelled) return;

    if (totalSize > 0 && received < totalSize) {
      throw Exception('File download was interrupted before completion');
    }

    final finalFile = File(filePath);
    if (await finalFile.exists()) {
      await finalFile.delete();
    }
    await tmpFile.rename(filePath);

    task.downloadedSegments = 1;
    task.progress = 1.0;
    task.totalBytes = await finalFile.length();
    task.localPath = filePath;
    _notify(task);
  }

  Future<void> _downloadBinary(
    String url,
    String savePath,
    Map<String, String>? headers,
    CancelToken cancelToken,
  ) async {
    await dio.download(
      url,
      savePath,
      options: Options(headers: headers),
      cancelToken: cancelToken,
    );
  }

  Future<int> _downloadSegmentWithRetry(
    String url,
    String savePath,
    Map<String, String>? headers,
    CancelToken cancelToken, {
    int maxRetries = 3,
  }) async {
    final tmpPath = '$savePath.tmp';
    var retryCount = 0;
    while (true) {
      try {
        await dio.download(
          url,
          tmpPath,
          options: Options(headers: headers),
          cancelToken: cancelToken,
        );
        await File(tmpPath).rename(savePath);
        return await File(savePath).length();
      } catch (e) {
        try {
          final tmpFile = File(tmpPath);
          if (await tmpFile.exists()) {
            await tmpFile.delete();
          }
        } catch (_) {
          // Ignore cleanup failures and retry anyway.
        }
        if (cancelToken.isCancelled ||
            (e is DioException && CancelToken.isCancel(e))) {
          rethrow;
        }
        retryCount++;
        if (retryCount >= maxRetries) rethrow;
        final delay = Duration(seconds: [1, 3, 9][retryCount - 1]);
        await Future.delayed(delay);
      }
    }
  }

  String _segmentPath(Directory taskDir, int index) =>
      path.join(taskDir.path, 'seg_${index.toString().padLeft(5, '0')}.ts');

  String _dioErrorMessage(DioException e) {
    final response = e.response;
    if (response != null && response.statusCode != null) {
      return 'HTTP ${response.statusCode}';
    }
    return e.message ?? e.toString();
  }
}
