import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/theme.dart';
import '../../format/display.dart';
import '../../models/resource.dart';
import '../../services/preview_source.dart';
import '../../services/system_open.dart';
import '../glass_surface.dart';

/// 用系统应用打开时的回调签名，测试可替换。
typedef SystemOpenHandler = Future<void> Function(String path, String? mime);

/// 暂不支持应用内预览时的兑底卡片：说明原因，并提供「用系统应用打开」。
///
/// 云端资源会先经 [PreviewSource.materialize] 取到临时文件再交给系统应用，
/// 本地资源直接把本地路径交给系统应用，两边走同一套逻辑。
class PreviewFallback extends ConsumerStatefulWidget {
  const PreviewFallback({
    super.key,
    required this.source,
    required this.resource,
    required this.reason,
    this.openHandler,
    this.onScheduleTempCleanup,
  });

  final PreviewSource source;
  final Resource resource;
  final String reason;

  /// 测试用：替换系统打开调用。
  final SystemOpenHandler? openHandler;

  /// 云端临时文件交给系统应用后延迟清理（生命周期故意独立于页面 State，避免用户切走后
  /// 外部应用尚未读完文件就被删掉）；测试可传入自定义回调避免产生挂起 Timer。
  final void Function(PreparedContentFile file)? onScheduleTempCleanup;

  @override
  ConsumerState<PreviewFallback> createState() => _PreviewFallbackState();
}

class _CachedTempFile {
  _CachedTempFile(this.file, this.timer);

  final PreparedContentFile file;
  Timer timer;
}

class _PreviewFallbackState extends ConsumerState<PreviewFallback> {
  static final Map<String, _CachedTempFile> _tempCache = <String, _CachedTempFile>{};

  bool _opening = false;
  String? _error;

  void _scheduleCleanup(String resourceId, PreparedContentFile temp) {
    final void Function(PreparedContentFile file)? scheduler = widget.onScheduleTempCleanup;
    if (scheduler != null) {
      scheduler(temp);
      return;
    }
    _tempCache[resourceId]?.timer.cancel();
    // 给外部应用留足读取时间，稍后清理临时文件。
    final Timer timer = Timer(const Duration(minutes: 10), () {
      final _CachedTempFile? removed = _tempCache.remove(resourceId);
      if (removed != null && identical(removed.file, temp)) {
        unawaited(temp.dispose());
      }
    });
    _tempCache[resourceId] = _CachedTempFile(temp, timer);
  }

  Future<void> _open() async {
    if (_opening) return;
    setState(() {
      _opening = true;
      _error = null;
    });
    final String resourceId = widget.resource.id;
    final _CachedTempFile? cached =
        widget.source.isLocal ? null : _tempCache[resourceId];
    final bool reusing = cached != null;
    PreparedContentFile? prepared = cached?.file;
    try {
      prepared ??= await widget.source.materialize();
      final String? mime = widget.resource.mime;
      final SystemOpenHandler handler = widget.openHandler ??
          (String path, String? mime) => openWithSystemApp(path: path, mime: mime);
      await handler(prepared.path, (mime == null || mime.isEmpty) ? null : mime);
      if (prepared.isTemporary) {
        _scheduleCleanup(resourceId, prepared);
      }
      if (!mounted) return;
      setState(() => _opening = false);
    } catch (err) {
      final PreparedContentFile? failed = prepared;
      if (reusing) {
        // 复用缓存临时文件失败（例如已被系统清理）时移除缓存，确保下次点击重新下载。
        _tempCache.remove(resourceId)?.timer.cancel();
        if (failed != null && failed.isTemporary) {
          unawaited(failed.dispose());
        }
      } else if (failed != null && failed.isTemporary) {
        unawaited(failed.dispose());
      }
      if (!mounted) return;
      setState(() {
        _opening = false;
        _error = previewErrorMessage(err);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final VaultColors vault = context.vaultColors;
    final Resource resource = widget.resource;

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 440),
          padding: const EdgeInsets.all(28),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: scheme.outlineVariant, width: 0.8),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: vault.subtleCardShadow,
                blurRadius: 24,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              SquircleIconBadge(
                icon: iconForKind(resource.kind),
                color: vault.colorForKind(resource.kind),
                size: 72,
                iconSize: 36,
              ),
              const SizedBox(height: 16),
              Text(
                resource.name,
                textAlign: TextAlign.center,
                style: TextStyle(color: scheme.onSurface, fontSize: 16, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 4),
              Text(
                '${kindLabel(resource.kind)} · ${formatBytes(resource.size)}',
                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12.5),
              ),
              const SizedBox(height: 14),
              Text(
                widget.reason,
                textAlign: TextAlign.center,
                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13, height: 1.5),
              ),
              const SizedBox(height: 6),
              Text(
                widget.source.isLocal ? '将直接用系统应用打开本地文件' : '将先取到临时文件，再交给系统应用打开',
                textAlign: TextAlign.center,
                style: TextStyle(color: scheme.onSurfaceVariant.withValues(alpha: 0.8), fontSize: 12, height: 1.5),
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: _opening ? null : _open,
                icon: _opening
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.open_in_new_rounded, size: 18),
                label: Text(_opening ? '正在打开…' : '用系统应用打开'),
              ),
              if (_error != null) ...<Widget>[
                const SizedBox(height: 14),
                Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: scheme.error, fontSize: 12.5, height: 1.5),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
