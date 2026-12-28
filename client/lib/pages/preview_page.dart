import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/resource.dart';
import '../services/api_service.dart';
import '../services/browser_providers.dart';
import '../services/download_service.dart';
import '../services/local_saved_providers.dart';
import '../services/preview_providers.dart';
import '../services/preview_source.dart';
import '../services/providers.dart';
import '../widgets/glass_surface.dart';
import '../widgets/preview/archive_preview.dart';
import '../widgets/preview/audio_preview.dart';
import '../widgets/preview/fallback_preview.dart';
import '../widgets/preview/image_preview.dart';
import '../widgets/preview/markdown_preview.dart';
import '../widgets/preview/pdf_preview.dart';
import '../widgets/preview/preview_states.dart';
import '../widgets/preview/text_preview.dart';
import '../widgets/preview/video_preview.dart';
import '../widgets/tip_popup.dart';

/// 预览页：在当前列表内左右切换，顶部采用悬浮 Liquid Glass 控制栏（决策 62、63）。
///
/// 云端与本地资源共用这一套预览界面：页面只通过 [PreviewSourceFactory] 把资源
/// 解析成 [PreviewSource]，各预览组件不直接访问接口或本地文件系统。
class PreviewPage extends ConsumerStatefulWidget {
  const PreviewPage({
    super.key,
    required this.initial,
    this.siblings = const <Resource>[],
    this.sourceFactory,
  });

  final Resource initial;

  /// 浏览页已加载的同目录文件，进入后会用完整列表替换。
  final List<Resource> siblings;

  /// 测试用：替换预览来源的解析方式（默认按当前浏览数据源自动选择云端/本地）。
  final PreviewSourceFactory? sourceFactory;

  @override
  ConsumerState<PreviewPage> createState() => _PreviewPageState();
}

class _PreviewPageState extends ConsumerState<PreviewPage> {
  late List<Resource> _items;
  late PageController _controller;
  late int _index;
  late final PreviewSourceFactory _factory;
  final Map<String, Future<PreviewSource>> _sources = <String, Future<PreviewSource>>{};
  final ValueNotifier<int> _exitFullscreenTick = ValueNotifier<int>(0);
  bool _chromeVisible = true;
  bool _fullscreen = false;
  bool _downloading = false;
  double _downloadProgress = 0;

  @override
  void initState() {
    super.initState();

    _factory = widget.sourceFactory ?? ref.read(previewSourceFactoryProvider);
    final List<Resource> files = widget.siblings.where((Resource e) => e.isFile).toList();
    _items = files.isEmpty ? <Resource>[widget.initial] : files;
    _index = _items.indexWhere((Resource e) => e.id == widget.initial.id);
    if (_index < 0) {
      _items = <Resource>[widget.initial];
      _index = 0;
    }
    _controller = PageController(initialPage: _index);

    // 进入预览时拉取当前条件下的完整有序列表（决策 63）。本地列表由浏览页直接传入，无需拉取。
    if (_factory.loadsRemoteList) {
      Future<void>.microtask(_loadFullList);
    }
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
      final String currentId =
          (_items.isNotEmpty && _index >= 0 && _index < _items.length) ? _items[_index].id : widget.initial.id;
      final int index = files.indexWhere((Resource e) => e.id == currentId);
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

  /// 按资源缓存来源解析结果；失败时移除缓存以便重试，且动态读取最新 factory 避免持有过期 token。
  Future<PreviewSource> _sourceFor(Resource resource) {
    return _sources.putIfAbsent(resource.id, () {
      final PreviewSourceFactory factory =
          widget.sourceFactory ?? ref.read(previewSourceFactoryProvider);
      return factory.resolve(resource).catchError((Object err, StackTrace st) {
        _sources.remove(resource.id);
        throw err;
      });
    });
  }

  void _toggleChrome() {
    setState(() => _chromeVisible = !_chromeVisible);
  }

  /// 视频全屏时隐藏顶栏，退出后恢复。
  void _onFullscreenChanged(bool fullscreen) {
    setState(() => _fullscreen = fullscreen);
  }

  /// 下载当前文件（仅云端资源；本地资源已在本地，不显示下载入口）。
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
    if (!mounted) return;
    showTipPopup(context, message);
  }

  void _onVideoControlsVisibilityChanged(bool visible) {
    if (!mounted || _fullscreen) return;
    if (_chromeVisible != visible) {
      setState(() => _chromeVisible = visible);
    }
  }

