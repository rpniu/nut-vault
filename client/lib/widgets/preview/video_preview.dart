import 'dart:async';

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:video_player/video_player.dart';

import '../../core/theme.dart';
import '../../format/display.dart';
import '../../models/resource.dart';
import '../../services/api_service.dart';
import '../../services/playback_service.dart';
import '../../services/providers.dart';
import '../glass_surface.dart';

/// 判断视频是否已播放完毕。
///
/// 部分播放后端结束时 position 可能比 duration 略小，留出 200ms 容差避免停在末尾无法重播。
bool isVideoCompleted(VideoPlayerValue value) {
  if (value.duration <= Duration.zero) return false;
  return value.isCompleted || value.position >= value.duration - const Duration(milliseconds: 200);
}

/// 视频播放完毕后显示在画面中央的重播悬浮按钮（中途暂停不显示，避免遮挡画面）。
class VideoCenterReplayButton extends StatelessWidget {
  const VideoCenterReplayButton({
    super.key,
    required this.onTap,
  });

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: '重新播放',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: GlassSurface(
          darkOverlay: true,
          borderRadius: BorderRadius.circular(999),
          padding: const EdgeInsets.all(14),
          child: const Icon(
            Icons.replay_rounded,
            size: 42,
            color: Colors.white,
          ),
        ),
      ),
    );
  }
}

/// 视频预览：播放暂停、进度拖动、倍速、音量与全屏（决策 64）。
///
/// 进入后不自动播放，由用户选播放方式（决策 73）：直接播放走流式，
/// 下载后播放先把文件取到本地再播。Web 端不提供流式，入口置灰并说明原因。
class VideoPreview extends ConsumerStatefulWidget {
  const VideoPreview({
    super.key,
    required this.resource,
    this.onFullscreenChanged,
    this.exitFullscreenSignal,
    this.autoPlay = true,
    this.platform,
  });

  final Resource resource;

  /// 视频全屏时隐藏顶栏，退出后恢复。
  final ValueChanged<bool>? onFullscreenChanged;

  /// 外部触发退出全屏的信号（例如系统返回键在全屏态下优先退出全屏）。
  final ValueNotifier<int>? exitFullscreenSignal;

  /// 进入预览时是否默认直接流式播放。
  final bool autoPlay;

  /// 测试用：替换各平台的播放源准备方式。
  final PlaybackPlatform? platform;

  @override
  ConsumerState<VideoPreview> createState() => _VideoPreviewState();
}

class _VideoPreviewState extends ConsumerState<VideoPreview> {
  PreparedPlayback? _prepared;
  VideoPlayerController? _controller;
  CancelToken? _cancelToken;
  String? _error;
  bool _fullscreen = false;
  bool _controlsVisible = true;
  bool _downloading = false;
  // 准备播放源期间置位，防止重复点击创建多个控制器与临时文件。
  bool _starting = false;
  double _downloadProgress = 0;

  PlaybackPlatform get _platform => widget.platform ?? const SystemPlaybackPlatform();

  @override
  void initState() {
    super.initState();
    widget.exitFullscreenSignal?.addListener(_handleExitFullscreenSignal);
    if (widget.autoPlay && _platform.streamingSupported) {
      Future<void>.microtask(_startStreaming);
    }
  }

