import 'dart:io';

import 'package:android_intent_plus/android_intent.dart';
import 'package:fluent_ui/fluent_ui.dart' as fluent;
import 'package:flutter/material.dart';
import 'package:flutter_i18n/flutter_i18n.dart';
import 'package:get/get.dart';
import 'package:miru_app/models/video_download.dart';
import 'package:miru_app/utils/i18n.dart';
import 'package:miru_app/utils/router.dart';
import 'package:miru_app/utils/video_download_manager.dart';
import 'package:miru_app/views/widgets/button.dart';
import 'package:miru_app/views/widgets/messenger.dart';
import 'package:miru_app/views/widgets/platform_widget.dart';
import 'package:miru_app/views/widgets/progress.dart';
import 'package:url_launcher/url_launcher.dart';

enum _DownloadFilter { all, downloading, completed }

class DownloadPage extends StatefulWidget {
  const DownloadPage({super.key});

  @override
  State<DownloadPage> createState() => _DownloadPageState();
}

class _DownloadPageState extends State<DownloadPage> {
  final VideoDownloadManager _manager = VideoDownloadManager.instance;
  final Rx<_DownloadFilter> _filter = _DownloadFilter.all.obs;

  Worker? _tasksWorker;
  int _totalUsage = 0;
  int _usageSignature = -1;

  @override
  void initState() {
    super.initState();
    _manager.ensureTasksRestored();
    _tasksWorker = ever(_manager.tasks, (_) => _maybeRefreshUsage());
    _maybeRefreshUsage();
  }

  @override
  void dispose() {
    _tasksWorker?.dispose();
    super.dispose();
  }

  bool get _hasCompletedTasks => _manager.tasks.any(
        (task) => task.status == DownloadStatus.completed,
      );

  List<DownloadTaskInfo> get _filteredTasks {
    final tasks = _manager.tasks;
    switch (_filter.value) {
      case _DownloadFilter.all:
        return List.of(tasks);
      case _DownloadFilter.downloading:
        return tasks
            .where((task) => task.status != DownloadStatus.completed)
            .toList();
      case _DownloadFilter.completed:
        return tasks
            .where((task) => task.status == DownloadStatus.completed)
            .toList();
    }
  }

  int _currentUsageSignature() {
    var signature = _manager.tasks.length;
    for (final task in _manager.tasks) {
      signature = signature * 31 + task.status.index;
    }
    return signature;
  }

  void _maybeRefreshUsage() {
    final signature = _currentUsageSignature();
    if (signature == _usageSignature) {
      return;
    }
    _usageSignature = signature;
    _refreshTotalUsage();
  }

  Future<void> _refreshTotalUsage() async {
    final usage = await _manager.getTotalDiskUsage();
    if (!mounted) {
      return;
    }
    setState(() {
      _totalUsage = usage;
    });
  }

  String _formatBytes(int bytes) {
    const kb = 1024;
    const mb = 1024 * 1024;
    const gb = 1024 * 1024 * 1024;
    if (bytes >= gb) {
      return '${(bytes / gb).toStringAsFixed(2)} GB';
    }
    if (bytes >= mb) {
      return '${(bytes / mb).toStringAsFixed(1)} MB';
    }
    if (bytes >= kb) {
      return '${(bytes / kb).toStringAsFixed(1)} KB';
    }
    return '$bytes B';
  }

  String _formatSpeed(double bytesPerSecond) {
    if (bytesPerSecond <= 0) {
      return '';
    }
    if (bytesPerSecond >= 1024 * 1024) {
      return '${(bytesPerSecond / 1024 / 1024).toStringAsFixed(1)} MB/s';
    }
    if (bytesPerSecond >= 1024) {
      return '${(bytesPerSecond / 1024).toStringAsFixed(1)} KB/s';
    }
    return '${bytesPerSecond.toStringAsFixed(0)} B/s';
  }

  String _progressLabel(DownloadTaskInfo task) {
    final percent = (task.progress * 100).clamp(0.0, 100.0);
    final speed = _formatSpeed(task.speed);
    if (speed.isEmpty) {
      return '${percent.toStringAsFixed(0)}%';
    }
    return '${percent.toStringAsFixed(0)}%  $speed';
  }

