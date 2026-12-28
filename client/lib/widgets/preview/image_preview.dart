import 'package:material_ui/material_ui.dart';
import 'package:photo_view/photo_view.dart';

import '../../services/preview_source.dart';

/// 图片预览：双指或滚轮缩放、拖动平移、单击切换工具栏（决策 62）。
///
/// 未放大时不接管平移手势，让外层 PageView 能左右切换；放大后才启用拖动。
/// 图片源统一来自 [PreviewSource]：云端为带鉴权头的网络图，本地为本地文件图。
class ImagePreview extends StatefulWidget {
  const ImagePreview({
    super.key,
    required this.source,
    required this.onTap,
  });

  final PreviewSource source;
  final VoidCallback onTap;

  @override
  State<ImagePreview> createState() => _ImagePreviewState();
}

class _ImagePreviewState extends State<ImagePreview> {
  late Future<ImageProvider> _provider;

  @override
  void initState() {
    super.initState();
    _provider = widget.source.imageProvider();
  }

  @override
  void didUpdateWidget(covariant ImagePreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.source, widget.source)) {
      _provider = widget.source.imageProvider();
    }
  }

  void _retry() {
    setState(() => _provider = widget.source.imageProvider());
  }

  Widget _loading() {
    return const Center(child: CircularProgressIndicator());
  }

  Widget _failed(String message) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(message, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70)),
            const SizedBox(height: 12),
            TextButton(onPressed: _retry, child: const Text('重试')),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: widget.onTap,
      child: FutureBuilder<ImageProvider>(
        future: _provider,
        builder: (BuildContext context, AsyncSnapshot<ImageProvider> snapshot) {
          if (snapshot.hasError) {
            return _failed('图片加载失败：${previewErrorMessage(snapshot.error!)}');
          }
          final ImageProvider? provider = snapshot.data;
          if (provider == null) return _loading();
          return PhotoViewGestureDetectorScope(
            // 告诉 photo_view 外层是横向 PageView，未放大时把手势让给翻页。
            axis: Axis.horizontal,
            child: PhotoView(
              imageProvider: provider,
              backgroundDecoration: const BoxDecoration(color: Colors.black),
              minScale: PhotoViewComputedScale.contained,
              maxScale: PhotoViewComputedScale.covered * 3,
              loadingBuilder: (BuildContext context, ImageChunkEvent? progress) => _loading(),
              errorBuilder: (BuildContext context, Object error, StackTrace? stack) =>
                  _failed('图片加载失败'),
            ),
          );
        },
      ),
    );
  }
}
