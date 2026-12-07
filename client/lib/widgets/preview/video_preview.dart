import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:video_player/video_player.dart';

import '../../models/resource.dart';
import '../../services/api_service.dart';
import '../../services/providers.dart';

/// 视频预览：播放暂停、进度拖动、倍速、音量与全屏（决策 64）。
class VideoPreview extends ConsumerStatefulWidget {
  const VideoPreview({super.key, required this.resource, this.onFullscreenChanged});

  final Resource resource;
  final ValueChanged<bool>? onFullscreenChanged;

  @override
  ConsumerState<VideoPreview> createState() => _VideoPreviewState();
}

class _VideoPreviewState extends ConsumerState<VideoPreview> {
  VideoPlayerController? _controller;
  String? _error;
  bool _fullscreen = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _controller?.removeListener(_onTick);
    _controller?.dispose();
    super.dispose();
  }

  void _onTick() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    final ApiService api = ref.read(apiServiceProvider);
    final String? token = ref.read(prefsProvider).accessToken;

    final VideoPlayerController controller = VideoPlayerController.networkUrl(
      Uri.parse(api.fileUrl(widget.resource.id)),
      httpHeaders: <String, String>{
        if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
      },
    );

    try {
      await controller.initialize();
      controller.addListener(_onTick);
      await controller.play();
      if (!mounted) {
        await controller.dispose();
        return;
      }
      setState(() => _controller = controller);
    } catch (err) {
      await controller.dispose();
      if (!mounted) return;
      setState(() => _error = '视频无法播放：$err');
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
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70)),
        ),
      );
    }

    final VideoPlayerController? controller = _controller;
    if (controller == null) {
      return const Center(child: CircularProgressIndicator());
    }

    final VideoPlayerValue value = controller.value;
    final Duration duration = value.duration;
    final Duration position = value.position;
    final double aspectRatio = value.aspectRatio > 0 ? value.aspectRatio : 16 / 9;

    return Column(
      children: <Widget>[
        Expanded(
          child: Center(
            child: AspectRatio(
              aspectRatio: aspectRatio,
              child: GestureDetector(
                onTap: _togglePlay,
                child: Stack(
                  alignment: Alignment.center,
                  children: <Widget>[
                    VideoPlayer(controller),
                    if (!value.isPlaying)
                      const Icon(Icons.play_circle_outline, size: 64, color: Colors.white70),
                  ],
                ),
              ),
            ),
          ),
        ),
        _controls(value, duration, position),
      ],
    );
  }

  Widget _controls(VideoPlayerValue value, Duration duration, Duration position) {
    final double max = duration.inMilliseconds.toDouble();
    final double current = position.inMilliseconds.toDouble().clamp(0, max <= 0 ? 0 : max);

    return Container(
      color: Colors.black54,
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Slider(
            value: max <= 0 ? 0 : current,
            max: max <= 0 ? 1 : max,
            onChanged: max <= 0 ? null : _seekTo,
          ),
          Row(
            children: <Widget>[
              IconButton(
                icon: Icon(value.isPlaying ? Icons.pause : Icons.play_arrow, color: Colors.white),
                tooltip: value.isPlaying ? '暂停' : '播放',
                onPressed: _togglePlay,
              ),
              Text(
                '${_formatDuration(position)} / ${_formatDuration(duration)}',
                style: const TextStyle(color: Colors.white70, fontSize: 12),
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
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text('${value.playbackSpeed}x', style: const TextStyle(color: Colors.white70, fontSize: 12)),
                ),
              ),
              PopupMenuButton<double>(
                tooltip: '音量',
                initialValue: value.volume,
                onSelected: (double volume) => _controller?.setVolume(volume),
                itemBuilder: (BuildContext context) => <PopupMenuEntry<double>>[
                  for (final double volume in <double>[0, 0.25, 0.5, 0.75, 1])
                    PopupMenuItem<double>(
                      value: volume,
                      child: Text('${(volume * 100).round()}%'),
                    ),
                ],
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Icon(
                    value.volume == 0 ? Icons.volume_off : Icons.volume_up,
                    color: Colors.white70,
                    size: 20,
                  ),
                ),
              ),
              IconButton(
                icon: Icon(_fullscreen ? Icons.fullscreen_exit : Icons.fullscreen, color: Colors.white),
                tooltip: _fullscreen ? '退出全屏' : '全屏',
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