  Future<void> _playTask(DownloadTaskInfo task) async {
    final localPath = _manager.getCompletedLocalPath(task.id);
    if (localPath == null) {
      showPlatformSnackbar(
        context: context,
        content: 'download.file-missing'.i18n,
        severity: fluent.InfoBarSeverity.warning,
      );
      return;
    }
    try {
      if (Platform.isWindows) {
        await Process.run('explorer.exe', [localPath]);
      } else if (Platform.isAndroid) {
        await AndroidIntent(
          action: 'action_view',
          data: Uri.file(localPath).toString(),
          type: 'video/*',
        ).launch();
      } else if (Platform.isMacOS) {
        await Process.run('open', [localPath]);
      } else {
        await launchUrl(
          Uri.file(localPath),
          mode: LaunchMode.externalApplication,
        );
      }
    } catch (e) {
      if (!mounted) {
        return;
      }
      showPlatformSnackbar(
        context: context,
        content: '$e',
        severity: fluent.InfoBarSeverity.error,
      );
    }
  }

  Future<void> _openDownloadFolder() async {
    final dir = await _manager.downloadDir;
    try {
      if (Platform.isWindows) {
        await Process.run('explorer.exe', [dir.path]);
      } else if (Platform.isMacOS) {
        await Process.run('open', [dir.path]);
      } else {
        await launchUrl(
          Uri.directory(dir.path),
          mode: LaunchMode.externalApplication,
        );
      }
    } catch (e) {
      if (!mounted) {
        return;
      }
      showPlatformSnackbar(
        context: context,
        content: '$e',
        severity: fluent.InfoBarSeverity.error,
      );
    }
  }

  void _confirmDelete(DownloadTaskInfo task) {
    showPlatformDialog(
      context: context,
      title: 'common.delete'.i18n,
      content: Text('download.delete-confirm'.i18n),
      actions: [
        PlatformButton(
          onPressed: () {
            RouterUtils.pop();
          },
          child: Text('common.cancel'.i18n),
        ),
        PlatformFilledButton(
          onPressed: () async {
            RouterUtils.pop();
            await _manager.deleteTask(task.id);
          },
          child: Text('common.delete'.i18n),
        ),
      ],
    );
  }

  void _clearCompleted() {
    final completed = _manager.tasks
        .where((task) => task.status == DownloadStatus.completed)
        .toList();
    if (completed.isEmpty) {
      return;
    }
    showPlatformDialog(
      context: context,
      title: 'download.clear-completed'.i18n,
      content: Text('download.delete-confirm'.i18n),
      actions: [
        PlatformButton(
          onPressed: () {
            RouterUtils.pop();
          },
          child: Text('common.cancel'.i18n),
        ),
        PlatformFilledButton(
          onPressed: () async {
            RouterUtils.pop();
            for (final task in completed) {
              await _manager.deleteTask(task.id);
            }
          },
          child: Text('download.clear-completed'.i18n),
        ),
      ],
    );
  }

