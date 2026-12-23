import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme.dart';
import '../../format/display.dart';
import '../../models/resource.dart';
import '../../services/api_service.dart';
import '../../services/providers.dart';
import '../../services/secret_service.dart';
import '../glass_surface.dart';

/// 压缩包预览：左侧目录树、右侧就地预览，加密包先输密码（决策 19、22、66、67）。
class ArchivePreview extends ConsumerStatefulWidget {
  const ArchivePreview({super.key, required this.resource});

  final Resource resource;

  @override
  ConsumerState<ArchivePreview> createState() => _ArchivePreviewState();
}

class _ArchivePreviewState extends ConsumerState<ArchivePreview> {
  final TextEditingController _passwordController = TextEditingController();

  ArchiveInfo? _info;
  ArchiveEntryInfo? _selected;
  String _password = '';
  String? _error;
  bool _needPassword = false;
  bool _loading = true;

  /// 是否把密码加密后托管到服务端（决策 67）。
  bool _remember = true;

  /// 密码已托管，用于在信息栏标注。
  bool _remembered = false;

  static const Set<String> _textExtensions = <String>{
    'txt', 'md', 'markdown', 'json', 'yaml', 'yml', 'log', 'csv', 'ini', 'xml', 'html', 'css', 'js', 'dart', 'go', 'py',
  };
  static const Set<String> _imageExtensions = <String>{'jpg', 'jpeg', 'png', 'gif', 'webp'};

  @override
  void initState() {
    super.initState();
    Future<void>.microtask(_unlock);
  }

  @override
  void dispose() {
    _passwordController.dispose();
    super.dispose();
  }

  /// 先进托管取密码自动填入，取不到再列目录（加密包会转入手动输入）。
  Future<void> _unlock() async {
    final String? loginPassword = ref.read(prefsProvider).sessionPassword;
    if (loginPassword != null && loginPassword.isNotEmpty) {
      try {
        final String? saved = await SecretService(ref.read(apiServiceProvider))
            .recall(widget.resource.id, loginPassword: loginPassword);
        if (saved != null && saved.isNotEmpty) {
          _remembered = true;
          await _load(password: saved, fromBackup: true);
          return;
        }
      } on ApiException {
        // 托管读取失败不影响手动输入。
      }
    }
    await _load();
  }

