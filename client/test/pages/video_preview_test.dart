import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nutvault/core/prefs.dart';
import 'package:nutvault/models/resource.dart';
import 'package:nutvault/services/api_service.dart';
import 'package:nutvault/services/playback_service.dart';
import 'package:nutvault/services/preview_source.dart';
import 'package:nutvault/services/providers.dart';
import 'package:nutvault/widgets/preview/video_preview.dart';
import 'package:video_player/video_player.dart';

import '../support/mock_api.dart';

/// 记录调用参数的播放平台替身。
///
/// 控制器用真实的 VideoPlayerController：测试环境没有平台播放器实现，
/// initialize() 会抛 MissingPluginException，正好覆盖失败分支。
class FakePlaybackPlatform implements PlaybackPlatform {
  FakePlaybackPlatform({
    this.streaming = true,
    this.streamingError,
    this.downloadError,
    this.hangDownload = false,
  });

  final bool streaming;
  final Object? streamingError;
  final Object? downloadError;

  /// 为 true 时下载一直不返回，用于验证进度与取消。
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
    if (streamingError != null) throw streamingError!;
    return _prepared();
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
    if (downloadError != null) throw downloadError!;
    if (hangDownload) return _pending.future;
    return _prepared();
  }

  @override
  Future<PreparedPlayback> prepareLocalFile(String path) async {
    localPath = path;
    return _prepared();
  }

  PreparedPlayback _prepared() {
    final VideoPlayerController controller = _FakeController();
    return PreparedPlayback(
      controller: controller,
      release: () async {
        released++;
        await controller.dispose();
      },
    );
  }
}

/// 初始化立即失败的控制器，模拟测试环境没有平台播放器实现。
class _FakeController extends VideoPlayerController {
  _FakeController() : super.networkUrl(Uri.parse('http://localhost:8080/x.mp4'));

  @override
  Future<void> initialize() async => throw StateError('没有平台播放器');

  @override
  Future<void> play() async {}
}

Resource makeVideo() {
  return Resource(
    id: 'v1',
    type: 'file',
    name: 'clip.mp4',
    path: '/clip.mp4',
    parentPath: '/',
    kind: 'video',
    size: 2048,
  );
}

Future<Prefs> buildLoggedInPrefs() async {
  final Prefs prefs = await buildTestPrefs();
  await prefs.saveSession(
    const AuthTokens(accessToken: 'token-1', refreshToken: 'refresh-1'),
  );
  return prefs;
}

