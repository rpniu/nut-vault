import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../models/resource.dart';
import 'android_directory.dart';
import 'android_saver.dart';
import 'download_io.dart' show uniqueFilePath;
import 'local_saved_service.dart';

bool get isSupported => true;

const String _dirName = 'saved_resources';
const String _manifestName = 'manifest.json';

Future<Directory> _savedDir({String? baseDirOverride}) async {
  final Directory root = baseDirOverride != null
      ? Directory(baseDirOverride)
      : await getApplicationSupportDirectory();
  final Directory target = Directory('${root.path}${Platform.pathSeparator}$_dirName');
  if (!await target.exists()) {
    await target.create(recursive: true);
  }
  return target;
}

File _manifestFile(Directory dir) => File('${dir.path}${Platform.pathSeparator}$_manifestName');

Future<List<SavedResource>> _readManifest(Directory dir) async {
  final File file = _manifestFile(dir);
  if (!await file.exists()) return <SavedResource>[];
  try {
    final String raw = await file.readAsString();
    final Object? decoded = jsonDecode(raw);
    if (decoded is! List<dynamic>) return <SavedResource>[];
    return decoded
        .whereType<Map<String, dynamic>>()
        .map(SavedResource.fromJson)
        .where((SavedResource e) => e.id.isNotEmpty && e.localFileName.isNotEmpty)
        .toList();
  } on Object {
    return <SavedResource>[];
  }
}

Future<void> _writeManifest(Directory dir, List<SavedResource> items) async {
  final File file = _manifestFile(dir);
  final File tmp = File('${file.path}.tmp');
  final String encoded = jsonEncode(items.map((SavedResource e) => e.toJson()).toList());
  await tmp.writeAsString(encoded, flush: true);
  await tmp.rename(file.path);
}

String _sanitizeFileName(String name) {
  final String cleaned = name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
  return cleaned.isEmpty ? 'file' : cleaned;
}

Future<List<SavedResource>> listSaved({String? baseDirOverride}) async {
  final Directory dir = await _savedDir(baseDirOverride: baseDirOverride);
  final List<SavedResource> entries = await _readManifest(dir);
  final List<SavedResource> existing = <SavedResource>[];
  bool dirty = false;
  for (final SavedResource item in entries) {
    final File f = File('${dir.path}${Platform.pathSeparator}${item.localFileName}');
    if (await f.exists()) {
      existing.add(item);
    } else {
      dirty = true;
    }
  }
  if (dirty) {
    await _writeManifest(dir, existing);
  }
  existing.sort((SavedResource a, SavedResource b) => b.savedAt.compareTo(a.savedAt));
  return existing;
}

Future<SavedResource> saveFromNetwork({
  required Dio dio,
  required String url,
  required Resource resource,
  required String mime,
  ProgressCallback? onProgress,
  CancelToken? cancelToken,
  String? baseDirOverride,
}) async {
  final Directory dir = await _savedDir(baseDirOverride: baseDirOverride);
  final String safeId = _sanitizeFileName(resource.id);
  final String safeName = _sanitizeFileName(resource.name);
  final String localFileName = '${safeId}_$safeName';
  final String finalPath = '${dir.path}${Platform.pathSeparator}$localFileName';
  final String partPath = '$finalPath.part';

  try {
    await dio.download(
      url,
      partPath,
      onReceiveProgress: onProgress,
      cancelToken: cancelToken,
      deleteOnError: true,
    );
    final File partFile = File(partPath);
    final int written = await partFile.length();
    final File targetFile = File(finalPath);
    if (await targetFile.exists()) {
      await targetFile.delete();
    }
    await partFile.rename(finalPath);

    final SavedResource saved = SavedResource(
      id: resource.id,
      name: resource.name,
      kind: resource.kind ?? 'other',
      size: written,
      mime: mime,
      savedAt: DateTime.now(),
      localFileName: localFileName,
      sourcePath: resource.path,
    );

    final List<SavedResource> items = await _readManifest(dir);
    items.removeWhere((SavedResource e) => e.id == saved.id);
    items.insert(0, saved);
    await _writeManifest(dir, items);
    return saved;
  } on Object {
    final File part = File(partPath);
    if (await part.exists()) {
      try {
        await part.delete();
      } on Object {
        // 清理半成品失败时不掩盖原始错误。
      }
    }
    rethrow;
  }
}

