import 'package:material_ui/material_ui.dart';
import 'package:pdfx/pdfx.dart';

import '../../services/preview_source.dart';
import '../glass_surface.dart';
import 'preview_states.dart';

/// PDF 预览：应用内渲染、双指缩放与底部悬浮毛玻璃页码胶囊（决策 65）。
///
/// 文档统一由 [PreviewSource.openPdf] 打开：云端取字节流，本地直接读本地文件。
class PdfPreview extends StatefulWidget {
  const PdfPreview({super.key, required this.source});

  final PreviewSource source;

  @override
  State<PdfPreview> createState() => _PdfPreviewState();
}

class _PdfPreviewState extends State<PdfPreview> {
  PdfControllerPinch? _controller;
  String? _error;
  int _page = 1;
  int _pageCount = 0;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant PdfPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.source, widget.source)) {
      _reload();
    }
  }

  @override
  void dispose() {
    _loadGeneration++;
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final int generation = ++_loadGeneration;
    try {
      final PdfDocument document = await widget.source.openPdf();
      if (!mounted || generation != _loadGeneration) {
        await document.close();
        return;
      }
      setState(() {
        _controller = PdfControllerPinch(document: Future<PdfDocument>.value(document));
        _pageCount = document.pagesCount;
      });
    } catch (err) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() => _error = 'PDF 无法打开：${previewErrorMessage(err)}');
    }
  }

  void _reload() {
    final PdfControllerPinch? old = _controller;
    setState(() {
      _error = null;
      _controller = null;
      _page = 1;
      _pageCount = 0;
    });
    old?.dispose();
    _load();
  }

  void _retry() => _reload();

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    if (_error != null) {
      return PreviewStatusCard(
        message: _error!,
        color: scheme.error,
        actionLabel: '重试',
        onAction: _retry,
      );
    }

    final PdfControllerPinch? controller = _controller;
    if (controller == null) {
      return const PreviewLoading();
    }

    return Stack(
      children: <Widget>[
        Positioned.fill(
          child: PdfViewPinch(
            controller: controller,
            onPageChanged: (int page) => setState(() => _page = page),
          ),
        ),
        Positioned(
          left: 16,
          right: 16,
          bottom: 16,
          child: SafeArea(
            top: false,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: GlassSurface(
                  borderRadius: BorderRadius.circular(999),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  child: Row(
                    children: <Widget>[
                      IconButton(
                        icon: const Icon(Icons.chevron_left_rounded),
                        tooltip: '上一页',
                        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                        onPressed: _page > 1 ? () => controller.jumpToPage(_page - 1) : null,
                      ),
                      Expanded(
                        child: Slider(
                          value: _page.toDouble().clamp(1, _pageCount <= 0 ? 1 : _pageCount.toDouble()),
                          min: 1,
                          max: _pageCount <= 0 ? 1 : _pageCount.toDouble(),
                          divisions: _pageCount > 1 ? _pageCount - 1 : null,
                          label: '第 $_page 页',
                          onChanged: _pageCount > 1
                              ? (double value) => controller.jumpToPage(value.round())
                              : null,
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.chevron_right_rounded),
                        tooltip: '下一页',
                        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                        onPressed: _page < _pageCount ? () => controller.jumpToPage(_page + 1) : null,
                      ),
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: Text(
                          '$_page / $_pageCount',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurfaceVariant,
                            fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
