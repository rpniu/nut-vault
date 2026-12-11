import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../format/display.dart';
import '../../models/resource.dart';
import '../../services/api_service.dart';
import '../../services/providers.dart';
import '../../services/secret_service.dart';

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

    return Column(
      children: <Widget>[
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
          child: Text(
            '${info.format.toUpperCase()} · ${info.totalEntries} 项 · ${formatBytes(info.uncompressedSize)}'
            '${info.encrypted ? ' · 已解密' : ''}'
            '${_remembered ? ' · 密码已托管' : ''}',
            style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final bool wide = constraints.maxWidth >= 720;
              if (wide) {
                return Row(
                  children: <Widget>[
                    SizedBox(width: 300, child: _entryList(files)),
                    const VerticalDivider(width: 1),
                    Expanded(child: _entryPreview(wide: true)),
                  ],
                );
              }
              return Column(
                children: <Widget>[
                  SizedBox(height: constraints.maxHeight * 0.4, child: _entryList(files)),
                  const Divider(height: 1),
                  Expanded(child: _entryPreview(wide: false)),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _passwordForm() {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.lock_outline, size: 40, color: Theme.of(context).colorScheme.primary),
              const SizedBox(height: 12),
              Text(
                _error ?? '该压缩包已加密，请输入密码',
                textAlign: TextAlign.center,
                style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _passwordController,
                obscureText: true,
                autofocus: true,
                decoration: const InputDecoration(labelText: '密码'),
                onSubmitted: (String value) => _load(password: value),
              ),
              const SizedBox(height: 4),
              _rememberToggle(),
              const SizedBox(height: 8),
              FilledButton(
                onPressed: () => _load(password: _passwordController.text),
                child: const Text('打开'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 记住密码的开关。没有本次会话的登录密码时无法托管，直接禁用并说明原因。
  Widget _rememberToggle() {
    final bool usable =
        ref.read(prefsProvider).sessionPassword?.isNotEmpty ?? false;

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
    if (files.isEmpty) {
      return const Center(child: Text('压缩包内没有文件'));
    }

    return ListView.builder(
      itemCount: files.length,
      itemBuilder: (BuildContext context, int index) {
        final ArchiveEntryInfo entry = files[index];
        final bool selected = _selected?.name == entry.name;

        return ListTile(
          dense: true,
          selected: selected,
          leading: Icon(iconForKind(_kindOfEntry(entry.name)), size: 18),
          title: Text(entry.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
          trailing: Text(formatBytes(entry.size), style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant)),
          onTap: () => setState(() => _selected = entry),
        );
      },
    );
  }

  Widget _entryPreview({required bool wide}) {
    final ArchiveEntryInfo? entry = _selected;
    if (entry == null) {
      return Center(
        child: Text('选择左侧文件预览', style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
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
            padding: const EdgeInsets.all(16),
            child: SelectableText(
              snapshot.data ?? '',
              style: const TextStyle(fontFamily: 'monospace', fontSize: 13, height: 1.5),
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
            Icon(iconForKind(kind), size: 48, color: Theme.of(context).colorScheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text(entry.name, textAlign: TextAlign.center),
            const SizedBox(height: 6),
            Text(
              '${kindLabel(kind)} · ${formatBytes(entry.size)}',
              style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 12),
            ),
            const SizedBox(height: 12),
            Text(
              '压缩包内该类型的文件暂不支持预览',
              style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 12),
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
