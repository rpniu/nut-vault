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
import '../../services/preview_source.dart';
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
/// 默认自动播放（本地直接读取本地路径，云端优先流式播放）；
/// 当平台不支持流式或用户主动选择时，也可「下载后播放」。
/// 底部控制区独立位于视频画面之外，任何状态下都不叠加遮挡画面。
class VideoPreview extends ConsumerStatefulWidget {
  const VideoPreview({
    super.key,
    required this.resource,
    required this.source,
    this.onFullscreenChanged,
    this.onControlsVisibilityChanged,
    this.exitFullscreenSignal,
    this.autoPlay = true,
    this.platform,
  });

  final Resource resource;

  /// 内容来源（云端接口或本地路径），与其他预览组件共用同一抽象。
  final PreviewSource source;

  /// 视频全屏时隐藏顶栏，退出后恢复。
  final ValueChanged<bool>? onFullscreenChanged;

  /// 控制栏显隐变化时通知外层（用于联动预览页顶栏）。
  final ValueChanged<bool>? onControlsVisibilityChanged;

  /// 外部触发退出全屏的信号（例如系统返回键在全屏态下优先退出全屏）。
  final ValueNotifier<int>? exitFullscreenSignal;

  /// 进入预览时是否默认自动播放。
  final bool autoPlay;

  /// 测试用：替换各平台的播放源准备方式。
  final PlaybackPlatform? platform;

  @override
  ConsumerState<VideoPreview> createState() => _VideoPreviewState();
}

class _VideoPreviewState extends ConsumerState<VideoPreview> {
  /// 控制栏展开后无操作自动收起的等待时长。
  static const Duration _controlsHideDelay = Duration(seconds: 3);

  PreparedPlayback? _prepared;
  VideoPlayerController? _controller;
  CancelToken? _cancelToken;
  String? _error;
  bool _fullscreen = false;
  bool _controlsVisible = true;
  Timer? _hideTimer;
  // 拖动进度条期间置位，避免自动收起定时器打断用户操作。
  bool _draggingSlider = false;
  // 拖动中的预览毫秒值：拖动时不频繁调用 seekTo，松手时再跳转。
  final ValueNotifier<double?> _dragValue = ValueNotifier<double?>(null);
  bool _downloading = false;
  // 准备播放源期间置位，防止重复点击创建多个控制器与临时文件。
  bool _starting = false;
  // 切换来源或销毁时递增，作废在途的异步 initialize/play，避免旧控制器覆盖新源。
  int _generation = 0;
  double _downloadProgress = 0;

  PlaybackPlatform get _platform => widget.platform ?? const SystemPlaybackPlatform();

  @override
  void initState() {
    super.initState();
    widget.exitFullscreenSignal?.addListener(_handleExitFullscreenSignal);
    if (widget.autoPlay) {
      if (widget.source.isLocal) {
        Future<void>.microtask(_startLocal);
      } else if (_platform.streamingSupported) {
        Future<void>.microtask(_startStreaming);
      }
    }
  }

