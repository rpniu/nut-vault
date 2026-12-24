import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nutvault/core/prefs.dart';
import 'package:nutvault/models/resource.dart';
import 'package:nutvault/services/api_service.dart';
import 'package:nutvault/services/folder_transfer.dart';
import 'package:nutvault/services/local_directory.dart';
import 'package:nutvault/services/upload_service.dart';

import '../support/mock_api.dart';

/// 记录写入位置的假下载目录，不落盘。
class FakeDownloadDirectory implements DownloadDirectory {
  FakeDownloadDirectory({this.failNames = const <String>{}});

  /// 写入时抛错的文件名。
  final Set<String> failNames;

  final List<({String relativeDir, String fileName, String mime})> saved =
      <({String relativeDir, String fileName, String mime})>[];

  @override
  String get label => '假目录';

  @override
  Future<String> saveFile({
    required Dio dio,
    required String url,
    required String fileName,
    required String relativeDir,
    required String mime,
    ProgressCallback? onProgress,
    CancelToken? cancelToken,
  }) async {
    if (failNames.contains(fileName)) throw StateError('写入失败：$fileName');
    saved.add((relativeDir: relativeDir, fileName: fileName, mime: mime));
    return '$relativeDir/$fileName';
  }
}

Map<String, Object> fileJson(String id, String name, String path, {int size = 5}) {
  return <String, Object>{
    'id': id,
    'type': 'file',
    'name': name,
    'path': path,
    'parent_path': path.substring(0, path.lastIndexOf('/')),
    'kind': 'text',
    'size': size,
  };
}

Map<String, Object> dirJson(String id, String name, String path) {
  return <String, Object>{
    'id': id,
    'type': 'dir',
    'name': name,
    'path': path,
    'parent_path': path.substring(0, path.lastIndexOf('/')),
  };
}

