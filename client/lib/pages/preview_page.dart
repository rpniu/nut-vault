import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../format/display.dart';
import '../models/resource.dart';
import '../services/api_service.dart';
import '../services/browser_providers.dart';
import '../services/providers.dart';
import '../widgets/preview/archive_preview.dart';
import '../widgets/preview/image_preview.dart';
import '../widgets/preview/pdf_preview.dart';
import '../widgets/preview/text_preview.dart';
import '../widgets/preview/video_preview.dart';

/// 预览页：在当前列表内左右切换，按类型分发到对应预览器（决策 62、63）。
class PreviewPage extends ConsumerStatefulWidget {
  const PreviewPage({super.key, required this.initial, this.siblings = const <Resource>[]});

  final Resource initial;

  /// 浏览页已加载的同目录文件，进入后会用完整列表替换。
  final List<Resource> siblings;

  @override
  ConsumerState<PreviewPage> createState() => _PreviewPageState();
}

class _PreviewPageState extends ConsumerState<PreviewPage> {
  late List<Resource> _items;
  late PageController _controller;
  late int _index;
  bool _chromeVisible = true;
  bool _fullscreen = false;

  @override
  void initState() {
    super.initState();

    final List<Resource> files = widget.siblings.where((Resource e) => e.isFile).toList();
    _items = files.isEmpty ? <Resource>[widget.initial] : files;
    _index = _items.indexWhere((Resource e) => e.id == widget.initial.id);
    if (_index < 0) {
      _items = <Resource>[widget.initial];
      _index = 0;
    }
    _controller = PageController(initialPage: _index);

    // 进入预览时拉取当前条件下的完整有序列表（决策 63）。
    Future<void>.microtask(_loadFullList);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _loadFullList() async {
    final SortOption sort = ref.read(sortProvider);
    try {
      final page = await ref.read(apiServiceProvider).listResources(
            path: widget.initial.parentPath,
            sort: sort.field,
            order: sort.order,
            limit: 200,
          );
      final List<Resource> files = page.items.where((Resource e) => e.isFile).toList();
      final int index = files.indexWhere((Resource e) => e.id == widget.initial.id);
      if (!mounted || index < 0) return;

      setState(() {
        _items = files;
        _index = index;
      });
      if (_controller.hasClients) {
        _controller.jumpToPage(index);
      }
    } on ApiException {
      // 拉取失败时保留浏览页已有的列表。
    }
  }

  void _toggleChrome() {
    setState(() => _chromeVisible = !_chromeVisible);
  }

  /// 视频全屏时隐藏顶栏，退出后恢复。
  void _onFullscreenChanged(bool fullscreen) {
    setState(() => _fullscreen = fullscreen);
  }

  @override
  Widget build(BuildContext context) {
    final bool isImage = _items.isNotEmpty && _items[_index].kind == 'image';

    return Scaffold(
      backgroundColor: isImage ? Colors.black : Theme.of(context).colorScheme.surface,
      appBar: _chromeVisible && !_fullscreen
          ? AppBar(
              backgroundColor: isImage ? Colors.black54 : null,
              foregroundColor: isImage ? Colors.white : null,
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(_items[_index].name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16)),
                  Text(
                    '${_index + 1} / ${_items.length}',
                    style: TextStyle(fontSize: 11, color: isImage ? Colors.white70 : Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
                ],
              ),
            )
          : null,
      body: PageView.builder(
        controller: _controller,
        itemCount: _items.length,
        onPageChanged: (int index) => setState(() => _index = index),
        itemBuilder: (BuildContext context, int index) {
          final Resource resource = _items[index];
          return _buildPreview(resource);
        },
      ),
    );
  }

  Widget _buildPreview(Resource resource) {
    if (resource.kind == 'image' && !resource.encrypted) {
      return ImagePreview(resource: resource, onTap: _toggleChrome);
    }
    if (resource.kind == 'text') {
      return TextPreview(resource: resource);
    }
    if (resource.kind == 'video') {
      return VideoPreview(resource: resource, onFullscreenChanged: _onFullscreenChanged);
    }
    if (resource.kind == 'pdf') {
      return PdfPreview(resource: resource);
    }
    if (resource.kind == 'archive') {
      return ArchivePreview(resource: resource);
    }
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(iconForKind(resource.kind), size: 56, color: Theme.of(context).colorScheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text(resource.name, textAlign: TextAlign.center),
            const SizedBox(height: 6),
            Text(
              '${kindLabel(resource.kind)} · ${formatBytes(resource.size)}',
              style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 12),
            ),
            const SizedBox(height: 16),
            Text(
              '该类型的预览将在后续接入',
              style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}
