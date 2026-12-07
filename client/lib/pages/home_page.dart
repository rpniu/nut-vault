import 'package:flutter/material.dart';

/// 首页占位。
///
/// 登录流程、目录浏览与预览在后续任务卡接入，这里只用于验证骨架可运行。
class HomePage extends StatelessWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(title: const Text('NutVault')),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.inventory_2_outlined, size: 56, color: scheme.primary),
              const SizedBox(height: 16),
              Text('骨架已就绪', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              Text(
                '登录、目录浏览与预览将在后续任务卡接入。',
                textAlign: TextAlign.center,
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
