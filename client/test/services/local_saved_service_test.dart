import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nutvault/models/resource.dart';
import 'package:nutvault/services/local_saved_service.dart';

import '../support/mock_api.dart';

void main() {
  test('保存到应用私有目录、列出并删除', () async {
    final Directory tempDir = await Directory.systemTemp.createTemp('nutvault_saved_test_');
    addTearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    final Dio dio = Dio();
    dio.httpClientAdapter = MockAdapter((RequestOptions options) async {
      return ResponseBody.fromString('hello-private-world', 200, headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>['text/plain'],
      });
    });

    final LocalSavedService service = LocalSavedService(baseDirOverride: tempDir.path);
    const Resource resource = Resource(
      id: 'res-1',
      type: 'file',
      kind: 'text',
      name: 'note.txt',
      path: '/notes/note.txt',
      parentPath: '/notes',
    );

    final SavedResource saved = await service.saveFromNetwork(
      dio: dio,
      url: 'mock://res-1',
      resource: resource,
      mime: 'text/plain',
    );

    expect(saved.id, 'res-1');
    expect(saved.name, 'note.txt');
    expect(saved.size, 'hello-private-world'.length);

    final List<SavedResource> list = await service.listSaved();
    expect(list.length, 1);
    expect(list.first.id, 'res-1');

    final String? localPath = await service.resolveLocalPath(saved);
    expect(localPath, isNotNull);
    expect(await File(localPath!).readAsString(), 'hello-private-world');

    await service.deleteByIds(<String>['res-1']);
    expect(await service.listSaved(), isEmpty);
    expect(await File(localPath).exists(), isFalse);
  });
}
