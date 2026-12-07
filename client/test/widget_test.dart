import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nutvault/main.dart';

void main() {
  testWidgets('首页显示骨架占位', (WidgetTester tester) async {
    await tester.pumpWidget(const ProviderScope(child: NutVaultApp()));

    expect(find.text('NutVault'), findsOneWidget);
    expect(find.text('骨架已就绪'), findsOneWidget);
    expect(find.byType(AppBar), findsOneWidget);
  });
}
