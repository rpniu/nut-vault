import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/theme.dart';
import '../format/display.dart';
import '../services/local_saved_providers.dart';
import '../services/local_saved_service.dart';
import '../widgets/glass_surface.dart';

/// 本地已保存资源管理页：展示应用私有目录中的文件，支持多选、批量另存为/导出与删除。
class LocalSavedPage extends ConsumerStatefulWidget {
  const LocalSavedPage({super.key});

  @override
  ConsumerState<LocalSavedPage> createState() => _LocalSavedPageState();
}

class _LocalSavedPageState extends ConsumerState<LocalSavedPage> {
  final Set<String> _selectedIds = <String>{};
  bool _busy = false;

  void _toggleItem(String id) {
    setState(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
      } else {
        _selectedIds.add(id);
      }
    });
  }

  void _toggleAll(List<SavedResource> items) {
    setState(() {
      if (_selectedIds.length == items.length && items.isNotEmpty) {
        _selectedIds.clear();
      } else {
        _selectedIds
          ..clear()
          ..addAll(items.map((SavedResource e) => e.id));
      }
    });
  }

  Future<void> _exportOne(SavedResource item) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final String? destination = await ref.read(localSavedServiceProvider).exportOne(item);
      if (!mounted) return;
      if (destination != null) {
        _notify('已另存为到 $destination');
      }
    } on Object catch (err) {
      if (mounted) _notify('导出失败：$err');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exportSelected(List<SavedResource> items) async {
    if (_busy) return;
    final List<SavedResource> targets =
        items.where((SavedResource e) => _selectedIds.contains(e.id)).toList();
    if (targets.isEmpty) return;

    setState(() => _busy = true);
    try {
      final BatchExportResult result =
          await ref.read(localSavedServiceProvider).exportBatch(targets);
      if (!mounted) return;
      if (result.canceled) return;
      if (result.failed.isNotEmpty) {
        _notify('已导出 ${result.exported}/${result.total} 个，失败：${result.failed.join('、')}');
      } else {
        _notify('已导出 ${result.exported} 个资源到 ${result.destination ?? '所选目录'}');
      }
      setState(() => _selectedIds.clear());
    } on Object catch (err) {
      if (mounted) _notify('批量导出失败：$err');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteSelected() async {
    if (_busy || _selectedIds.isEmpty) return;
    final int count = _selectedIds.length;
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('删除本地副本'),
        content: Text('确定删除选中的 $count 个本地已保存资源？这不会影响服务端原文件。'),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() => _busy = true);
    try {
      await ref.read(localSavedProvider.notifier).deleteIds(_selectedIds.toList());
      if (!mounted) return;
      setState(() => _selectedIds.clear());
      _notify('已删除 $count 个本地副本');
    } on Object catch (err) {
      if (mounted) _notify('删除失败：$err');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteOne(SavedResource item) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await ref.read(localSavedProvider.notifier).deleteIds(<String>[item.id]);
      if (!mounted) return;
      setState(() => _selectedIds.remove(item.id));
      _notify('已删除 ${item.name}');
    } on Object catch (err) {
      if (mounted) _notify('删除失败：$err');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _notify(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 4)),
    );
  }

  IconData _iconForKind(String kind) {
    return switch (kind) {
      'image' => Icons.image_rounded,
      'video' => Icons.movie_rounded,
      'text' => Icons.description_rounded,
      'pdf' => Icons.picture_as_pdf_rounded,
      'archive' => Icons.folder_zip_rounded,
      _ => Icons.insert_drive_file_rounded,
    };
  }

  Color _colorForKind(BuildContext context, String kind) {
    final VaultColors vault = context.vaultColors;
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return switch (kind) {
      'image' => vault.success,
      'video' => vault.videoTint,
      'text' => vault.textTint,
      'pdf' => scheme.error,
      'archive' => vault.archiveTint,
      _ => scheme.primary,
    };
  }

  @override
  Widget build(BuildContext context) {
    final AsyncValue<List<SavedResource>> async = ref.watch(localSavedProvider);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final List<SavedResource> items = async.value ?? const <SavedResource>[];
    final int totalBytes = items.fold<int>(0, (int sum, SavedResource e) => sum + e.size);
    final bool allSelected = items.isNotEmpty && _selectedIds.length == items.length;

    return PopScope(
      canPop: _selectedIds.isEmpty,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (didPop) return;
        if (_selectedIds.isNotEmpty) {
          setState(() => _selectedIds.clear());
        }
      },
      child: Scaffold(
      extendBodyBehindAppBar: true,
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(kToolbarHeight),
        child: GlassSurface(
          border: Border(bottom: BorderSide(color: scheme.outlineVariant, width: 0.8)),
          child: AppBar(
            title: const Text('本地已保存'),
            actions: <Widget>[
              if (items.isNotEmpty)
                TextButton(
                  onPressed: _busy ? null : () => _toggleAll(items),
                  child: Text(allSelected ? '取消全选' : '全选'),
                ),
              IconButton(
                tooltip: '刷新',
                icon: const Icon(Icons.refresh_rounded),
                onPressed: _busy ? null : () => ref.read(localSavedProvider.notifier).refresh(),
              ),
            ],
          ),
        ),
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: async.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (Object err, StackTrace _) => Center(
              child: Text('读取本地已保存失败：$err', style: TextStyle(color: scheme.error)),
            ),
            data: (List<SavedResource> data) {
              if (data.isEmpty) {
                return ListView(
                  padding: EdgeInsets.fromLTRB(
                    24,
                    MediaQuery.paddingOf(context).top + kToolbarHeight + 80,
                    24,
                    32,
                  ),
                  children: <Widget>[
                    Center(
                      child: SquircleIconBadge(
                        icon: Icons.lock_outline_rounded,
                        color: scheme.primary,
                        size: 64,
                        iconSize: 30,
                      ),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      '暂无本地已保存资源',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '保存或下载的文件会存放在应用私有目录，不会出现在公共相册或下载目录中。',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant, height: 1.45),
                    ),
                  ],
                );
              }

              return ListView(
                padding: EdgeInsets.fromLTRB(
                  16,
                  MediaQuery.paddingOf(context).top + kToolbarHeight + 12,
                  16,
                  _selectedIds.isNotEmpty ? 96 : 32,
                ),
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(6, 0, 6, 10),
                    child: Text(
                      '共 ${data.length} 个资源 · ${formatBytes(totalBytes)} · 仅应用私有目录可见',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: scheme.onSurfaceVariant,
                        fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  Card(
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: <Widget>[
                        for (int i = 0; i < data.length; i++) ...<Widget>[
                          if (i > 0)
                            Divider(height: 0.8, thickness: 0.8, indent: 60, color: scheme.outlineVariant),
                          _savedTile(data[i]),
                        ],
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
      bottomNavigationBar: _selectedIds.isEmpty
          ? null
          : SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: GlassSurface(
                    border: Border.all(color: scheme.outlineVariant, width: 0.8),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    child: Row(
                      children: <Widget>[
                        Text(
                          '已选 ${_selectedIds.length} 项',
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                          ),
                        ),
                        const Spacer(),
                        TextButton.icon(
                          onPressed: _busy ? null : _deleteSelected,
                          icon: Icon(Icons.delete_outline_rounded, size: 18, color: scheme.error),
                          label: Text('删除', style: TextStyle(color: scheme.error)),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.icon(
                          onPressed: _busy ? null : () => _exportSelected(items),
                          icon: const Icon(Icons.ios_share_rounded, size: 17),
                          label: const Text('批量导出'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
      ),
    );
  }

  Widget _savedTile(SavedResource item) {
    final bool selected = _selectedIds.contains(item.id);
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final String time = formatTime(item.savedAt);
    return ListTile(
      leading: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Checkbox(
            value: selected,
            onChanged: _busy ? null : (_) => _toggleItem(item.id),
          ),
          SquircleIconBadge(
            icon: _iconForKind(item.kind),
            color: _colorForKind(context, item.kind),
            size: 32,
            iconSize: 17,
          ),
        ],
      ),
      title: Text(
        item.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
      ),
      subtitle: Text(
        '${formatBytes(item.size)} · $time',
        style: TextStyle(
          fontSize: 12,
          color: scheme.onSurfaceVariant,
          fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
        ),
      ),
      trailing: PopupMenuButton<String>(
        tooltip: '操作',
        icon: const Icon(Icons.more_horiz_rounded, size: 20),
        onSelected: (String value) {
          if (value == 'export') {
            _exportOne(item);
          } else if (value == 'delete') {
            _deleteOne(item);
          }
        },
        itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
          const PopupMenuItem<String>(
            value: 'export',
            child: Text('另存为 / 导出'),
          ),
          PopupMenuItem<String>(
            value: 'delete',
            child: Text('删除本地副本', style: TextStyle(color: scheme.error)),
          ),
        ],
      ),
      onTap: () => _toggleItem(item.id),
    );
  }
}