  Future<void> _load({String? password, bool fromBackup = false}) async {
    setState(() {
      _loading = true;
      _error = null;
    });

    final String? attempt = password ?? (_password.isEmpty ? null : _password);
    try {
      final ArchiveInfo info = await ref.read(apiServiceProvider).listArchive(widget.resource.id, password: attempt);
      if (!mounted) return;
      setState(() {
        _info = info;
        _password = attempt ?? '';
        _needPassword = false;
        _loading = false;
        _selected = null;
      });

      // 手动输入且勾选了记住时，把密码加密后托管到服务端。
      if (!fromBackup && attempt != null && attempt.isNotEmpty && _remember && !_remembered) {
        await _saveSecret(attempt);
      }
    } on ApiException catch (err) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = err.message;
        _needPassword = err.statusCode == 400 || err.statusCode == 403;
      });
    }
  }

  /// 用本次会话的登录密码派生密钥加密后上传，服务端只存密文。
  Future<void> _saveSecret(String resourcePassword) async {
    final String? loginPassword = ref.read(prefsProvider).sessionPassword;
    if (loginPassword == null || loginPassword.isEmpty) return;

    try {
      await SecretService(ref.read(apiServiceProvider)).remember(
        widget.resource.id,
        resourcePassword: resourcePassword,
        loginPassword: loginPassword,
      );
      if (mounted) setState(() => _remembered = true);
    } on ApiException catch (err) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('密码托管失败：${err.message}')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _info == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_needPassword) {
      return _passwordForm();
    }
    if (_error != null && _info == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(_error!, textAlign: TextAlign.center),
        ),
      );
    }

    final ArchiveInfo info = _info!;
    final List<ArchiveEntryInfo> files = info.entries.where((ArchiveEntryInfo e) => !e.isDir).toList();
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final VaultColors vault = context.vaultColors;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      child: Column(
        children: <Widget>[
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLowest,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: scheme.outlineVariant, width: 0.8),
            ),
            child: Row(
              children: <Widget>[
                SquircleIconBadge(
                  icon: Icons.folder_zip_rounded,
                  color: vault.archiveTint,
                  size: 30,
                  iconSize: 16,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '${info.format.toUpperCase()} · ${info.totalEntries} 项 · ${formatBytes(info.uncompressedSize)}'
                    '${info.encrypted ? ' · 已解密' : ''}'
                    '${_remembered ? ' · 密码已托管' : ''}',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                      color: scheme.onSurfaceVariant,
                      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: scheme.outlineVariant, width: 0.8),
              ),
              clipBehavior: Clip.antiAlias,
              child: LayoutBuilder(
                builder: (BuildContext context, BoxConstraints constraints) {
                  final bool wide = constraints.maxWidth >= 720;
                  if (wide) {
                    return Row(
                      children: <Widget>[
                        SizedBox(width: 300, child: _entryList(files)),
                        VerticalDivider(width: 0.8, thickness: 0.8, color: scheme.outlineVariant),
                        Expanded(child: _entryPreview(wide: true)),
                      ],
                    );
                  }
                  return Column(
                    children: <Widget>[
                      SizedBox(height: constraints.maxHeight * 0.42, child: _entryList(files)),
                      Divider(height: 0.8, thickness: 0.8, color: scheme.outlineVariant),
                      Expanded(child: _entryPreview(wide: false)),
                    ],
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _passwordForm() {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final VaultColors vault = context.vaultColors;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Container(
            padding: const EdgeInsets.all(26),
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
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Center(
                  child: SquircleIconBadge(
                    icon: Icons.lock_rounded,
                    color: vault.archiveTint,
                    size: 56,
                    iconSize: 28,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  _error ?? '该压缩包已加密，请输入密码',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 14, color: scheme.onSurfaceVariant),
                ),
                const SizedBox(height: 18),
                TextField(
                  controller: _passwordController,
                  obscureText: true,
                  autofocus: true,
                  decoration: const InputDecoration(
                    labelText: '密码',
                    prefixIcon: Icon(Icons.key_rounded, size: 19),
                  ),
                  onSubmitted: (String value) => _load(password: value),
                ),
                const SizedBox(height: 8),
                _rememberToggle(),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: () => _load(password: _passwordController.text),
                  child: const Text('打开'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 记住密码的开关。没有本次会话的登录密码时无法托管，直接禁用并说明原因。
  Widget _rememberToggle() {
    final bool usable = ref.read(prefsProvider).sessionPassword?.isNotEmpty ?? false;

    return CheckboxListTile(
      value: _remember && usable,
      onChanged: usable ? (bool? value) => setState(() => _remember = value ?? false) : null,
      controlAffinity: ListTileControlAffinity.leading,
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: const Text('记住密码'),
      subtitle: Text(
        usable ? '密码加密后存到服务端，换设备可自动填入' : '需要重新登录才能托管密码',
        style: const TextStyle(fontSize: 12),
      ),
    );
  }

  Widget _entryList(List<ArchiveEntryInfo> files) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final VaultColors vault = context.vaultColors;

    if (files.isEmpty) {
      return const Center(child: Text('压缩包内没有文件'));
    }

    return ListView.builder(
      padding: const EdgeInsets.all(8),
      itemCount: files.length,
      itemBuilder: (BuildContext context, int index) {
        final ArchiveEntryInfo entry = files[index];
        final bool selected = _selected?.name == entry.name;
        final String kind = _kindOfEntry(entry.name);

        return Padding(
          padding: const EdgeInsets.only(bottom: 2),
          child: Material(
            color: selected ? scheme.primaryContainer : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => setState(() => _selected = entry),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                child: Row(
                  children: <Widget>[
                    Icon(
                      iconForKind(kind),
                      size: 18,
                      color: selected ? scheme.primary : vault.colorForKind(kind),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        entry.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                          color: selected ? scheme.onPrimaryContainer : scheme.onSurface,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      formatBytes(entry.size),
                      style: TextStyle(
                        fontSize: 11,
                        color: scheme.onSurfaceVariant,
                        fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _entryPreview({required bool wide}) {
    final ArchiveEntryInfo? entry = _selected;
    final ColorScheme scheme = Theme.of(context).colorScheme;
    if (entry == null) {
      return Center(
        child: Text(
          '选择左侧文件预览',
          style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13.5),
        ),
      );
    }

    final String kind = _kindOfEntry(entry.name);
    final String url = ref.read(apiServiceProvider).archiveEntryUrl(widget.resource.id, entry.name);
    final String? token = ref.read(prefsProvider).accessToken;

    if (kind == 'image') {
      return InteractiveViewer(
        maxScale: 4,
        child: Center(
          child: Image.network(
            url,
            headers: <String, String>{
              if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
              ...ApiService.archivePasswordHeader(_password),
            },
            fit: BoxFit.contain,
            errorBuilder: (BuildContext context, Object error, StackTrace? stack) =>
                const Center(child: Text('图片无法显示')),
          ),
        ),
      );
    }

    if (kind == 'text') {
      return FutureBuilder<String>(
        future: ref.read(apiServiceProvider).fetchArchiveEntryText(widget.resource.id, entry.name, password: _password),
        builder: (BuildContext context, AsyncSnapshot<String> snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            final Object error = snapshot.error!;
            return Center(child: Text(error is ApiException ? error.message : '$error'));
          }
          return SingleChildScrollView(
            padding: const EdgeInsets.all(18),
            child: SelectableText(
              snapshot.data ?? '',
              style: TextStyle(fontFamily: 'monospace', fontSize: 13, height: 1.55, color: scheme.onSurface),
            ),
          );
        },
      );
    }

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            SquircleIconBadge(
              icon: iconForKind(kind),
              color: context.vaultColors.colorForKind(kind),
              size: 56,
              iconSize: 28,
            ),
            const SizedBox(height: 12),
            Text(entry.name, textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w500)),
            const SizedBox(height: 6),
            Text(
              '${kindLabel(kind)} · ${formatBytes(entry.size)}',
              style: TextStyle(
                color: scheme.onSurfaceVariant,
                fontSize: 12,
                fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 12),
            Text(
              '压缩包内该类型的文件暂不支持预览',
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }

  /// 按扩展名判断条目类别。
  String _kindOfEntry(String name) {
    final int index = name.lastIndexOf('.');
    if (index < 0 || index == name.length - 1) return 'other';
    final String ext = name.substring(index + 1).toLowerCase();
    if (_imageExtensions.contains(ext)) return 'image';
    if (_textExtensions.contains(ext)) return 'text';
    return 'other';
  }
}
