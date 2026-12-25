import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/theme.dart';
import '../format/display.dart';
import '../models/resource.dart';
import '../services/api_service.dart';
import '../services/browser_providers.dart';
import '../services/download_service.dart';
import '../services/local_directory.dart';
import '../services/local_saved_providers.dart';
import '../services/providers.dart';
import '../widgets/glass_surface.dart';
import '../widgets/preview/archive_preview.dart';
import '../widgets/preview/audio_preview.dart';
import '../widgets/preview/image_preview.dart';
import '../widgets/preview/pdf_preview.dart';
import '../widgets/preview/text_preview.dart';
import '../widgets/preview/video_preview.dart';

/// 预览页：在当前列表内左右切换，顶部采用悬浮 Liquid Glass 控制栏（决策 62、63）。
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
  final ValueNotifier<int> _exitFullscreenTick = ValueNotifier<int>(0);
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
    _exitFullscreenTick.dispose();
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
              leading: const Icon(Icons.lock_outline_rounded),
              title: const Text('保存到本地已保存'),
              subtitle: const Text('默认存放在应用私有目录，不公开，可在设置中批量导出'),
              onTap: () => Navigator.of(context).pop(DownloadTarget.defaultLocation),
            ),
            ListTile(
              leading: const Icon(Icons.drive_file_move_outline),
              title: const Text('另存为到其他位置'),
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
      if (result.savedPrivate) {
        ref.invalidate(localSavedProvider);
      }
      if (!mounted) return;
      _notify(
        result.browserDownload
            ? '已交给浏览器下载'
            : result.savedPrivate
                ? '已保存到「本地已保存」（应用私有目录）'
                : '已保存到 ${result.path}',
      );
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
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool showBar = _chromeVisible && !_fullscreen;

    return PopScope(
      canPop: !_fullscreen,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (didPop) return;
        if (_fullscreen) {
          _exitFullscreenTick.value++;
        }
      },
      child: Scaffold(
      backgroundColor: isImage ? Colors.black : scheme.surface,
      extendBodyBehindAppBar: isImage,
      appBar: showBar
          ? PreferredSize(
              preferredSize: const Size.fromHeight(kToolbarHeight + 8),
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
                  child: GlassSurface(
                    darkOverlay: isImage,
                    borderRadius: BorderRadius.circular(16),
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: SizedBox(
                      height: 46,
                      child: Row(
                        children: <Widget>[
                          IconButton(
                            icon: Icon(
                              Icons.arrow_back_ios_new_rounded,
                              size: 18,
                              color: isImage ? Colors.white : scheme.onSurface,
                            ),
                            tooltip: '返回',
                            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                            onPressed: () => Navigator.of(context).maybePop(),
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: <Widget>[
                                Text(
                                  _items[_index].name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w600,
                                    letterSpacing: -0.1,
                                    color: isImage ? Colors.white : scheme.onSurface,
                                  ),
                                ),
                                Text(
                                  '${_index + 1} / ${_items.length}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: isImage ? Colors.white70 : scheme.onSurfaceVariant,
                                    fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (_downloading)
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 12),
                              child: SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  value: _downloadProgress == 0 ? null : _downloadProgress,
                                  valueColor: AlwaysStoppedAnimation<Color>(
                                    isImage ? Colors.white : scheme.primary,
                                  ),
                                ),
                              ),
                            )
                          else ...<Widget>[
                            if (supportsDirectoryTransfer)
                              IconButton(
                                icon: Icon(
                                  Icons.folder_open_outlined,
                                  size: 20,
                                  color: isImage ? Colors.white : scheme.onSurface,
                                ),
                                tooltip: '保存到指定目录',
                                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                                onPressed: _downloadToDirectory,
                              ),
                            IconButton(
                              icon: Icon(
                                Icons.download_rounded,
                                size: 20,
                                color: isImage ? Colors.white : scheme.onSurface,
                              ),
                              tooltip: '下载',
                              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                              onPressed: _downloadPressed,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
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
      return VideoPreview(
        resource: resource,
        onFullscreenChanged: _onFullscreenChanged,
        exitFullscreenSignal: _exitFullscreenTick,
      );
    }
    if (resource.kind == 'audio') {
      return AudioPreview(resource: resource);
    }
    if (resource.kind == 'pdf') {
      return PdfPreview(resource: resource);
    }
    if (resource.kind == 'archive') {
      return ArchivePreview(resource: resource);
    }
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final VaultColors vault = context.vaultColors;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 360),
          padding: const EdgeInsets.all(28),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: scheme.outlineVariant, width: 0.8),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              SquircleIconBadge(
                icon: iconForKind(resource.kind),
                color: vault.colorForKind(resource.kind),
                size: 64,
                iconSize: 32,
              ),
              const SizedBox(height: 14),
              Text(
                resource.name,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              Text(
                '${kindLabel(resource.kind)} · ${formatBytes(resource.size)}',
                style: TextStyle(
                  color: scheme.onSurfaceVariant,
                  fontSize: 12.5,
                  fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(height: 14),
              Text(
                '该类型的预览将在后续接入',
                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12.5),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
