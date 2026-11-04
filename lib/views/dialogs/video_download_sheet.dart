import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:fluent_ui/fluent_ui.dart' as fluent;
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:miru_app/controllers/detail_controller.dart';
import 'package:miru_app/models/extension.dart';
import 'package:miru_app/models/video_download.dart';
import 'package:miru_app/utils/video_download_manager.dart';
import 'package:miru_app/views/widgets/button.dart';
import 'package:miru_app/views/widgets/messenger.dart';
import 'package:miru_app/views/widgets/platform_widget.dart';

class VideoDownloadSheet extends StatefulWidget {
  const VideoDownloadSheet({
    super.key,
    required this.controller,
  });

  final DetailPageController controller;

  static Future<void> show(
    BuildContext context, {
    required DetailPageController controller,
  }) async {
    if (Platform.isAndroid) {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (context) => VideoDownloadSheet(controller: controller),
      );
      return;
    }
    await fluent.showDialog<void>(
      context: context,
      builder: (context) => VideoDownloadSheet(controller: controller),
    );
  }

  @override
  State<VideoDownloadSheet> createState() => _VideoDownloadSheetState();
}

class _VideoDownloadSheetState extends State<VideoDownloadSheet> {
  DetailPageController get controller => widget.controller;

  List<ExtensionEpisodeGroup> get _groups =>
      controller.detail?.episodes ?? const <ExtensionEpisodeGroup>[];

  List<ExtensionEpisode> get _episodes {
    if (_groups.isEmpty) {
      return const <ExtensionEpisode>[];
    }
    final index = controller.selectEpGroup.value;
    if (index < 0 || index >= _groups.length) {
      return const <ExtensionEpisode>[];
    }
    return _groups[index].urls;
  }

  String _taskIdFor(ExtensionEpisode episode) {
    return md5
        .convert(
          utf8.encode(
            '${controller.package}|${controller.url}|${controller.selectEpGroup.value}|${episode.url}',
          ),
        )
        .toString();
  }

  DownloadTaskInfo? _findTask(ExtensionEpisode episode) {
    final taskId = _taskIdFor(episode);
    final allTasks = VideoDownloadManager.instance.tasks.toList();
    for (final task in allTasks) {
      if (task.id == taskId) {
        return task;
      }
    }
    return null;
  }

  String _formatSpeed(double bytesPerSecond) {
    if (bytesPerSecond >= 1024 * 1024) {
      return '${(bytesPerSecond / 1024 / 1024).toStringAsFixed(1)} MB/s';
    }
    if (bytesPerSecond >= 1024) {
      return '${(bytesPerSecond / 1024).toStringAsFixed(1)} KB/s';
    }
    return '${bytesPerSecond.toStringAsFixed(0)} B/s';
  }

  String _progressLabel(DownloadTaskInfo task) {
    final percent = (task.progress * 100).clamp(0, 100).round();
    if (task.speed <= 0) {
      return '$percent%';
    }
    return '$percent% (${_formatSpeed(task.speed)})';
  }

  void _onEpisodeTap(ExtensionEpisode episode) {
    final task = _findTask(episode);
    if (task == null || task.status == DownloadStatus.failed) {
      _startDownload(episode);
    } else if (task.status == DownloadStatus.paused) {
      VideoDownloadManager.instance.resumeDownload(task.id);
    }
  }

  Future<void> _startDownload(ExtensionEpisode episode) async {
    try {
      final runtime = controller.runtime.value;
      if (runtime == null) {
        throw Exception('Extension not loaded');
      }
      // 获取媒体流地址与请求头，再开始离线缓存
      final watchInfo =
          await runtime.watch(episode.url) as ExtensionBangumiWatch;
      final task = DownloadTaskInfo(
        id: _taskIdFor(episode),
        title: '${controller.detail?.title ?? ''} - ${episode.name}',
        videoUrl: watchInfo.url,
        headers: watchInfo.headers,
      );
      VideoDownloadManager.instance.startDownload(task);
    } catch (e) {
      if (!mounted) {
        return;
      }
      showPlatformSnackbar(
        context: context,
        content: e.toString().split('\n').first,
        severity: fluent.InfoBarSeverity.error,
      );
    }
  }

