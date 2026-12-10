import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:photo_view/photo_view.dart';

import '../../models/resource.dart';
import '../../services/api_service.dart';
import '../../services/providers.dart';

/// 图片预览：双指或滚轮缩放、拖动平移、单击切换工具栏（决策 62）。
///
/// 未放大时不接管平移手势，让外层 PageView 能左右切换；放大后才启用拖动。
class ImagePreview extends ConsumerStatefulWidget {
  const ImagePreview({
    super.key,
    required this.resource,
    required this.onTap,
  });

  final Resource resource;
  final VoidCallback onTap;

  @override
  ConsumerState<ImagePreview> createState() => _ImagePreviewState();
}

class _ImagePreviewState extends ConsumerState<ImagePreview> {
  final TransformationController _transform = TransformationController();
  bool _zoomed = false;

  @override
  void initState() {
    super.initState();
    _transform.addListener(_onTransform);
  }

  @override
  void dispose() {
    _transform.removeListener(_onTransform);
    _transform.dispose();
    super.dispose();
  }

  /// 缩放超过 1 倍时启用平移，否则把水平拖动让给 PageView。
  void _onTransform() {
    final bool zoomed = _transform.value.getMaxScaleOnAxis() > 1.01;
    if (zoomed != _zoomed && mounted) {
      setState(() => _zoomed = zoomed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ApiService api = ref.read(apiServiceProvider);
    final String? token = ref.read(prefsProvider).accessToken;
    final Map<String, String> headers = <String, String>{
      if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
    };

    return GestureDetector(
      onTap: widget.onTap,
      child: PhotoViewGestureDetectorScope(
        // 告诉 photo_view 外层是横向 PageView，未放大时把手势让给翻页。
        axis: Axis.horizontal,
        child: PhotoView(
          imageProvider: NetworkImage(api.fileUrl(widget.resource.id), headers: headers),
          backgroundDecoration: const BoxDecoration(color: Colors.black),
          minScale: PhotoViewComputedScale.contained,
          maxScale: PhotoViewComputedScale.covered * 3,
          loadingBuilder: (BuildContext context, ImageChunkEvent? progress) {
            return const Center(child: CircularProgressIndicator());
          },
          errorBuilder: (BuildContext context, Object error, StackTrace? stack) {
            return const Center(
              child: Text('图片加载失败', style: TextStyle(color: Colors.white70)),
            );
          },
        ),
      ),
    );
  }
}