  @override
  void didUpdateWidget(covariant VideoPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.exitFullscreenSignal != widget.exitFullscreenSignal) {
      oldWidget.exitFullscreenSignal?.removeListener(_handleExitFullscreenSignal);
      widget.exitFullscreenSignal?.addListener(_handleExitFullscreenSignal);
    }
    if (!identical(oldWidget.source, widget.source)) {
      _resetAndReload();
    }
  }

  /// 切换来源时释放旧播放源与定时器，并按当前 autoPlay 重新开始。
  void _resetAndReload() {
    _generation++;
    _cancelHide();
    _cancelToken?.cancel('切换资源');
    _cancelToken = null;
    final PreparedPlayback? previous = _prepared;
    _prepared = null;
    _controller = null;
    if (previous != null) {
      previous.controller.removeListener(_onTick);
      unawaited(previous.release());
    }
    setState(() {
      _error = null;
      _downloading = false;
      _starting = false;
      _downloadProgress = 0;
      _draggingSlider = false;
      _controlsVisible = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.onControlsVisibilityChanged?.call(true);
    });
    if (widget.autoPlay) {
      if (widget.source.isLocal) {
        Future<void>.microtask(_startLocal);
      } else if (_platform.streamingSupported) {
        Future<void>.microtask(_startStreaming);
      }
    }
  }

  void _handleExitFullscreenSignal() {
    if (_fullscreen && mounted) {
      unawaited(_toggleFullscreen());
    }
  }

  @override
  void dispose() {
    _generation++;
    _hideTimer?.cancel();
    _dragValue.dispose();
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
    if (!mounted) return;
    final VideoPlayerController? controller = _controller;
    if (controller == null) return;
    final VideoPlayerValue value = controller.value;
    // 播放中途断流或解码报错时立即切回错误卡片，避免画面一直卡死或黑屏。
    if (value.hasError) {
      final String detail = value.errorDescription?.trim() ?? '';
      final String message = detail.isEmpty ? '播放中断或解码失败，请重试' : '播放中断：$detail';
      final PreparedPlayback? failed = _prepared;
      _prepared = null;
      _controller = null;
      _dragValue.value = null;
      _draggingSlider = false;
      _cancelHide();
      if (failed != null) {
        failed.controller.removeListener(_onTick);
        unawaited(failed.release());
      }
      setState(() {
        _error = message;
        _controlsVisible = true;
      });
      widget.onControlsVisibilityChanged?.call(true);
      return;
    }
    // 播放到结尾时取消自动收起，保持控制栏与中央重播入口可见。
    if (isVideoCompleted(value)) {
      _cancelHide();
      if (!_controlsVisible) {
        _setControlsVisible(true);
      }
    }
  }

  void _setControlsVisible(bool visible) {
    if (_controlsVisible == visible) return;
    setState(() => _controlsVisible = visible);
    widget.onControlsVisibilityChanged?.call(visible);
  }

  /// 播放中调度控制栏自动收起；暂停或尚未开始时不调度，避免收起后找不到入口。
  void _scheduleHide() {
    _hideTimer?.cancel();
    if (_draggingSlider) return;
    final VideoPlayerController? controller = _controller;
    if (!mounted || controller == null || !controller.value.isPlaying) return;
    _hideTimer = Timer(_controlsHideDelay, () {
      if (mounted && _controlsVisible) _setControlsVisible(false);
    });
  }

  void _cancelHide() {
    _hideTimer?.cancel();
  }

  /// 流式播放：地址与鉴权头交给播放后端（仅云端）。
  Future<void> _startStreaming() async {
    if (_starting) return;
    final int generation = _generation;
    final StreamingEndpoint? endpoint = widget.source.streamingEndpoint();
    if (endpoint == null) return;
    setState(() {
      _starting = true;
      _error = null;
    });

    try {
      final PreparedPlayback prepared = widget.source.prepareStreamingPlayback(_platform);
      if (!mounted || generation != _generation) {
        await prepared.release();
        return;
      }
      await _attach(prepared);
    } catch (err) {
      if (!mounted || generation != _generation) return;
      setState(() => _error = '视频无法播放：$err');
    } finally {
      if (mounted && generation == _generation) setState(() => _starting = false);
    }
  }

  /// 本地视频：直接把本地路径交给播放器，不经过网络也不落临时文件。
  Future<void> _startLocal() async {
    if (_starting) return;
    final int generation = _generation;
    setState(() {
      _starting = true;
      _error = null;
    });

    try {
      final PreparedPlayback prepared = await widget.source.preparePlayback(_platform);
      if (!mounted || generation != _generation) {
        await prepared.release();
        return;
      }
      await _attach(prepared);
    } catch (err) {
      if (!mounted || generation != _generation) return;
      setState(() => _error = '视频无法播放：${previewErrorMessage(err)}');
    } finally {
      if (mounted && generation == _generation) setState(() => _starting = false);
    }
  }

  /// 云端「下载后播放」：带鉴权头取到临时文件再播，可取消。
  Future<void> _startDownloaded() async {
    if (_starting) return;
    final int generation = _generation;
    final CancelToken token = CancelToken();
    _cancelToken = token;
    setState(() {
      _starting = true;
      _error = null;
      _downloading = true;
      _downloadProgress = 0;
    });

    try {
      final PreparedPlayback prepared = await widget.source.preparePlayback(
        _platform,
        onProgress: (int received, int total) {
          if (!mounted || generation != _generation || total <= 0) return;
          setState(() => _downloadProgress = received / total);
        },
        cancelToken: token,
      );
      if (!mounted || generation != _generation) {
        await prepared.release();
        return;
      }
      setState(() => _downloading = false);
      await _attach(prepared);
    } on DioException catch (err) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _downloading = false;
        _error = CancelToken.isCancel(err)
            ? '已取消下载'
            : '下载失败：${ApiService.toApiException(err).message}';
      });
    } catch (err) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _downloading = false;
        _error = '下载失败：$err';
      });
    } finally {
      if (generation == _generation) {
        _cancelToken = null;
        if (mounted) setState(() => _starting = false);
      }
    }
  }

  void _cancelDownload() {
    _cancelToken?.cancel('用户取消');
  }

  /// 初始化控制器并开始播放；失败时释放播放源并显示原因。
  Future<void> _attach(PreparedPlayback prepared) async {
    final int generation = _generation;
    // 先释放已有播放源：直接覆盖会让旧控制器与临时文件永远不被清理。
    final PreparedPlayback? previous = _prepared;
    if (previous != null) {
      previous.controller.removeListener(_onTick);
      _prepared = null;
      _controller = null;
      await previous.release();
    }
    if (!mounted || generation != _generation) {
      await prepared.release();
      return;
    }

    try {
      await prepared.controller.initialize();
      if (!mounted || generation != _generation) {
        await prepared.release();
        return;
      }
      prepared.controller.addListener(_onTick);
      await prepared.controller.play();
      if (!mounted || generation != _generation) {
        prepared.controller.removeListener(_onTick);
        await prepared.release();
        return;
      }
      setState(() {
        _prepared = prepared;
        _controller = prepared.controller;
      });
      _scheduleHide();
    } catch (err) {
      await prepared.release();
      if (!mounted || generation != _generation) return;
      setState(() => _error = '视频无法播放：$err');
    }
  }

  Future<void> _togglePlay() async {
    final VideoPlayerController? controller = _controller;
    if (controller == null) return;
    if (controller.value.isPlaying) {
      await controller.pause();
      _cancelHide();
      return;
    }
    if (isVideoCompleted(controller.value)) {
      await controller.seekTo(Duration.zero);
    }
    await controller.play();
    _scheduleHide();
  }

  void _toggleControls() {
    final bool next = !_controlsVisible;
    _setControlsVisible(next);
    if (next) {
      _scheduleHide();
    } else {
      _cancelHide();
    }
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
    final ImageProvider? thumbnail = widget.resource.encrypted ? null : widget.source.thumbnail(512);
    if (thumbnail == null) return fallback;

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
            Image(
              image: thumbnail,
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
    final bool local = widget.source.isLocal;
    final bool streaming = !local && _platform.streamingSupported;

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
                if (local)
                  FilledButton.icon(
                    onPressed: _starting ? null : _startLocal,
                    icon: const Icon(Icons.play_arrow_rounded),
                    label: const Text('播放'),
                  )
                else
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
                if (!local && !streaming) ...<Widget>[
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
    final VideoPlayerValue initial = controller.value;
    final double aspectRatio = initial.aspectRatio > 0 ? initial.aspectRatio : 16 / 9;

    return ColoredBox(
      color: Colors.black,
      child: Column(
        children: <Widget>[
          Expanded(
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
                      ValueListenableBuilder<VideoPlayerValue>(
                        valueListenable: controller,
                        builder: (BuildContext context, VideoPlayerValue value, Widget? _) {
                          final bool completed = isVideoCompleted(value);
                          if (!value.isPlaying && completed) {
                            return VideoCenterReplayButton(onTap: _togglePlay);
                          }
                          return const SizedBox.shrink();
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          ValueListenableBuilder<VideoPlayerValue>(
            valueListenable: controller,
            builder: (BuildContext context, VideoPlayerValue value, Widget? _) {
              final bool completed = isVideoCompleted(value);
              // 播完后强制保留控制区，保证中央重播按钮与底部控制都能看到。
              final bool showControls = _controlsVisible || completed;
              return _controlsPanel(value, value.duration, value.position, completed, showControls);
            },
          ),
        ],
      ),
    );
  }

  /// 底部控制区：占据视频画面之外的独立底部区域，任何状态下都不叠加在画面上。
  ///
  /// 展开时显示进度条与操作按钮；收起时仅保留贴底细进度条提示播放进度，
  /// 视频画面始终完整可见。
  Widget _controlsPanel(
    VideoPlayerValue value,
    Duration duration,
    Duration position,
    bool completed,
    bool visible,
  ) {
    final double max = duration.inMilliseconds.toDouble();
    final double current = position.inMilliseconds.toDouble().clamp(0, max <= 0 ? 0 : max);
    final double buffered = _bufferedMilliseconds(value).clamp(0, max <= 0 ? 0 : max);
    final bool reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;

    return ColoredBox(
      color: Colors.black,
      child: SafeArea(
        top: false,
        child: AnimatedSize(
          duration: reduceMotion ? Duration.zero : const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: visible
              ? _expandedControls(value, duration, position, max, current, buffered, completed)
              : _SlimProgressBar(
                  progress: max <= 0 ? 0 : current / max,
                  buffered: max <= 0 ? 0 : buffered / max,
                ),
        ),
      ),
    );
  }

  Widget _expandedControls(
    VideoPlayerValue value,
    Duration duration,
    Duration position,
    double max,
    double current,
    double buffered,
    bool completed,
  ) {
    final SliderThemeData base = SliderTheme.of(context);
    return ValueListenableBuilder<double?>(
      valueListenable: _dragValue,
      builder: (BuildContext context, double? dragMs, Widget? _) {
        final double displayMs = (dragMs ?? current).clamp(0, max <= 0 ? 0 : max);
        final Duration displayPosition = Duration(milliseconds: displayMs.round());
        return Padding(
          padding: const EdgeInsets.fromLTRB(8, 2, 8, 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              SliderTheme(
                data: base.copyWith(
                  activeTrackColor: Colors.white,
                  inactiveTrackColor: Colors.white24,
                  secondaryActiveTrackColor: Colors.white38,
                  thumbColor: Colors.white,
                  overlayColor: Colors.white24,
                  trackHeight: 3,
                  thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                  overlayShape: const RoundSliderOverlayShape(overlayRadius: 18),
                ),
                child: Slider(
                  value: max <= 0 ? 0 : displayMs,
                  max: max <= 0 ? 1 : max,
                  secondaryTrackValue: max <= 0 ? null : buffered,
                  onChangeStart: max <= 0
                      ? null
                      : (double v) {
                          _draggingSlider = true;
                          _dragValue.value = v;
                          _cancelHide();
                        },
                  onChanged: max <= 0 ? null : (double v) => _dragValue.value = v,
                  onChangeEnd: max <= 0
                      ? null
                      : (double v) {
                          _draggingSlider = false;
                          _dragValue.value = null;
                          unawaited(_seekTo(v));
                          _scheduleHide();
                        },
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
                    '${_formatDuration(displayPosition)} / ${_formatDuration(duration)}',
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
                    onOpened: _cancelHide,
                    onCanceled: _scheduleHide,
                    onSelected: (double speed) {
                      _controller?.setPlaybackSpeed(speed);
                      _scheduleHide();
                    },
                    itemBuilder: (BuildContext context) => <PopupMenuEntry<double>>[
                      for (final double speed in <double>[0.5, 0.75, 1.0, 1.25, 1.5, 2.0])
                        PopupMenuItem<double>(value: speed, child: Text('${speed}x')),
                    ],
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: Text(
                            '${value.playbackSpeed}x',
                            style: const TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ),
                    ),
                  ),
                  PopupMenuButton<double>(
                    tooltip: '音量',
                    initialValue: value.volume,
                    onOpened: _cancelHide,
                    onCanceled: _scheduleHide,
                    onSelected: (double volume) {
                      _controller?.setVolume(volume);
                      _scheduleHide();
                    },
                    itemBuilder: (BuildContext context) => <PopupMenuEntry<double>>[
                      for (final double volume in <double>[0, 0.25, 0.5, 0.75, 1])
                        PopupMenuItem<double>(value: volume, child: Text('${(volume * 100).round()}%')),
                    ],
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                      child: Center(
                        child: Icon(
                          value.volume == 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded,
                          color: Colors.white70,
                          size: 20,
                        ),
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
      },
    );
  }

  /// 取所有已缓冲区间的最远终点（毫秒），用于进度条的缓冲轨道。
  double _bufferedMilliseconds(VideoPlayerValue value) {
    double end = 0;
    for (final DurationRange range in value.buffered) {
      final double ms = range.end.inMilliseconds.toDouble();
      if (ms > end) end = ms;
    }
    return end;
  }

  String _formatDuration(Duration duration) {
    final int totalSeconds = duration.inSeconds;
    final int hours = totalSeconds ~/ 3600;
    final int minutes = (totalSeconds % 3600) ~/ 60;
    final int seconds = totalSeconds % 60;
    String two(int n) => n.toString().padLeft(2, '0');
    if (hours > 0) return '${two(hours)}:${two(minutes)}:${two(seconds)}';
    return '${two(minutes)}:${two(seconds)}';
  }
}

/// 控制区收起时贴底显示的细进度条：位于视频画面之外的独立窄条，不遮挡内容。
class _SlimProgressBar extends StatelessWidget {
  const _SlimProgressBar({
    required this.progress,
    required this.buffered,
  });

  /// 已播放比例，取值 0..1。
  final double progress;

  /// 已缓冲比例，取值 0..1。
  final double buffered;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 3,
      width: double.infinity,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          const ColoredBox(color: Colors.white24),
          FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: buffered.clamp(0, 1),
            child: const ColoredBox(color: Colors.white38),
          ),
          FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: progress.clamp(0, 1),
            child: const ColoredBox(color: Colors.white),
          ),
        ],
      ),
    );
  }
}
