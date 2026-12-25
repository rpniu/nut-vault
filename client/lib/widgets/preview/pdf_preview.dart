import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdfx/pdfx.dart';

import '../../models/resource.dart';
import '../../services/providers.dart';
import '../glass_surface.dart';

/// PDF 预览：应用内渲染、双指缩放与底部悬浮毛玻璃页码胶囊（决策 65）。
class PdfPreview extends ConsumerStatefulWidget {
  const PdfPreview({super.key, required this.resource});

  final Resource resource;

  @override
  ConsumerState<PdfPreview> createState() => _PdfPreviewState();
}

class _PdfPreviewState extends ConsumerState<PdfPreview> {
  PdfControllerPinch? _controller;
  String? _error;
  int _page = 1;
  int _pageCount = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final Uint8List bytes = await ref.read(apiServiceProvider).fetchBytes(widget.resource.id);
      final PdfDocument document = await PdfDocument.openData(bytes);
      if (!mounted) {
        await document.close();
        return;
      }
      setState(() {
        _controller = PdfControllerPinch(document: Future<PdfDocument>.value(document));
        _pageCount = document.pagesCount;
      });
    } catch (err) {
      if (!mounted) return;
      setState(() => _error = 'PDF 无法打开：$err');
    }
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(_error!, textAlign: TextAlign.center, style: TextStyle(color: scheme.error)),
        ),
      );
    }

    final PdfControllerPinch? controller = _controller;
    if (controller == null) {
      return const Center(child: CircularProgressIndicator());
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
                        constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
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
                        constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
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