  Widget _buildStatusBadge(DownloadTaskInfo task) {
    final (color, text) = switch (task.status) {
      DownloadStatus.pending => (
          Colors.orange,
          'download.status-pending'.i18n,
        ),
      DownloadStatus.downloading => (
          Colors.blue,
          'download.status-downloading'.i18n,
        ),
      DownloadStatus.paused => (
          Colors.grey,
          'download.status-paused'.i18n,
        ),
      DownloadStatus.completed => (
          Colors.green,
          'download.status-completed'.i18n,
        ),
      DownloadStatus.failed => (
          Colors.red,
          'download.status-failed'.i18n,
        ),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _actionButton({
    required Widget androidIcon,
    required Widget desktopIcon,
    required String label,
    required VoidCallback onPressed,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: PlatformWidget(
        androidWidget: TextButton.icon(
          onPressed: onPressed,
          icon: androidIcon,
          label: Text(label),
        ),
        desktopWidget: fluent.Tooltip(
          message: label,
          child: fluent.IconButton(
            icon: desktopIcon,
            onPressed: onPressed,
          ),
        ),
      ),
    );
  }

  Widget _buildTaskActions(DownloadTaskInfo task) {
    switch (task.status) {
      case DownloadStatus.completed:
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _actionButton(
              androidIcon: const Icon(Icons.play_circle_outline),
              desktopIcon: const Icon(fluent.FluentIcons.play),
              label: 'download.play'.i18n,
              onPressed: () => _playTask(task),
            ),
            _actionButton(
              androidIcon: const Icon(Icons.delete_outline),
              desktopIcon: const Icon(fluent.FluentIcons.delete),
              label: 'common.delete'.i18n,
              onPressed: () => _confirmDelete(task),
            ),
          ],
        );
      case DownloadStatus.downloading:
      case DownloadStatus.pending:
        return _actionButton(
          androidIcon: const Icon(Icons.pause_circle_outline),
          desktopIcon: const Icon(fluent.FluentIcons.pause),
          label: 'download.pause'.i18n,
          onPressed: () => _manager.pauseDownload(task.id),
        );
      case DownloadStatus.paused:
      case DownloadStatus.failed:
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _actionButton(
              androidIcon: const Icon(Icons.refresh),
              desktopIcon: const Icon(fluent.FluentIcons.refresh),
              label: task.status == DownloadStatus.failed
                  ? 'common.retry'.i18n
                  : 'download.resume'.i18n,
              onPressed: () => _manager.resumeDownload(task.id),
            ),
            _actionButton(
              androidIcon: const Icon(Icons.delete_outline),
              desktopIcon: const Icon(fluent.FluentIcons.delete),
              label: 'common.delete'.i18n,
              onPressed: () => _manager.cancelDownload(task.id),
            ),
          ],
        );
    }
  }

  Widget _buildTaskInfo(DownloadTaskInfo task) {
    final completed = task.status == DownloadStatus.completed;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                task.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            const SizedBox(width: 8),
            _buildStatusBadge(task),
          ],
        ),
        if (!completed) ...[
          const SizedBox(height: 8),
          ProgressBar(value: task.progress.clamp(0.0, 1.0).toDouble()),
          const SizedBox(height: 6),
          Text(
            _progressLabel(task),
            style: const TextStyle(fontSize: 12),
          ),
          if (task.status == DownloadStatus.failed &&
              task.errorMessage != null &&
              task.errorMessage!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                task.errorMessage!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: Colors.red),
              ),
            ),
        ] else ...[
          const SizedBox(height: 6),
          Text(
            _formatBytes(task.totalBytes),
            style: const TextStyle(fontSize: 12),
          ),
        ],
      ],
    );
  }

  Widget _buildAndroidCard(DownloadTaskInfo task) {
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildTaskInfo(task),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: _buildTaskActions(task),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDesktopCard(DownloadTaskInfo task) {
    return fluent.Card(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(child: _buildTaskInfo(task)),
          const SizedBox(width: 12),
          _buildTaskActions(task),
        ],
      ),
    );
  }

  Widget _buildFilterChips() {
    return Obx(
      () => Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          PlatformToggleButton(
            checked: _filter.value == _DownloadFilter.all,
            onChanged: (_) => _filter.value = _DownloadFilter.all,
            text: 'download.tab-all'.i18n,
          ),
          PlatformToggleButton(
            checked: _filter.value == _DownloadFilter.downloading,
            onChanged: (_) => _filter.value = _DownloadFilter.downloading,
            text: 'download.tab-downloading'.i18n,
          ),
          PlatformToggleButton(
            checked: _filter.value == _DownloadFilter.completed,
            onChanged: (_) => _filter.value = _DownloadFilter.completed,
            text: 'download.tab-completed'.i18n,
          ),
        ],
      ),
    );
  }

  Widget _buildUsageText() {
    return Text(
      FlutterI18n.translate(
        context,
        'download.usage',
        translationParams: {'size': _formatBytes(_totalUsage)},
      ),
      style: const TextStyle(fontSize: 12),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const PlatformWidget(
            androidWidget: Icon(
              Icons.download_rounded,
              size: 64,
              color: Colors.grey,
            ),
            desktopWidget: fluent.Icon(
              fluent.FluentIcons.download,
              size: 64,
              color: Colors.grey,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            'download.empty'.i18n,
            style: const TextStyle(color: Colors.grey),
          ),
        ],
      ),
    );
  }

  Widget _buildTaskList() {
    final tasks = _filteredTasks;
    if (tasks.isEmpty) {
      return _buildEmptyState();
    }
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      itemCount: tasks.length,
      itemBuilder: (context, index) {
        final task = tasks[index];
        return Platform.isAndroid
            ? _buildAndroidCard(task)
            : _buildDesktopCard(task);
      },
    );
  }

  Widget _buildAndroid(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('common.download-manager'.i18n),
        actions: [
          Obx(
            () => IconButton(
              tooltip: 'download.clear-completed'.i18n,
              icon: const Icon(Icons.delete_sweep_outlined),
              onPressed: _hasCompletedTasks ? () => _clearCompleted() : null,
            ),
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: _buildFilterChips(),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: _buildUsageText(),
          ),
          Expanded(
            child: Obx(() => _buildTaskList()),
          ),
        ],
      ),
    );
  }

  Widget _buildDesktop(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                'common.download-manager'.i18n,
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const Spacer(),
              fluent.Button(
                onPressed: _openDownloadFolder,
                child: Text('download.open-folder'.i18n),
              ),
              const SizedBox(width: 8),
              Obx(
                () => fluent.FilledButton(
                  onPressed:
                      _hasCompletedTasks ? () => _clearCompleted() : null,
                  child: Text('download.clear-completed'.i18n),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _buildFilterChips(),
          const SizedBox(height: 8),
          _buildUsageText(),
          const SizedBox(height: 8),
          Expanded(
            child: Obx(() => _buildTaskList()),
          ),
        ],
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