Future<String?> resolveLocalPath(SavedResource item, {String? baseDirOverride}) async {
  final Directory dir = await _savedDir(baseDirOverride: baseDirOverride);
  final File file = File('${dir.path}${Platform.pathSeparator}${item.localFileName}');
  return await file.exists() ? file.path : null;
}

Future<String?> exportOne(SavedResource item, {String? baseDirOverride}) async {
  final String? sourcePath = await resolveLocalPath(item, baseDirOverride: baseDirOverride);
  if (sourcePath == null) {
    throw const FileSystemException('本地文件已不存在');
  }

  if (defaultTargetPlatform == TargetPlatform.android) {
    return const AndroidSaver().saveAs(
      sourcePath: sourcePath,
      fileName: item.name,
      mime: item.mime,
    );
  }

  final FileSaveLocation? location = await getSaveLocation(suggestedName: item.name);
  final String? targetPath = location?.path;
  if (targetPath == null || targetPath.isEmpty) return null;
  await File(sourcePath).copy(targetPath);
  return targetPath;
}

Future<BatchExportResult> exportBatch(
  List<SavedResource> items, {
  String? baseDirOverride,
  Map<String, String>? relativeDirs,
}) async {
  if (items.isEmpty) {
    return const BatchExportResult(exported: 0, total: 0);
  }

  if (defaultTargetPlatform == TargetPlatform.android) {
    final String? treeUri = await AndroidDirectory.pickTree();
    if (treeUri == null || treeUri.isEmpty) {
      return BatchExportResult(exported: 0, total: items.length, canceled: true);
    }
    int exported = 0;
    final List<String> failed = <String>[];
    for (final SavedResource item in items) {
      try {
        final String? sourcePath = await resolveLocalPath(item, baseDirOverride: baseDirOverride);
        if (sourcePath == null) {
          failed.add(item.name);
          continue;
        }
        await AndroidDirectory.saveIntoTree(
          treeUri: treeUri,
          relativeDir: relativeDirs?[item.id] ?? '',
          fileName: item.name,
          mime: item.mime,
          sourcePath: sourcePath,
        );
        exported++;
      } on Object {
        failed.add(item.name);
      }
    }
    return BatchExportResult(
      exported: exported,
      total: items.length,
      destination: '所选目录',
      failed: failed,
    );
  }

  final String? dirPath = await getDirectoryPath(canCreateDirectories: true);
  if (dirPath == null || dirPath.isEmpty) {
    return BatchExportResult(exported: 0, total: items.length, canceled: true);
  }
  int exported = 0;
  final List<String> failed = <String>[];
  for (final SavedResource item in items) {
    try {
      final String? sourcePath = await resolveLocalPath(item, baseDirOverride: baseDirOverride);
      if (sourcePath == null) {
        failed.add(item.name);
        continue;
      }
      final String rawRel = relativeDirs?[item.id] ?? '';
      String destDir = dirPath;
      if (rawRel.isNotEmpty) {
        final List<String> segments = rawRel
            .split('/')
            .map(_sanitizeFileName)
            .where((String s) => s.isNotEmpty)
            .toList();
        if (segments.isNotEmpty) {
          destDir = '$dirPath${Platform.pathSeparator}${segments.join(Platform.pathSeparator)}';
          await Directory(destDir).create(recursive: true);
        }
      }
      final String target = uniqueFilePath(destDir, _sanitizeFileName(item.name));
      await File(sourcePath).copy(target);
      exported++;
    } on Object {
      failed.add(item.name);
    }
  }
  return BatchExportResult(
    exported: exported,
    total: items.length,
    destination: dirPath,
    failed: failed,
  );
}

Future<void> deleteByIds(List<String> ids, {String? baseDirOverride}) async {
  if (ids.isEmpty) return;
  final Directory dir = await _savedDir(baseDirOverride: baseDirOverride);
  final Set<String> idSet = ids.toSet();
  final List<SavedResource> items = await _readManifest(dir);
  final List<SavedResource> remaining = <SavedResource>[];
  for (final SavedResource item in items) {
    if (idSet.contains(item.id)) {
      final File f = File('${dir.path}${Platform.pathSeparator}${item.localFileName}');
      if (await f.exists()) {
        try {
          await f.delete();
        } on Object {
          // 文件删不掉时先移除索引避免卡住用户操作。
        }
      }
    } else {
      remaining.add(item);
    }
  }
  await _writeManifest(dir, remaining);
}
