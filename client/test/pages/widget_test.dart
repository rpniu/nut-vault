import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nutvault/core/prefs.dart';
import 'package:nutvault/main.dart';
import 'package:nutvault/pages/browser_page.dart';
import 'package:nutvault/services/api_service.dart';
import 'package:nutvault/services/providers.dart';
import 'package:nutvault/widgets/center_tip.dart';

import '../support/mock_api.dart';

/// 推进若干帧，等待启动检查与异步登录完成。
Future<void> pumpFrames(WidgetTester tester) async {
  await tester.pump();
  for (int i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  testWidgets('无登录态时进入登录页', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [prefsProvider.overrideWithValue(prefs)],
        child: const NutVaultApp(),
      ),
    );
    await pumpFrames(tester);

    expect(find.text('连接你的素材库'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '登录'), findsOneWidget);
  });

  testWidgets('登录成功后进入首页', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final ApiService api = ApiService(prefs);
    api.useHttpClientAdapter(
      MockAdapter((options) async {
        if (options.path == '/api/auth/login') return jsonBody(tokenPayload(), 200);
        if (options.path == '/api/resources') {
          return jsonBody(<String, Object?>{
            'items': <Object>[],
            'next_cursor': null,
            'has_more': false,
            'total': 0,
          }, 200);
        }
        return jsonBody(<String, Object?>{'error': 'unexpected'}, 404);
      }),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          prefsProvider.overrideWithValue(prefs),
          apiServiceProvider.overrideWithValue(api),
        ],
        child: const NutVaultApp(),
      ),
    );
    await pumpFrames(tester);

    // 登录页有三个输入框：地址、用户名、密码；地址已预填。
    await tester.enterText(find.byType(TextField).at(1), 'admin');
    await tester.enterText(find.byType(TextField).at(2), 'secret');
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await pumpFrames(tester);

    expect(find.byType(BrowserPage), findsOneWidget);
    expect(find.text('根目录'), findsWidgets);
  });

  testWidgets('登录失败显示服务端文案', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final ApiService api = ApiService(prefs);
    api.useHttpClientAdapter(
      MockAdapter((options) async {
        return jsonBody(<String, Object?>{'error': '用户名或密码错误'}, 401);
      }),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          prefsProvider.overrideWithValue(prefs),
          apiServiceProvider.overrideWithValue(api),
        ],
        child: const NutVaultApp(),
      ),
    );
    await pumpFrames(tester);

    await tester.enterText(find.byType(TextField).at(1), 'admin');
    await tester.enterText(find.byType(TextField).at(2), 'wrong');
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await pumpFrames(tester);

    expect(find.text('用户名或密码错误'), findsOneWidget);
  });

  testWidgets('登录页测试连接使用居中提示并在定时后消失', (WidgetTester tester) async {
    final Prefs prefs = await buildTestPrefs();
    final ApiService api = ApiService(prefs);
    api.useHttpClientAdapter(
      MockAdapter((options) async {
        if (options.path == '/api/health') {
          return jsonBody(<String, Object?>{
            'status': 'ok',
            'resource_count': 42,
            'pending_count': 0,
          }, 200);
        }
        return jsonBody(<String, Object?>{'error': 'unexpected'}, 404);
      }),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          prefsProvider.overrideWithValue(prefs),
          apiServiceProvider.overrideWithValue(api),
        ],
        child: const NutVaultApp(),
      ),
    );
    await pumpFrames(tester);

    await tester.tap(find.widgetWithText(TextButton, '测试连接'));
    await pumpFrames(tester);

    final Finder tipFinder = find.byType(CenterTip);
    expect(tipFinder, findsOneWidget);
    expect(find.text('连接成功：资源 42 个'), findsOneWidget);

    final Size screenSize = tester.getSize(find.byType(Scaffold));
    final Offset tipCenter = tester.getCenter(tipFinder);
    expect((tipCenter.dx - screenSize.width / 2).abs(), lessThan(2));
    expect((tipCenter.dy - screenSize.height / 2).abs(), lessThan(2));

    await tester.pump(const Duration(milliseconds: 2700));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byType(CenterTip), findsNothing);
  });

  testWidgets('showCenterTip 在顶层居中展示并支持手动关闭', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) {
              return TextButton(
                onPressed: () => showCenterTip(
                  context,
                  '操作已完成',
                  type: CenterTipType.info,
                ),
                child: const Text('触发'),
              );
            },
          ),
        ),
      ),
    );

    await tester.tap(find.text('触发'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));

    final Finder tipFinder = find.byType(CenterTip);
    expect(tipFinder, findsOneWidget);
    expect(find.text('操作已完成'), findsOneWidget);

    final Size screenSize = tester.getSize(find.byType(Scaffold));
    final Offset tipCenter = tester.getCenter(tipFinder);
    expect((tipCenter.dx - screenSize.width / 2).abs(), lessThan(2));
    expect((tipCenter.dy - screenSize.height / 2).abs(), lessThan(2));

    dismissCenterTip();
    await tester.pump();
    expect(find.byType(CenterTip), findsNothing);
  });

  test('主题模式持久化', () async {
    final Prefs prefs = await buildTestPrefs();
    expect(prefs.themeMode, ThemeMode.system);

    await prefs.setThemeMode(ThemeMode.dark);
    expect(prefs.themeMode, ThemeMode.dark);

    await prefs.setThemeMode(ThemeMode.light);
    expect(prefs.themeMode, ThemeMode.light);
  });
}
