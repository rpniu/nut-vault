import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import '../../core/theme.dart';
import '../../format/display.dart';
import '../../models/resource.dart';
import '../../services/api_service.dart';
import '../../services/playback_service.dart';
import '../../services/providers.dart';
import '../glass_surface.dart';

/// 音频预览：复用 `video_player` / `PlaybackPlatform` 播放常见音频容器（PLAN.md 决策 23）。
///
/// 进入后不自动播放，由用户选择「直接播放」（流式）或「下载后播放」（先取到本地再播）。
/// Web 端 `<video>`/`<audio>` 无法携带 Bearer 头，流式入口置灰并提示使用下载后播放。
class AudioPreview extends ConsumerStatefulWidget {
  const AudioPreview({
    super.key,
    required this.resource,
    this.platform,
  });

  final Resource resource;

  /// 测试用：替换各平台的播放源准备方式。
  final PlaybackPlatform? platform;

  @override
  ConsumerState<AudioPreview> createState() => _AudioPreviewState();
}

class _AudioPreviewState extends ConsumerState<AudioPreview> {
  PreparedPlayback? _prepared;
  VideoPlayerController? _controller;
  CancelToken? _cancelToken;
  String? _error;
  bool _downloading = false;
  bool _starting = false;
  double _downloadProgress = 0;

  PlaybackPlatform get _platform => widget.platform ?? const SystemPlaybackPlatform();

  @override
  void dispose() {
    _cancelToken?.cancel('界面已关闭');
    final PreparedPlayback? prepared = _prepared;
    if (prepared != null) {
      prepared.controller.removeListener(_onTick);
      unawaited(prepared.release());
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
      final Uri uri = kIsWeb
          ? Uri.parse(await api.fileTicketUrl(widget.resource.id))
          : Uri.parse(api.fileUrl(widget.resource.id));
      final Map<String, String>? headers = kIsWeb || token == null || token.isEmpty
          ? null
          : <String, String>{'Authorization': 'Bearer $token'};
      final PreparedPlayback prepared = _platform.prepareStreaming(uri, headers: headers);
      await _attach(prepared);
    } catch (err) {
      if (!mounted) return;
      setState(() => _error = '音频无法播放：$err');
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

  Future<void> _attach(PreparedPlayback prepared) async {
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
      setState(() => _error = '音频无法播放：$err');
    }
  }

  Future<void> _togglePlay() async {
    final VideoPlayerController? controller = _controller;
    if (controller == null) return;
    if (controller.value.isPlaying) {
      await controller.pause();
    } else {
      await controller.play();
    }
  }

  Future<void> _seekTo(double milliseconds) async {
    await _controller?.seekTo(Duration(milliseconds: milliseconds.round()));
  }

  Future<void> _toggleMute() async {
    final VideoPlayerController? controller = _controller;
    if (controller == null) return;
    await controller.setVolume(controller.value.volume > 0 ? 0 : 1);
  }

  @override
  Widget build(BuildContext context) {
    final VideoPlayerController? controller = _controller;
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final VaultColors vault = context.vaultColors;
    final bool streaming = _platform.streamingSupported;

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 440),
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
              SquircleIconBadge(
                icon: iconForKind(widget.resource.kind),
                color: vault.colorForKind(widget.resource.kind),
                size: 72,
                iconSize: 36,
              ),
              const SizedBox(height: 16),
              Text(
                widget.resource.name,
                textAlign: TextAlign.center,
                style: TextStyle(color: scheme.onSurface, fontSize: 16, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 4),
              Text(
                '${kindLabel(widget.resource.kind)} · ${formatBytes(widget.resource.size)}',
                style: TextStyle(
                  color: scheme.onSurfaceVariant,
                  fontSize: 12.5,
                  fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(height: 22),
              if (controller != null)
                _controls(context, controller)
              else ...<Widget>[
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
                        onPressed: !_starting ? _startDownloaded : null,
                        icon: const Icon(Icons.download_rounded),
                        label: const Text('下载后播放'),
                      ),
                    ],
                  ),
                  if (!streaming) ...<Widget>[
                    const SizedBox(height: 12),
                    Text(
                      '浏览器播放无法携带鉴权头，请使用「下载后播放」',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
                    ),
                  ],
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _controls(BuildContext context, VideoPlayerController controller) {
    final VideoPlayerValue value = controller.value;
    final Duration duration = value.duration;
    final Duration position = value.position;
    final double max = duration.inMilliseconds.toDouble();
    final double current = position.inMilliseconds.toDouble().clamp(0, max <= 0 ? 0 : max);
    final ColorScheme scheme = Theme.of(context).colorScheme;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Slider(
          value: current,
          min: 0,
          max: max <= 0 ? 1 : max,
          onChanged: max <= 0 ? null : _seekTo,
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: <Widget>[
            Text(
              _formatDuration(position),
              style: TextStyle(
                color: scheme.onSurfaceVariant,
                fontSize: 12,
                fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
              ),
            ),
            Text(
              _formatDuration(duration),
              style: TextStyle(
                color: scheme.onSurfaceVariant,
                fontSize: 12,
                fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            IconButton(
              icon: Icon(
                value.volume > 0 ? Icons.volume_up_rounded : Icons.volume_off_rounded,
              ),
              tooltip: value.volume > 0 ? '静音' : '取消静音',
              onPressed: _toggleMute,
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              onPressed: _togglePlay,
              icon: Icon(value.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded),
              label: Text(value.isPlaying ? '暂停' : '播放'),
            ),
            const SizedBox(width: 8),
            PopupMenuButton<double>(
              tooltip: '倍速',
              initialValue: value.playbackSpeed,
              onSelected: (double speed) => controller.setPlaybackSpeed(speed),
              itemBuilder: (BuildContext context) => const <double>[0.5, 0.75, 1, 1.25, 1.5, 2]
                  .map(
                    (double s) => PopupMenuItem<double>(
                      value: s,
                      child: Text('${s}x'),
                    ),
                  )
                  .toList(),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                child: Text(
                  '${value.playbackSpeed}x',
                  style: TextStyle(
                    color: scheme.onSurface,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  String _formatDuration(Duration duration) {
    final int totalSeconds = duration.inSeconds;
    final int hours = totalSeconds ~/ 3600;
    final int minutes = (totalSeconds % 3600) ~/ 60;
    final int seconds = totalSeconds % 60;
    String two(int n) => n.toString().padLeft(2, '0');
    if (hours > 0) return '$hours:${two(minutes)}:${two(seconds)}';
    return '${two(minutes)}:${two(seconds)}';
  }
}
