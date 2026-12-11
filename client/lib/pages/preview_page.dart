import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../format/display.dart';
import '../models/resource.dart';
import '../services/api_service.dart';
import '../services/browser_providers.dart';
import '../services/download_service.dart';
import '../services/local_directory.dart';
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
  bool _downloading = false;
  double _downloadProgress = 0;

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

  /// 下载当前文件。
  ///
  /// 移动端先问位置：写系统下载目录，或用系统文件选择器指定任意目录。
  /// 桌面直接弹保存框，Web 交给浏览器（决策 59）。
  Future<void> _downloadPressed() async {
    if (_downloading) return;

    final DownloadService service = DownloadService(ref.read(apiServiceProvider));
    DownloadTarget target = DownloadTarget.defaultLocation;

    if (service.offersLocationChoice) {
      final DownloadTarget? choice = await _askTarget();
      if (choice == null || !mounted) return;
      target = choice;
    }

    await _download(target);
  }

  /// 移动端的保存位置选择。
  Future<DownloadTarget?> _askTarget() {
    final bool android = defaultTargetPlatform == TargetPlatform.android;

    return showModalBottomSheet<DownloadTarget>(
      context: context,
      showDragHandle: true,
      builder: (BuildContext context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      _items[_index].name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                  ),
                ],
              ),
            ),
            ListTile(
              leading: const Icon(Icons.download_outlined),
              title: Text(android ? '保存到下载目录' : '保存到「文件」'),
              subtitle: Text(android ? '系统「下载」目录' : '应用文档目录，可在文件 App 中查看'),
              onTap: () => Navigator.of(context).pop(DownloadTarget.defaultLocation),
            ),
            ListTile(
              leading: const Icon(Icons.drive_file_move_outline),
              title: const Text('选择其他位置'),
              subtitle: const Text('用系统文件选择器指定目录'),
              onTap: () => Navigator.of(context).pop(DownloadTarget.chooseLocation),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  /// 保存到用户指定的本地目录：桌面按路径写入，Android 写入授权的目录树。
  ///
  /// 与 [DownloadService] 的系统落位并列，给用户一个固定目录的选择（同名文件自动改名）。
  Future<void> _downloadToDirectory() async {
    if (_downloading) return;

    final DownloadDirectory? target;
    try {
      target = await pickDownloadDirectory();
    } on UnsupportedError catch (err) {
      _notify('$err');
      return;
    }
    if (target == null || !mounted) return;

    final Resource resource = _items[_index];
    final ApiService api = ref.read(apiServiceProvider);
    setState(() {
      _downloading = true;
      _downloadProgress = 0;
    });

    try {
      final String location = await target.saveFile(
        dio: api.dio,
        url: api.fileUrl(resource.id),
        fileName: resource.name,
        relativeDir: '',
        mime: mimeOf(resource.name),
        onProgress: (int received, int total) {
          if (!mounted || total <= 0) return;
          setState(() => _downloadProgress = received / total);
        },
      );
      if (mounted) _notify('已保存到 $location');
    } on ApiException catch (err) {
      if (mounted) _notify(err.message);
    } catch (err) {
      if (mounted) _notify('下载失败：$err');
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  Future<void> _download(DownloadTarget target) async {
    final Resource resource = _items[_index];
    setState(() {
      _downloading = true;
      _downloadProgress = 0;
    });

    try {
      final DownloadResult result = await DownloadService(ref.read(apiServiceProvider)).save(
        resource,
        target: target,
        onProgress: (int received, int total) {
          if (!mounted || total <= 0) return;
          setState(() => _downloadProgress = received / total);
        },
      );
      if (!mounted) return;
      _notify(result.browserDownload ? '已交给浏览器下载' : '已保存到 ${result.path}');
    } on DownloadCanceledException {
      // 用户取消保存，不需要提示。
    } on ApiException catch (err) {
      if (mounted) _notify(err.message);
    } catch (err) {
      if (mounted) _notify('下载失败：$err');
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  void _notify(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 4)),
    );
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
              actions: <Widget>[
                if (_downloading)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Center(
                      child: SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          value: _downloadProgress == 0 ? null : _downloadProgress,
                          valueColor: AlwaysStoppedAnimation<Color>(
                            isImage ? Colors.white : Theme.of(context).colorScheme.primary,
                          ),
                        ),
                      ),
                    ),
                  )
                else ...<Widget>[
                  if (supportsDirectoryTransfer)
                    IconButton(
                      icon: const Icon(Icons.folder_open_outlined),
                      tooltip: '保存到指定目录',
                      onPressed: _downloadToDirectory,
                    ),
                  IconButton(
                    icon: const Icon(Icons.download_outlined),
                    tooltip: '下载',
                    onPressed: _downloadPressed,
                  ),
                ],
              ],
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
