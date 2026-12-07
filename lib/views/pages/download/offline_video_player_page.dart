import 'dart:io';

import 'package:auto_orientation/auto_orientation.dart';
import 'package:fluent_ui/fluent_ui.dart' as fluent;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:miru_app/utils/layout.dart';
import 'package:miru_app/views/widgets/platform_widget.dart';

/// Built-in cross-platform offline player for downloaded MP4 and local M3U8
/// playlists stored inside Miru's application support directory.
///
/// Playing inside Miru avoids Android 7+ `FileUriExposedException` and app
/// sandbox UID permission denials when playing multi-segment local M3U8 caches.
class OfflineVideoPlayerPage extends StatefulWidget {
  const OfflineVideoPlayerPage({
    super.key,
    required this.filePath,
    required this.title,
    this.subtitle,
  });

  final String filePath;
  final String title;
  final String? subtitle;

  static Future<void> open(
    BuildContext context, {
    required String filePath,
    required String title,
    String? subtitle,
  }) {
    if (Platform.isAndroid) {
      return Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => OfflineVideoPlayerPage(
            filePath: filePath,
            title: title,
            subtitle: subtitle,
          ),
        ),
      );
    }
    return fluent.Navigator.of(context).push(
      fluent.FluentPageRoute<void>(
        builder: (_) => OfflineVideoPlayerPage(
          filePath: filePath,
          title: title,
          subtitle: subtitle,
        ),
      ),
    );
  }

  @override
  State<OfflineVideoPlayerPage> createState() => _OfflineVideoPlayerPageState();
}

class _OfflineVideoPlayerPageState extends State<OfflineVideoPlayerPage> {
  late final Player _player = Player(
    configuration: const PlayerConfiguration(
      bufferSize: 256 * 1024 * 1024,
    ),
  );
  late final VideoController _videoController = VideoController(_player);

  @override
  void initState() {
    super.initState();
    _initPlayback();
  }

  Future<void> _initPlayback() async {
    if (Platform.isAndroid) {
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      await AutoOrientation.landscapeAutoMode(forceSensor: true);
    }
    await _player.open(Media(widget.filePath));
  }

  @override
  void dispose() {
    if (Platform.isAndroid) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      if (!LayoutUtils.isTablet) {
        SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.portraitUp,
          DeviceOrientation.portraitDown,
        ]);
      }
    }
    _player.dispose();
    super.dispose();
  }

  String get _headerTitle {
    final sub = widget.subtitle?.trim() ?? '';
    return sub.isEmpty ? widget.title : '${widget.title} - $sub';
  }

  Widget _buildAndroid(BuildContext context) {
    return Theme(
      data: ThemeData.dark(useMaterial3: true),
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: MaterialVideoControlsTheme(
            normal: MaterialVideoControlsThemeData(
              displaySeekBar: true,
              topButtonBar: [
                IconButton(
                  icon: const Icon(Icons.arrow_back, color: Colors.white),
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _headerTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            fullscreen: MaterialVideoControlsThemeData(
              displaySeekBar: true,
              topButtonBar: [
                IconButton(
                  icon: const Icon(Icons.arrow_back, color: Colors.white),
                  onPressed: () => Navigator.of(context).maybePop(),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _headerTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            child: Center(
              child: Video(
                controller: _videoController,
                controls: MaterialVideoControls,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDesktop(BuildContext context) {
    return fluent.FluentTheme(
      data: fluent.FluentThemeData.dark(),
      child: Material(
        color: Colors.black,
        child: MaterialDesktopVideoControlsTheme(
          normal: MaterialDesktopVideoControlsThemeData(
            displaySeekBar: true,
            topButtonBar: [
              MaterialDesktopCustomButton(
                icon: const Icon(Icons.arrow_back, color: Colors.white),
                onPressed: () => Navigator.of(context).maybePop(),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _headerTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          fullscreen: MaterialDesktopVideoControlsThemeData(
            displaySeekBar: true,
            topButtonBar: [
              MaterialDesktopCustomButton(
                icon: const Icon(Icons.arrow_back, color: Colors.white),
                onPressed: () => Navigator.of(context).maybePop(),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _headerTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          child: Center(
            child: Video(
              controller: _videoController,
              controls: MaterialDesktopVideoControls,
            ),
          ),
        ),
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