  Widget _buildAndroidDownloadButton(ExtensionEpisode episode) {
    return IconButton(
      icon: const Icon(Icons.download_rounded),
      tooltip: '离线缓存',
      onPressed: () => _startDownload(episode),
    );
  }

  Widget _buildDesktopDownloadButton(ExtensionEpisode episode) {
    return fluent.IconButton(
      icon: const Icon(fluent.FluentIcons.download),
      onPressed: () => _startDownload(episode),
    );
  }

  Widget _buildAndroidTrailing(ExtensionEpisode episode) {
    final task = _findTask(episode);
    switch (task?.status) {
      case null:
      case DownloadStatus.failed:
        return _buildAndroidDownloadButton(episode);
      case DownloadStatus.completed:
        return const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.check_circle_rounded, color: Colors.green),
            SizedBox(width: 6),
            Text('已完成'),
          ],
        );
      case DownloadStatus.paused:
        return const Icon(Icons.pause_circle_outline_rounded);
      case DownloadStatus.downloading:
      case DownloadStatus.pending:
        return SizedBox(
          width: 180,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              LinearProgressIndicator(
                value: task!.progress.clamp(0.0, 1.0).toDouble(),
              ),
              const SizedBox(height: 4),
              Text(_progressLabel(task)),
            ],
          ),
        );
    }
  }

  Widget _buildDesktopTrailing(ExtensionEpisode episode) {
    final task = _findTask(episode);
    switch (task?.status) {
      case null:
      case DownloadStatus.failed:
        return _buildDesktopDownloadButton(episode);
      case DownloadStatus.completed:
        return const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(fluent.FluentIcons.completed, color: Colors.green),
            SizedBox(width: 6),
            Text('已完成'),
          ],
        );
      case DownloadStatus.paused:
        return const Icon(fluent.FluentIcons.pause);
      case DownloadStatus.downloading:
      case DownloadStatus.pending:
        return SizedBox(
          width: 200,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              fluent.ProgressBar(
                value: (task!.progress * 100).clamp(0.0, 100.0).toDouble(),
              ),
              const SizedBox(height: 4),
              Text(_progressLabel(task)),
            ],
          ),
        );
    }
  }

  Widget _buildEpisodeRow(BuildContext context, ExtensionEpisode episode) {
    if (Platform.isAndroid) {
      return ListTile(
        title: Text(episode.name),
        trailing: Obx(() => _buildAndroidTrailing(episode)),
        onTap: () => _onEpisodeTap(episode),
      );
    }
    return fluent.ListTile(
      title: Text(episode.name),
      trailing: Obx(() => _buildDesktopTrailing(episode)),
      onPressed: () => _onEpisodeTap(episode),
    );
  }

  Widget _buildContent(BuildContext context) {
    final episodes = _episodes;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  '离线缓存下载',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              PlatformIconButton(
                icon: const Icon(Icons.close),
                onPressed: () {
                  Navigator.of(context).pop();
                },
              ),
            ],
          ),
        ),
        Container(
          height: 1,
          color: const Color(0x339E9E9E),
        ),
        Flexible(
          child: ListView.builder(
            shrinkWrap: true,
            padding: const EdgeInsets.symmetric(vertical: 8),
            itemCount: episodes.length,
            itemBuilder: (context, index) {
              return _buildEpisodeRow(context, episodes[index]);
            },
          ),
        ),
      ],
    );
  }

  Widget _buildAndroid(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.75,
          ),
          child: _buildContent(context),
        ),
      ),
    );
  }

  Widget _buildDesktop(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(
        maxWidth: 560,
        maxHeight: 560,
      ),
      child: fluent.Card(
        padding: const EdgeInsets.all(0),
        child: _buildContent(context),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PlatformBuildWidget(
      androidBuilder: _buildAndroid,
      desktopBuilder: _buildDesktop,
    );
  }
}
