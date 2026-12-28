import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nutvault/core/prefs.dart';
import 'package:nutvault/format/display.dart';
import 'package:nutvault/models/resource.dart';
import 'package:nutvault/services/api_service.dart';
import 'package:nutvault/services/playback_service.dart';
import 'package:nutvault/services/preview_source.dart';
import 'package:nutvault/services/providers.dart';
import 'package:nutvault/widgets/preview/audio_preview.dart';
import 'package:video_player/video_player.dart';

import '../support/mock_api.dart';

class _FakeAudioPlatform implements PlaybackPlatform {
  _FakeAudioPlatform({
    this.streaming = true,
    this.hangDownload = false,
  });

  final bool streaming;
  final bool hangDownload;

  Uri? streamingUri;
  Map<String, String>? streamingHeaders;
  String? downloadPath;
  String? downloadName;
  CancelToken? downloadToken;
  String? localPath;
  int released = 0;

  final Completer<PreparedPlayback> _pending = Completer<PreparedPlayback>();

  @override
  bool get streamingSupported => streaming;

  @override
  PreparedPlayback prepareStreaming(Uri uri, {Map<String, String>? headers}) {
    streamingUri = uri;
    streamingHeaders = headers;
    final VideoPlayerController controller = _FakeAudioController();
    return PreparedPlayback(
      controller: controller,
      release: () async {
        released++;
        await controller.dispose();
      },
    );
  }

  @override
  Future<PreparedPlayback> prepareDownloaded(
    Dio dio,
    String path,
    String fileName, {
    ProgressCallback? onProgress,
    CancelToken? cancelToken,
  }) async {
    downloadPath = path;
    downloadName = fileName;
    downloadToken = cancelToken;
    onProgress?.call(512, 1024);
    if (hangDownload) return _pending.future;
    final VideoPlayerController controller = _FakeAudioController();
    return PreparedPlayback(
      controller: controller,
      release: () async {
        released++;
        await controller.dispose();
      },
    );
  }

  @override
  Future<PreparedPlayback> prepareLocalFile(String path) async {
    localPath = path;
    final VideoPlayerController controller = _FakeAudioController();
    return PreparedPlayback(
      controller: controller,
      release: () async {
        released++;
        await controller.dispose();
      },
    );
  }
}

class _FakeAudioController extends VideoPlayerController {
  _FakeAudioController() : super.networkUrl(Uri.parse('http://localhost:8080/a.mp3'));

  @override
  Future<void> initialize() async => throw StateError('没有平台播放器');

  @override
  Future<void> play() async {}
}

Resource _makeAudio() {
  return Resource(
    id: 'a1',
    type: 'file',
    name: 'track.mp3',
    path: '/track.mp3',
    parentPath: '/',
    kind: 'audio',
    size: 4096,
  );
}

Future<Prefs> _buildLoggedInPrefs() async {
  final Prefs prefs = await buildTestPrefs();
  await prefs.saveSession(
    const AuthTokens(accessToken: 'token-audio', refreshToken: 'refresh-audio'),
  );
  return prefs;
}

Future<void> _pumpAudio(
  WidgetTester tester,
  ApiService api,
  Prefs prefs,
  _FakeAudioPlatform platform,
) async {
  final Resource resource = _makeAudio();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        apiServiceProvider.overrideWithValue(api),
        prefsProvider.overrideWithValue(prefs),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: AudioPreview(
            resource: resource,
            source: CloudPreviewSource(api: api, resource: resource, token: prefs.accessToken),
            platform: platform,
          ),
        ),
      ),
    ),
  );
}

void main() {
  test('display helpers return audio label and icon', () {
    expect(kindLabel('audio'), '音频');
    expect(iconForKind('audio'), Icons.audiotrack_rounded);
  });

  testWidgets('streaming sends auth header and handles init failure', (WidgetTester tester) async {
    final Prefs prefs = await _buildLoggedInPrefs();
    final ApiService api = ApiService(prefs);
    final _FakeAudioPlatform platform = _FakeAudioPlatform();

    await _pumpAudio(tester, api, prefs, platform);
    expect(find.text('track.mp3'), findsOneWidget);
    expect(find.text('音频 · 4.0 KB'), findsOneWidget);

    await tester.tap(find.text('直接播放'));
    await tester.pumpAndSettle();

    expect(platform.streamingUri?.path, '/api/resources/a1/file');
    expect(platform.streamingHeaders?['Authorization'], 'Bearer token-audio');
    expect(platform.released, 1);
    expect(find.textContaining('音频无法播放'), findsOneWidget);
  });

  testWidgets('web disables streaming button with hint', (WidgetTester tester) async {
    final Prefs prefs = await _buildLoggedInPrefs();
    final ApiService api = ApiService(prefs);
    final _FakeAudioPlatform platform = _FakeAudioPlatform(streaming: false);

    await _pumpAudio(tester, api, prefs, platform);
    final FilledButton button = tester.widget<FilledButton>(
      find.ancestor(of: find.text('直接播放'), matching: find.byType(FilledButton)),
    );
    expect(button.onPressed, isNull);
    expect(find.textContaining('浏览器播放无法携带鉴权头'), findsOneWidget);
  });

  testWidgets('downloaded playback supports cancel', (WidgetTester tester) async {
    final Prefs prefs = await _buildLoggedInPrefs();
    final ApiService api = ApiService(prefs);
    final _FakeAudioPlatform platform = _FakeAudioPlatform(hangDownload: true);

    await _pumpAudio(tester, api, prefs, platform);
    await tester.tap(find.text('下载后播放'));
    await tester.pump();

    expect(platform.downloadPath, '/api/resources/a1/file');
    expect(platform.downloadName, 'track.mp3');
    expect(find.text('取消'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pump();
    expect(platform.downloadToken?.isCancelled, isTrue);
  });

  testWidgets('本地音频直接读本地路径，不请求接口', (WidgetTester tester) async {
    final Prefs prefs = await _buildLoggedInPrefs();
    final ApiService api = ApiService(prefs);
    final _FakeAudioPlatform platform = _FakeAudioPlatform(streaming: false);
    // widget 测试跑在 FakeAsync 里，真实文件 IO 必须放进 tester.runAsync，否则 await 永远不返回。
    late final Directory dir;
    late final File file;
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('nutvault_audio');
      file = File('${dir.path}/track.mp3');
      await file.writeAsBytes(<int>[1, 2, 3, 4]);
    });
    addTearDown(() => dir.delete(recursive: true).ignore());
    final Resource resource = _makeAudio();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiServiceProvider.overrideWithValue(api),
          prefsProvider.overrideWithValue(prefs),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: AudioPreview(
              resource: resource,
              source: LocalPreviewSource(resource: resource, path: file.path),
              platform: platform,
            ),
          ),
        ),
      ),
    );
    expect(find.text('直接播放'), findsNothing);

    await tester.tap(find.text('播放'));
    await tester.pump();
    // preparePlayback 里的存在性检查是真实文件 IO，需要给真实事件循环时间再刷新。
    for (int round = 0; round < 8; round++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 40));
    }

    expect(platform.localPath, file.path);
    expect(platform.streamingUri, isNull);
    expect(platform.downloadPath, isNull);
  });
}