  @override
  void didUpdateWidget(covariant VideoPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.exitFullscreenSignal != widget.exitFullscreenSignal) {
      oldWidget.exitFullscreenSignal?.removeListener(_handleExitFullscreenSignal);
      widget.exitFullscreenSignal?.addListener(_handleExitFullscreenSignal);
    }
  }

  void _handleExitFullscreenSignal() {
    if (_fullscreen && mounted) {
      unawaited(_toggleFullscreen());
    }
  }

  @override
  void dispose() {
    widget.exitFullscreenSignal?.removeListener(_handleExitFullscreenSignal);
    // 退出预览即中止下载并释放播放源，临时文件随之删除。
    _cancelToken?.cancel('界面已关闭');
    final PreparedPlayback? prepared = _prepared;
    if (prepared != null) {
      prepared.controller.removeListener(_onTick);
      unawaited(prepared.release());
    }
    // 全屏状态由本组件写入，销毁时必须还原：在 PageView 里左右滑动会销毁组件，
    // 不还原会永久停在横屏与沉浸模式。
    if (_fullscreen) {
      _fullscreen = false;
      unawaited(SystemChrome.setPreferredOrientations(DeviceOrientation.values));
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    }
    super.dispose();
  }

  void _onTick() {
    if (mounted) setState(() {});
  }

  /// 流式播放：地址与鉴权头交给播放后端。
  Future<void> _startStreaming() async {
    if (_starting) return;
    final ApiService api = ref.read(apiServiceProvider);
    final String? token = ref.read(prefsProvider).accessToken;
    setState(() {
      _starting = true;
      _error = null;
    });

    try {
      final Uri uri = Uri.parse(api.fileUrl(widget.resource.id));
      final Map<String, String>? headers = token == null || token.isEmpty
          ? null
          : <String, String>{'Authorization': 'Bearer $token'};
      final PreparedPlayback prepared = _platform.prepareStreaming(uri, headers: headers);
      await _attach(prepared);
    } catch (err) {
      if (!mounted) return;
      setState(() => _error = '视频无法播放：$err');
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  /// 下载后播放：带鉴权头取到本地再播，可取消。
  Future<void> _startDownloaded() async {
    if (_starting) return;
    final ApiService api = ref.read(apiServiceProvider);
    final CancelToken token = CancelToken();
    _cancelToken = token;
    setState(() {
      _starting = true;
      _error = null;
      _downloading = true;
      _downloadProgress = 0;
    });

    try {
      final PreparedPlayback prepared = await _platform.prepareDownloaded(
        api.dio,
        '/api/resources/${widget.resource.id}/file',
        widget.resource.name,
        onProgress: (int received, int total) {
          if (!mounted || total <= 0) return;
          setState(() => _downloadProgress = received / total);
        },
        cancelToken: token,
      );
      if (!mounted) {
        await prepared.release();
        return;
      }
      setState(() => _downloading = false);
      await _attach(prepared);
    } on DioException catch (err) {
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _error = CancelToken.isCancel(err)
            ? '已取消下载'
            : '下载失败：${ApiService.toApiException(err).message}';
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _error = '下载失败：$err';
      });
    } finally {
      _cancelToken = null;
      if (mounted) setState(() => _starting = false);
    }
  }

  void _cancelDownload() {
    _cancelToken?.cancel('用户取消');
  }

  /// 初始化控制器并开始播放；失败时释放播放源并显示原因。
  Future<void> _attach(PreparedPlayback prepared) async {
    // 先释放已有播放源：直接覆盖会让旧控制器与临时文件永远不被清理。
    final PreparedPlayback? previous = _prepared;
    if (previous != null) {
      previous.controller.removeListener(_onTick);
      _prepared = null;
      _controller = null;
      await previous.release();
    }

    try {
      await prepared.controller.initialize();
      prepared.controller.addListener(_onTick);
      await prepared.controller.play();
      if (!mounted) {
        await prepared.release();
        return;
      }
      setState(() {
        _prepared = prepared;
        _controller = prepared.controller;
      });
    } catch (err) {
      await prepared.release();
      if (!mounted) return;
      setState(() => _error = '视频无法播放：$err');
    }
  }

  Future<void> _togglePlay() async {
    final VideoPlayerController? controller = _controller;
    if (controller == null) return;
    if (controller.value.isPlaying) {
      await controller.pause();
      return;
    }
    if (isVideoCompleted(controller.value)) {
      await controller.seekTo(Duration.zero);
    }
    await controller.play();
  }

  void _toggleControls() {
    setState(() => _controlsVisible = !_controlsVisible);
  }

  Future<void> _seekTo(double milliseconds) async {
    await _controller?.seekTo(Duration(milliseconds: milliseconds.round()));
  }

  Future<void> _toggleFullscreen() async {
    final bool next = !_fullscreen;
    setState(() => _fullscreen = next);
    widget.onFullscreenChanged?.call(next);

    if (next) {
      await SystemChrome.setPreferredOrientations(<DeviceOrientation>[
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
  }

  @override
  Widget build(BuildContext context) {
    final VideoPlayerController? controller = _controller;
    if (controller == null) {
      // 自动播放缓冲期间先展示深色加载态，避免闪现启动卡片；失败或不支持流式时回退到启动卡片。
      if (_starting && !_downloading && _error == null) {
        return const ColoredBox(
          color: Colors.black,
          child: Center(
            child: CircularProgressIndicator(color: Colors.white),
          ),
        );
      }
      return _launcher(context);
    }
    return _player(controller);
  }

  /// 启动/重试卡片顶部的视频缩略图（保持原比例，加密或加载失败时回退为视频图标）。
  Widget _launcherPreview(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final VaultColors vault = context.vaultColors;
    final Widget fallback = SquircleIconBadge(
      icon: iconForKind(widget.resource.kind),
      color: vault.videoTint,
      size: 68,
      iconSize: 34,
    );
    if (widget.resource.encrypted) return fallback;

    final ApiService api = ref.read(apiServiceProvider);
    final String? token = ref.read(prefsProvider).accessToken;
    final Map<String, String> headers = token == null || token.isEmpty
        ? const <String, String>{}
        : <String, String>{'Authorization': 'Bearer $token'};

    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 220, maxWidth: 360),
      child: Container(
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: scheme.outlineVariant, width: 0.8),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          alignment: Alignment.center,
          children: <Widget>[
            Image.network(
              api.thumbnailUrl(widget.resource.id, width: 512),
              headers: headers,
              fit: BoxFit.contain,
              errorBuilder: (BuildContext context, Object error, StackTrace? stack) => Padding(
                padding: const EdgeInsets.all(24),
                child: fallback,
              ),
            ),
            IgnorePointer(
              child: GlassSurface(
                darkOverlay: true,
                borderRadius: BorderRadius.circular(999),
                padding: const EdgeInsets.all(10),
                blurSigma: 12,
                child: const Icon(Icons.play_arrow_rounded, size: 28, color: Colors.white),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 未开始播放时的精致卡片入口页。
  Widget _launcher(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final VaultColors vault = context.vaultColors;
    final bool streaming = _platform.streamingSupported;

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 420),
          padding: const EdgeInsets.all(28),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: scheme.outlineVariant, width: 0.8),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: vault.subtleCardShadow,
                blurRadius: 24,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              _launcherPreview(context),
              const SizedBox(height: 14),
              Text(
                widget.resource.name,
                textAlign: TextAlign.center,
                style: TextStyle(color: scheme.onSurface, fontSize: 16, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 4),
              Text(
                formatBytes(widget.resource.size),
                style: TextStyle(
                  color: scheme.onSurfaceVariant,
                  fontSize: 12.5,
                  fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(height: 22),
              if (_error != null) ...<Widget>[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                  decoration: BoxDecoration(
                    color: scheme.error.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    _error!,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: scheme.error, fontSize: 13),
                  ),
                ),
                const SizedBox(height: 16),
              ],
              if (_downloading) ...<Widget>[
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    minHeight: 5,
                    value: _downloadProgress == 0 ? null : _downloadProgress,
                  ),
                ),
                const SizedBox(height: 12),
                TextButton(onPressed: _cancelDownload, child: const Text('取消')),
              ] else ...<Widget>[
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  alignment: WrapAlignment.center,
                  children: <Widget>[
                    FilledButton.icon(
                      onPressed: streaming && !_starting ? _startStreaming : null,
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: const Text('直接播放'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _starting ? null : _startDownloaded,
                      icon: const Icon(Icons.download_outlined),
                      label: const Text('下载后播放'),
                    ),
                  ],
                ),
                if (_starting) ...<Widget>[
                  const SizedBox(height: 14),
                  const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                ],
                if (!streaming) ...<Widget>[
                  const SizedBox(height: 14),
                  Text(
                    '浏览器无法为视频请求携带鉴权头，请使用下载后播放',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _player(VideoPlayerController controller) {
    final VideoPlayerValue value = controller.value;
    final Duration duration = value.duration;
    final Duration position = value.position;
    final double aspectRatio = value.aspectRatio > 0 ? value.aspectRatio : 16 / 9;
    final bool completed = isVideoCompleted(value);

    return ColoredBox(
      color: Colors.black,
      child: Stack(
        children: <Widget>[
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _toggleControls,
              onDoubleTap: _togglePlay,
              child: Center(
                child: AspectRatio(
                  aspectRatio: aspectRatio,
                  child: Stack(
                    alignment: Alignment.center,
                    children: <Widget>[
                      VideoPlayer(controller),
                      if (!value.isPlaying && completed)
                        VideoCenterReplayButton(onTap: _togglePlay),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            left: 16,
            right: 16,
            bottom: 16,
            child: SafeArea(
              top: false,
              child: IgnorePointer(
                ignoring: !_controlsVisible,
                child: AnimatedOpacity(
                  opacity: _controlsVisible ? 1 : 0,
                  duration: const Duration(milliseconds: 180),
                  child: _controls(value, duration, position, completed),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _controls(VideoPlayerValue value, Duration duration, Duration position, bool completed) {
    final double max = duration.inMilliseconds.toDouble();
    final double current = position.inMilliseconds.toDouble().clamp(0, max <= 0 ? 0 : max);

    return GlassSurface(
      darkOverlay: true,
      borderRadius: BorderRadius.circular(18),
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              activeTrackColor: Colors.white,
              inactiveTrackColor: Colors.white24,
              thumbColor: Colors.white,
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
            ),
            child: Slider(
              value: max <= 0 ? 0 : current,
              max: max <= 0 ? 1 : max,
              onChanged: max <= 0 ? null : _seekTo,
            ),
          ),
          Row(
            children: <Widget>[
              IconButton(
                icon: Icon(
                  value.isPlaying
                      ? Icons.pause_rounded
                      : (completed ? Icons.replay_rounded : Icons.play_arrow_rounded),
                  color: Colors.white,
                ),
                tooltip: value.isPlaying ? '暂停' : (completed ? '重新播放' : '播放'),
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                onPressed: _togglePlay,
              ),
              Text(
                '${_formatDuration(position)} / ${_formatDuration(duration)}',
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 12,
                  fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                ),
              ),
              const Spacer(),
              PopupMenuButton<double>(
                tooltip: '倍速',
                initialValue: value.playbackSpeed,
                onSelected: (double speed) => _controller?.setPlaybackSpeed(speed),
                itemBuilder: (BuildContext context) => <PopupMenuEntry<double>>[
                  for (final double speed in <double>[0.5, 0.75, 1.0, 1.25, 1.5, 2.0])
                    PopupMenuItem<double>(value: speed, child: Text('${speed}x')),
                ],
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  child: Text(
                    '${value.playbackSpeed}x',
                    style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
              PopupMenuButton<double>(
                tooltip: '音量',
                initialValue: value.volume,
                onSelected: (double volume) => _controller?.setVolume(volume),
                itemBuilder: (BuildContext context) => <PopupMenuEntry<double>>[
                  for (final double volume in <double>[0, 0.25, 0.5, 0.75, 1])
                    PopupMenuItem<double>(value: volume, child: Text('${(volume * 100).round()}%')),
                ],
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  child: Icon(
                    value.volume == 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded,
                    color: Colors.white70,
                    size: 20,
                  ),
                ),
              ),
              IconButton(
                icon: Icon(_fullscreen ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded, color: Colors.white),
                tooltip: _fullscreen ? '退出全屏' : '全屏',
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                onPressed: _toggleFullscreen,
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _formatDuration(Duration duration) {
    final int totalSeconds = duration.inSeconds;
    final String minutes = (totalSeconds ~/ 60).toString().padLeft(2, '0');
    final String seconds = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }
}