  @override
  Widget build(BuildContext context) {
    final String? kind = _items.isNotEmpty ? _items[_index].kind : null;
    final bool isImage = kind == 'image';
    final bool isDarkMedia = isImage || kind == 'video';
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
      backgroundColor: isDarkMedia ? Colors.black : scheme.surface,
      extendBodyBehindAppBar: isDarkMedia,
      appBar: showBar
          ? PreferredSize(
              preferredSize: const Size.fromHeight(kToolbarHeight + 8),
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
                  child: GlassSurface(
                    darkOverlay: isDarkMedia,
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
                              color: isDarkMedia ? Colors.white : scheme.onSurface,
                            ),
                            tooltip: '返回',
                            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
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
                                    color: isDarkMedia ? Colors.white : scheme.onSurface,
                                  ),
                                ),
                                Text(
                                  '${_index + 1} / ${_items.length}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: isDarkMedia ? Colors.white70 : scheme.onSurfaceVariant,
                                    fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (!_factory.isLocal)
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
                                      isDarkMedia ? Colors.white : scheme.primary,
                                    ),
                                  ),
                                ),
                              )
                            else
                              IconButton(
                                icon: Icon(
                                  Icons.download_rounded,
                                  size: 20,
                                  color: isDarkMedia ? Colors.white : scheme.onSurface,
                                ),
                                tooltip: '下载',
                                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                                onPressed: _downloadPressed,
                              ),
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
        onPageChanged: (int index) => setState(() {
          _index = index;
          _chromeVisible = true;
        }),
        itemBuilder: (BuildContext context, int index) {
          final Resource resource = _items[index];
          return _buildPreview(resource);
        },
      ),
      ),
    );
  }

  Widget _buildPreview(Resource resource) {
    return FutureBuilder<PreviewSource>(
      future: _sourceFor(resource),
      builder: (BuildContext context, AsyncSnapshot<PreviewSource> snapshot) {
        if (snapshot.hasError) {
          final ColorScheme scheme = Theme.of(context).colorScheme;
          return PreviewStatusCard(
            message: previewErrorMessage(snapshot.error!),
            icon: Icons.folder_off_outlined,
            color: scheme.error,
            actionLabel: '重试',
            actionIcon: Icons.refresh_rounded,
            onAction: () => setState(() => _sources.remove(resource.id)),
          );
        }
        final PreviewSource? source = snapshot.data;
        if (source == null) {
          return const PreviewLoading(label: '正在准备预览…');
        }
        return _buildContent(resource, source);
      },
    );
  }

  Widget _buildContent(Resource resource, PreviewSource source) {
    if (resource.kind == 'image') {
      if (resource.encrypted) {
        return PreviewFallback(
          source: source,
          resource: resource,
          reason: '加密图片暂不支持应用内预览，可用系统应用打开',
        );
      }
      return ImagePreview(source: source, onTap: _toggleChrome);
    }
    if (resource.kind == 'text') {
      if (_isMarkdown(resource.name)) {
        return MarkdownPreview(source: source, size: resource.size);
      }
      return TextPreview(source: source, fileName: resource.name, size: resource.size);
    }
    if (resource.kind == 'video') {
      return VideoPreview(
        resource: resource,
        source: source,
        onFullscreenChanged: _onFullscreenChanged,
        onControlsVisibilityChanged: _onVideoControlsVisibilityChanged,
        exitFullscreenSignal: _exitFullscreenTick,
      );
    }
    if (resource.kind == 'audio') {
      return AudioPreview(resource: resource, source: source);
    }
    if (resource.kind == 'pdf') {
      return PdfPreview(source: source);
    }
    if (resource.kind == 'archive' && source is CloudPreviewSource) {
      return ArchivePreview(resource: resource);
    }
    return PreviewFallback(
      source: source,
      resource: resource,
      reason: source.isLocal
          ? '该类型暂不支持应用内预览，可用系统应用打开'
          : '该类型暂不支持应用内预览，下载后可用系统应用打开',
    );
  }

  /// Markdown 文件在服务端同样归类为文本，这里按扩展名交给 Markdown 排版视图。
  bool _isMarkdown(String name) {
    final String lower = name.toLowerCase();
    return lower.endsWith('.md') || lower.endsWith('.markdown') || lower.endsWith('.mdx');
  }
}