LocalUploadEntry entry(String relativePath, {int size = 12}) {
  return LocalUploadEntry(
    name: relativePath.split('/').last,
    relativePath: relativePath,
    path: '/本地/$relativePath',
    size: size,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Prefs prefs;

  setUp(() async {
    prefs = await buildTestPrefs();
  });

  group('路径拼接', () {
    test('根目录只补一层斜杠', () {
      expect(joinServerPath('/', '素材'), '/素材');
      expect(joinServerPath('', '素材'), '/素材');
      expect(joinServerPath('/素材', '海报'), '/素材/海报');
    });
  });

  group('文件夹上传计划', () {
    test('保留子目录结构并按层级排目录', () {
      final FolderUploadPlan plan = planFolderUpload(
        entries: <LocalUploadEntry>[
          entry('a.txt'),
          entry('子目录/b.txt'),
          entry('子目录/更深/c.txt'),
        ],
        basePath: '/素材',
        folderName: '相册',
      );

      expect(plan.directories, <String>[
        '/素材/相册',
        '/素材/相册/子目录',
        '/素材/相册/子目录/更深',
      ]);
      expect(plan.files.map((UploadFile f) => f.targetPath).toList(), <String>[
        '/素材/相册',
        '/素材/相册/子目录',
        '/素材/相册/子目录/更深',
      ]);
      expect(plan.files.map((UploadFile f) => f.name).toList(), <String>['a.txt', 'b.txt', 'c.txt']);
    });

    test('同名目录只建一次', () {
      final FolderUploadPlan plan = planFolderUpload(
        entries: <LocalUploadEntry>[
          entry('子目录/a.txt'),
          entry('子目录/b.txt'),
        ],
        basePath: '/',
        folderName: '相册',
      );

      expect(plan.directories, <String>['/相册', '/相册/子目录']);
      expect(plan.files, hasLength(2));
    });

    test('目录名为空时直接上传到当前目录', () {
      final FolderUploadPlan plan = planFolderUpload(
        entries: <LocalUploadEntry>[entry('a.txt')],
        basePath: '/素材',
        folderName: '  ',
      );

      expect(plan.directories, <String>['/素材']);
      expect(plan.files.single.targetPath, '/素材');
    });

    test('目标就是根目录时不创建目录', () {
      final FolderUploadPlan plan = planFolderUpload(
        entries: <LocalUploadEntry>[entry('a.txt')],
        basePath: '/',
        folderName: '',
      );

      expect(plan.directories, isEmpty);
      expect(plan.files.single.targetPath, '/');
    });
  });

  group('创建目录接口', () {
    test('提交路径并解析返回的目录对象', () async {
      final ApiService api = ApiService(prefs);
      late RequestOptions captured;
      api.useHttpClientAdapter(
        MockAdapter((RequestOptions options) async {
          captured = options;
          return jsonBody(<String, Object>{
            'resource': dirJson('d1', '海报', '/素材/海报'),
            'created': <String>['/素材/海报'],
          }, 201);
        }),
      );

      final Resource created = await api.createDirectory('/素材/海报');

      expect(captured.method, 'POST');
      expect(captured.path, '/api/resources/directories');
      expect(captured.data, <String, dynamic>{'path': '/素材/海报'});
      expect(created.isDir, isTrue);
      expect(created.path, '/素材/海报');
    });

    test('服务端拒绝时抛出中文文案', () async {
      final ApiService api = ApiService(prefs);
      api.useHttpClientAdapter(
        MockAdapter((RequestOptions options) async {
          return jsonBody(<String, Object>{'error': '路径不能包含 ..'}, 400);
        }),
      );

      await expectLater(
        api.createDirectory('/素材/../etc'),
        throwsA(
          isA<ApiException>().having((ApiException e) => e.message, 'message', '路径不能包含 ..'),
        ),
      );
    });
  });

  group('服务端目录遍历', () {
    /// 根目录一页、子目录一页，根目录带分页游标。
    ApiService buildApi() {
      final ApiService api = ApiService(prefs);
      api.useHttpClientAdapter(
        MockAdapter((RequestOptions options) async {
          final Map<String, dynamic> query = options.queryParameters;
          final String path = query['path'] as String;
          final Object? cursor = query['cursor'];

          if (path == '/素材' && cursor == null) {
            return jsonBody(<String, Object>{
              'items': <Object>[
                fileJson('f1', 'a.txt', '/素材/a.txt'),
                dirJson('d1', '子目录', '/素材/子目录'),
              ],
              'next_cursor': 'c1',
              'has_more': true,
              'total': 3,
            }, 200);
          }
          if (path == '/素材') {
            return jsonBody(<String, Object?>{
              'items': <Object>[fileJson('f2', 'b.txt', '/素材/b.txt')],
              'next_cursor': null,
              'has_more': false,
              'total': 3,
            }, 200);
          }
          if (path == '/素材/子目录') {
            return jsonBody(<String, Object?>{
              'items': <Object>[fileJson('f3', 'c.txt', '/素材/子目录/c.txt')],
              'next_cursor': null,
              'has_more': false,
              'total': 1,
            }, 200);
          }
          return jsonBody(<String, Object>{'error': '未预期的路径 $path'}, 400);
        }),
      );
      return api;
    }

    test('翻页并递归子目录', () async {
      final ApiService api = buildApi();
      final Resource directory = Resource.fromJson(dirJson('d0', '素材', '/素材'));

      final List<RemoteFile> files = await collectRemoteFiles(api, directory);

      expect(files.map((RemoteFile f) => f.resource.name).toList(), <String>['a.txt', 'b.txt', 'c.txt']);
      expect(files.map((RemoteFile f) => f.relativeDir).toList(), <String>['素材', '素材', '素材/子目录']);
    });

    test('整目录下载保留结构并统计结果', () async {
      final ApiService api = buildApi();
      final Resource directory = Resource.fromJson(dirJson('d0', '素材', '/素材'));
      final FakeDownloadDirectory target = FakeDownloadDirectory();

      final DirectoryDownloadSummary summary = await downloadDirectory(
        api: api,
        directory: directory,
        target: target,
      );

      expect(summary.total, 3);
      expect(summary.files, 3);
      expect(summary.failed, isEmpty);
      expect(summary.canceled, isFalse);
      expect(target.saved.map((({String relativeDir, String fileName, String mime}) e) => e.relativeDir).toList(),
          <String>['素材', '素材', '素材/子目录']);
      expect(target.saved.first.mime, 'text/plain');
    });

    test('单个文件失败不影响其余文件', () async {
      final ApiService api = buildApi();
      final Resource directory = Resource.fromJson(dirJson('d0', '素材', '/素材'));
      final FakeDownloadDirectory target = FakeDownloadDirectory(failNames: <String>{'b.txt'});

      final DirectoryDownloadSummary summary = await downloadDirectory(
        api: api,
        directory: directory,
        target: target,
      );

      expect(summary.files, 2);
      expect(summary.failed, <String>['b.txt']);
      expect(summary.canceled, isFalse);
    });

    test('已取消的令牌不再下载任何文件', () async {
      final ApiService api = buildApi();
      final Resource directory = Resource.fromJson(dirJson('d0', '素材', '/素材'));
      final FakeDownloadDirectory target = FakeDownloadDirectory();
      final CancelToken token = CancelToken()..cancel('用户取消');

      final DirectoryDownloadSummary summary = await downloadDirectory(
        api: api,
        directory: directory,
        target: target,
        cancelToken: token,
      );

      expect(summary.canceled, isTrue);
      expect(summary.files, 0);
      expect(target.saved, isEmpty);
    });
  });
}
