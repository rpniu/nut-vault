import 'package:dio/dio.dart';

import '../models/resource.dart';
import 'api_service.dart';
import 'download_service.dart' show mimeOf;
import 'local_directory.dart';
import 'upload_service.dart';

/// 文件夹上传计划：需要先创建的服务端目录与待上传文件。
class FolderUploadPlan {
  const FolderUploadPlan({required this.directories, required this.files});

  /// 服务端目录路径，按层级从浅到深排列；已存在的目录由服务端忽略。
  final List<String> directories;

  /// 待上传文件，每个文件带自己的目标目录。
  final List<UploadFile> files;
}

/// 文件夹上传的结果。
class FolderUploadResult {
  const FolderUploadResult({required this.queued, required this.skipped});

  /// 加入上传队列的文件数。
  final int queued;

  /// 因读取失败而跳过的文件数。
  final int skipped;
}

/// 整目录下载的进度快照。
class DirectoryDownloadProgress {
  const DirectoryDownloadProgress({required this.done, required this.total, required this.name});

  /// 已写入本地的文件数。
  final int done;

  /// 待下载的文件总数，统计阶段为 0。
  final int total;

  /// 正在下载的文件名。
  final String name;
}

/// 整目录下载的结果。
class DirectoryDownloadSummary {
  const DirectoryDownloadSummary({
    required this.total,
    required this.files,
    required this.bytes,
    required this.failed,
    required this.canceled,
  });

  /// 服务端目录内的文件总数。
  final int total;

  /// 成功写入本地的文件数。
  final int files;

  /// 成功写入的字节数。
  final int bytes;

  /// 下载失败的文件名。
  final List<String> failed;

  /// 是否被用户取消。
  final bool canceled;
}

/// 拼接服务端路径：父目录为根时只补一层斜杠。
String joinServerPath(String parent, String name) {
  if (parent.isEmpty || parent == '/') return '/$name';
  return '$parent/$name';
}

/// 规划文件夹上传：目标根为 [basePath] 下的 [folderName]，内部结构原样保留。
///
/// 目录按层级升序排列，上传前逐个补齐；只包含含文件的目录，空目录不会创建。
/// 目标为根目录时没有可创建的层级，目录列表为空。
FolderUploadPlan planFolderUpload({
  required List<LocalUploadEntry> entries,
  required String basePath,
  required String folderName,
}) {
  final String trimmed = folderName.trim();
  final String root = trimmed.isEmpty ? basePath : joinServerPath(basePath, trimmed);

  final Set<String> directories = <String>{};
  final List<UploadFile> files = <UploadFile>[];

  for (final LocalUploadEntry entry in entries) {
    final String relativeDir = _dirOf(entry.relativePath);
    final String target = relativeDir.isEmpty ? root : '$root/$relativeDir';
    if (target != '/') directories.add(target);
    files.add(
      UploadFile(
        name: entry.name,
        size: entry.size,
        path: entry.path,
        targetPath: target,
      ),
    );
  }

  // 目标根自身也要存在；根目录没有可创建的层级。
  if (entries.isNotEmpty && root != '/') directories.add(root);

  final List<String> sorted = directories.toList()
    ..sort((String a, String b) => _depth(a).compareTo(_depth(b)));
  return FolderUploadPlan(directories: sorted, files: files);
}

/// 上传整个本地目录，保留子目录结构。
///
/// 目录先在服务端补齐，再把文件交给上传队列；队列内部仍按分片、并发与断点续传处理。
Future<FolderUploadResult> uploadFolder({
  required ApiService api,
  required UploadQueue queue,
  required UploadDirectory source,
  required String basePath,
}) async {
  final List<LocalUploadEntry> entries = await source.listFiles();
  if (entries.isEmpty) return const FolderUploadResult(queued: 0, skipped: 0);

  final FolderUploadPlan plan = planFolderUpload(
    entries: entries,
    basePath: basePath,
    folderName: source.name,
  );
  for (final String directory in plan.directories) {
    await api.createDirectory(directory);
  }

  final List<String> ids = queue.enqueue(plan.files, targetPath: basePath);
  return FolderUploadResult(queued: ids.length, skipped: 0);
}

/// 把服务端目录整棵下载到本地目录，保留子目录结构。
///
/// 先列出完整文件清单再逐个下载，便于给出确定的总进度；单个文件失败不影响其余文件。
Future<DirectoryDownloadSummary> downloadDirectory({
  required ApiService api,
  required Resource directory,
  required DownloadDirectory target,
  void Function(int done, int total, String name)? onProgress,
  CancelToken? cancelToken,
}) async {
  final List<RemoteFile> files = await collectRemoteFiles(api, directory);
  final List<String> failed = <String>[];
  int done = 0;
  int bytes = 0;

  for (final RemoteFile file in files) {
    if (cancelToken?.isCancelled ?? false) {
      return DirectoryDownloadSummary(
        total: files.length,
        files: done,
        bytes: bytes,
        failed: failed,
        canceled: true,
      );
    }

    onProgress?.call(done, files.length, file.resource.name);
    try {
      await target.saveFile(
        dio: api.dio,
        url: api.fileUrl(file.resource.id),
        fileName: file.resource.name,
        relativeDir: file.relativeDir,
        mime: mimeOf(file.resource.name),
        cancelToken: cancelToken,
      );
      done++;
      bytes += file.resource.size;
    } on AuthExpiredException {
      // 登录失效时继续下载只会全部失败，交给界面回到登录页。
      rethrow;
    } on Object {
      failed.add(file.resource.name);
    }
  }

  onProgress?.call(done, files.length, '');
  return DirectoryDownloadSummary(
    total: files.length,
    files: done,
    bytes: bytes,
    failed: failed,
    canceled: false,
  );
}

/// 服务端目录内的一个文件及其相对目标目录的子目录。
class RemoteFile {
  const RemoteFile(this.resource, this.relativeDir);

  final Resource resource;

  /// 相对所选本地目录的子目录，段之间用 `/` 分隔。
  final String relativeDir;
}

/// 列出服务端目录下的全部文件（含子目录），按目录层级展开。
///
/// 列表接口分页（决策 40），这里翻到最后一页为止；本地目录名取服务端目录名。
Future<List<RemoteFile>> collectRemoteFiles(ApiService api, Resource directory) async {
  final String rootName = directory.name.isEmpty ? 'nutvault' : directory.name;
  final List<RemoteFile> files = <RemoteFile>[];
  final List<({String path, String relativeDir})> pending = <({String path, String relativeDir})>[
    (path: directory.path, relativeDir: rootName),
  ];

  while (pending.isNotEmpty) {
    final ({String path, String relativeDir}) current = pending.removeAt(0);
    String? cursor;

    do {
      final ResourcePage page = await api.listResources(path: current.path, limit: 200, cursor: cursor);
      for (final Resource item in page.items) {
        if (item.isDir) {
          pending.add((path: item.path, relativeDir: '${current.relativeDir}/${item.name}'));
        } else {
          files.add(RemoteFile(item, current.relativeDir));
        }
      }
      cursor = page.hasMore ? page.nextCursor : null;
    } while (cursor != null && cursor.isNotEmpty);
  }
  return files;
}

String _dirOf(String relativePath) {
  final int index = relativePath.lastIndexOf('/');
  return index < 0 ? '' : relativePath.substring(0, index);
}

int _depth(String path) {
  int depth = 0;
  for (final int unit in path.codeUnits) {
    if (unit == 0x2f) depth++;
  }
  return depth;
}
