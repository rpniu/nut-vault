import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/resource.dart';
import 'api_service.dart';
import 'browser_providers.dart';
import 'local_saved_providers.dart';
import 'local_saved_service.dart';
import 'preview_source.dart';
import 'providers.dart';

/// 把浏览上下文里的资源解析为统一的预览来源。
abstract class PreviewSourceFactory {
  const PreviewSourceFactory();

  /// 进入预览时是否向后端拉取当前目录完整列表（本地列表由本地清单给出）。
  bool get loadsRemoteList;

  /// 当前是否本地数据源。
  bool get isLocal;

  Future<PreviewSource> resolve(Resource resource);
}

/// 云端：直接按资源 id 访问接口。
class CloudPreviewSourceFactory extends PreviewSourceFactory {
  const CloudPreviewSourceFactory(this.api, {this.token});

  final ApiService api;
  final String? token;

  @override
  bool get loadsRemoteList => true;

  @override
  bool get isLocal => false;

  @override
  Future<PreviewSource> resolve(Resource resource) async {
    return CloudPreviewSource(api: api, resource: resource, token: token);
  }
}

/// 本地：在本地清单里找到资源对应的文件并校验可读。
class LocalPreviewSourceFactory extends PreviewSourceFactory {
  const LocalPreviewSourceFactory(this.service, {this.savedItems = const <SavedResource>[]});

  final LocalSavedService service;
  final List<SavedResource> savedItems;

  @override
  bool get loadsRemoteList => false;

  @override
  bool get isLocal => true;

  @override
  Future<PreviewSource> resolve(Resource resource) async {
    SavedResource? saved;
    for (final SavedResource item in savedItems) {
      if (item.id == resource.id) {
        saved = item;
        break;
      }
    }
    if (saved == null) throw const PreviewException('本地文件不存在，可能已被删除');

    final String? path = await service.resolveLocalPath(saved);
    if (path == null) throw const PreviewException('本地文件不存在，可能已被删除');

    try {
      final RandomAccessFile handle = await File(path).open(mode: FileMode.read);
      await handle.close();
    } on FileSystemException catch (error) {
      throw PreviewException(describeLocalFileError(error));
    }
    return LocalPreviewSource(resource: resource, path: path);
  }
}

/// 预览来源工厂：由当前浏览数据源（云端 / 本地）决定，预览页与组件共用。
final Provider<PreviewSourceFactory> previewSourceFactoryProvider = Provider<PreviewSourceFactory>((Ref ref) {
  if (ref.watch(browserSourceProvider) == BrowserSource.local) {
    final List<SavedResource> saved = ref.watch(localSavedProvider).value ?? const <SavedResource>[];
    return LocalPreviewSourceFactory(ref.watch(localSavedServiceProvider), savedItems: saved);
  }
  return CloudPreviewSourceFactory(
    ref.watch(apiServiceProvider),
    token: ref.watch(prefsProvider).accessToken,
  );
});
