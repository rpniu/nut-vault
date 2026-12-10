import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdfx/pdfx.dart';

import '../../models/resource.dart';
import '../../services/providers.dart';

/// PDF 预览：应用内渲染、双指缩放、翻页与页码跳转（决策 65）。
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
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(_error!, textAlign: TextAlign.center),
        ),
      );
    }

    final PdfControllerPinch? controller = _controller;
    if (controller == null) {
      return const Center(child: CircularProgressIndicator());
    }

    return Column(
      children: <Widget>[
        Expanded(
          child: PdfViewPinch(
            controller: controller,
            onPageChanged: (int page) => setState(() => _page = page),
          ),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surface,
            border: Border(top: BorderSide(color: Theme.of(context).colorScheme.outlineVariant)),
          ),
          child: Row(
            children: <Widget>[
              IconButton(
                icon: const Icon(Icons.chevron_left),
                tooltip: '上一页',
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
                icon: const Icon(Icons.chevron_right),
                tooltip: '下一页',
                onPressed: _page < _pageCount ? () => controller.jumpToPage(_page + 1) : null,
              ),
              Text('$_page / $_pageCount', style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant)),
            ],
          ),
        ),
      ],
    );
  }
}