Future<void> pumpVideo(
  WidgetTester tester,
  ApiService api,
  Prefs prefs,
  FakePlaybackPlatform platform, {
  bool autoPlay = false,
  PreviewSource? source,
}) async {
  final Resource resource = makeVideo();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        prefsProvider.overrideWithValue(prefs),
        apiServiceProvider.overrideWithValue(api),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: VideoPreview(
            resource: resource,
            source: source ??
                CloudPreviewSource(api: api, resource: resource, token: prefs.accessToken),
            platform: platform,
            autoPlay: autoPlay,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('进入后提供直接播放与下载后播放两个入口', (WidgetTester tester) async {
    final Prefs prefs = await buildLoggedInPrefs();
    final ApiService api = ApiService(prefs);
    final FakePlaybackPlatform platform = FakePlaybackPlatform();

    await pumpVideo(tester, api, prefs, platform);

    expect(find.text('直接播放'), findsOneWidget);
    expect(find.text('下载后播放'), findsOneWidget);
    expect(find.text('clip.mp4'), findsOneWidget);
    // 未选择播放方式前不应创建播放源。
    expect(platform.streamingUri, isNull);
    expect(platform.downloadPath, isNull);
  });

  testWidgets('流式不可用时禁用直接播放并说明原因', (WidgetTester tester) async {
    final Prefs prefs = await buildLoggedInPrefs();
    final ApiService api = ApiService(prefs);
    final FakePlaybackPlatform platform = FakePlaybackPlatform(streaming: false);

    await pumpVideo(tester, api, prefs, platform);

    final FilledButton button = tester.widget<FilledButton>(find.byType(FilledButton));
    expect(button.onPressed, isNull);
    expect(find.textContaining('浏览器无法为视频请求携带鉴权头'), findsOneWidget);
  });

  testWidgets('直接播放把地址与鉴权头交给播放后端', (WidgetTester tester) async {
    final Prefs prefs = await buildLoggedInPrefs();
    final ApiService api = ApiService(prefs);
    final FakePlaybackPlatform platform = FakePlaybackPlatform();

    await pumpVideo(tester, api, prefs, platform);
    await tester.tap(find.text('直接播放'));
    await tester.pump();

    expect(platform.streamingUri.toString(), 'http://localhost:8080/api/resources/v1/file');
    expect(platform.streamingHeaders?['Authorization'], 'Bearer token-1');
    // 测试环境没有平台播放器，初始化失败后应释放播放源并给出提示。
    expect(find.textContaining('视频无法播放'), findsOneWidget);
    expect(platform.released, 1);
  });

  testWidgets('下载后播放显示进度并可取消', (WidgetTester tester) async {
    final Prefs prefs = await buildLoggedInPrefs();
    final ApiService api = ApiService(prefs);
    final FakePlaybackPlatform platform = FakePlaybackPlatform(hangDownload: true);

    await pumpVideo(tester, api, prefs, platform);
    await tester.tap(find.text('下载后播放'));
    await tester.pump();

    expect(platform.downloadPath, '/api/resources/v1/file');
    expect(platform.downloadName, 'clip.mp4');
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pump();

    expect(platform.downloadToken?.isCancelled, isTrue);
  });

  testWidgets('下载被取消后给出提示并可重新选择', (WidgetTester tester) async {
    final Prefs prefs = await buildLoggedInPrefs();
    final ApiService api = ApiService(prefs);
    final FakePlaybackPlatform platform = FakePlaybackPlatform(
      downloadError: DioException(
        requestOptions: RequestOptions(path: '/api/resources/v1/file'),
        type: DioExceptionType.cancel,
      ),
    );

    await pumpVideo(tester, api, prefs, platform);
    await tester.tap(find.text('下载后播放'));
    await tester.pump();

    expect(find.text('已取消下载'), findsOneWidget);
    expect(find.text('直接播放'), findsOneWidget);
  });

  testWidgets('下载失败时显示原因', (WidgetTester tester) async {
    final Prefs prefs = await buildLoggedInPrefs();
    final ApiService api = ApiService(prefs);
    final FakePlaybackPlatform platform = FakePlaybackPlatform(
      downloadError: ApiException('磁盘空间不足', statusCode: 507),
    );

    await pumpVideo(tester, api, prefs, platform);
    await tester.tap(find.text('下载后播放'));
    await tester.pump();

    expect(find.textContaining('下载失败'), findsOneWidget);
  });

  testWidgets('本地视频直接读本地路径，只提供播放入口', (WidgetTester tester) async {
    final Prefs prefs = await buildLoggedInPrefs();
    final ApiService api = ApiService(prefs);
    final FakePlaybackPlatform platform = FakePlaybackPlatform(streaming: false);
    // widget 测试跑在 FakeAsync 里，真实文件 IO 必须放进 tester.runAsync，否则 await 永远不返回。
    late final Directory dir;
    late final File file;
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('nutvault_video');
      file = File('${dir.path}/clip.mp4');
      await file.writeAsBytes(<int>[1, 2, 3, 4]);
    });
    addTearDown(() => dir.delete(recursive: true).ignore());
    final Resource resource = makeVideo();

    await pumpVideo(
      tester,
      api,
      prefs,
      platform,
      source: LocalPreviewSource(resource: resource, path: file.path),
    );
    expect(find.text('直接播放'), findsNothing);
    expect(find.text('下载后播放'), findsNothing);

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

  test('isVideoCompleted 在末尾及 200ms 容差内返回 true', () {
    expect(
      isVideoCompleted(const VideoPlayerValue(duration: Duration.zero, position: Duration.zero)),
      isFalse,
    );
    expect(
      isVideoCompleted(
        const VideoPlayerValue(
          duration: Duration(seconds: 10),
          position: Duration(seconds: 3),
          isInitialized: true,
        ),
      ),
      isFalse,
    );
    expect(
      isVideoCompleted(
        const VideoPlayerValue(
          duration: Duration(seconds: 10),
          position: Duration(milliseconds: 9850),
          isInitialized: true,
        ),
      ),
      isTrue,
    );
    expect(
      isVideoCompleted(
        const VideoPlayerValue(
          duration: Duration(seconds: 10),
          position: Duration(seconds: 10),
          isInitialized: true,
        ),
      ),
      isTrue,
    );
  });

  testWidgets('播放完毕时中央重播按钮可点击触发', (WidgetTester tester) async {
    int tapped = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: VideoCenterReplayButton(
              onTap: () => tapped++,
            ),
          ),
        ),
      ),
    );

    expect(find.byIcon(Icons.replay_rounded), findsOneWidget);
    await tester.tap(find.byType(VideoCenterReplayButton));
    await tester.pump();
    expect(tapped, 1);
  });

  testWidgets('切换 VideoPreview 的 source 时会释放旧播放源', (WidgetTester tester) async {
    final Prefs prefs = await buildLoggedInPrefs();
    final ApiService api = ApiService(prefs);
    final FakePlaybackPlatform platform = FakePlaybackPlatform();
    final Resource resource = makeVideo();
    final CloudPreviewSource sourceA =
        CloudPreviewSource(api: api, resource: resource, token: 't1');
    final CloudPreviewSource sourceB =
        CloudPreviewSource(api: api, resource: resource, token: 't2');

    Widget build(PreviewSource source) {
      return ProviderScope(
        overrides: [
          prefsProvider.overrideWithValue(prefs),
          apiServiceProvider.overrideWithValue(api),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: VideoPreview(
              resource: resource,
              source: source,
              platform: platform,
              autoPlay: true,
            ),
          ),
        ),
      );
    }

    await tester.pumpWidget(build(sourceA));
    await tester.pump();
    expect(platform.streamingHeaders?['Authorization'], 'Bearer t1');

    await tester.pumpWidget(build(sourceB));
    await tester.pump();
    expect(platform.streamingHeaders?['Authorization'], 'Bearer t2');
    expect(platform.released, greaterThanOrEqualTo(2));
  });
}
