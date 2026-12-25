import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app_info_provider.dart';
import 'providers.dart';
import 'update_service.dart';

/// 全局应用更新状态。
///
/// 下载任务由 Riverpod 全局持有而非绑定在 `SettingsPage` 生命周期上，
/// 离开设置页不会中断下载，进度由悬浮提示条持续展示。
class UpdateState {
  const UpdateState({
    this.checking = false,
    this.downloading = false,
    this.progress = 0,
    this.result,
    this.message,
    this.savedPath,
    this.error = false,
    this.bannerVisible = false,
    this.hasCheckedSilently = false,
  });

  final bool checking;
  final bool downloading;
  final double progress;
  final UpdateCheckResult? result;
  final String? message;
  final String? savedPath;
  final bool error;

  /// 是否在全局悬浮条中展示更新/进度/完成提示。
  final bool bannerVisible;

  /// 本次进程启动是否已执行过静默检查。
  final bool hasCheckedSilently;

  UpdateState copyWith({
    bool? checking,
    bool? downloading,
    double? progress,
    UpdateCheckResult? result,
    bool clearResult = false,
    String? message,
    bool clearMessage = false,
    String? savedPath,
    bool clearSavedPath = false,
    bool? error,
    bool? bannerVisible,
    bool? hasCheckedSilently,
  }) {
    return UpdateState(
      checking: checking ?? this.checking,
      downloading: downloading ?? this.downloading,
      progress: progress ?? this.progress,
      result: clearResult ? null : (result ?? this.result),
      message: clearMessage ? null : (message ?? this.message),
      savedPath: clearSavedPath ? null : (savedPath ?? this.savedPath),
      error: error ?? this.error,
      bannerVisible: bannerVisible ?? this.bannerVisible,
      hasCheckedSilently: hasCheckedSilently ?? this.hasCheckedSilently,
    );
  }
}

/// 忽略的版本号状态（驱动 UI 刷新）。
class IgnoredUpdateVersionNotifier extends Notifier<String?> {
  @override
  String? build() => ref.read(prefsProvider).ignoredUpdateVersion;

  Future<void> setIgnored(String? version) async {
    await ref.read(prefsProvider).setIgnoredUpdateVersion(version);
    state = ref.read(prefsProvider).ignoredUpdateVersion;
  }
}

final NotifierProvider<IgnoredUpdateVersionNotifier, String?> ignoredUpdateVersionProvider =
    NotifierProvider<IgnoredUpdateVersionNotifier, String?>(IgnoredUpdateVersionNotifier.new);

final Provider<UpdateService> updateServiceProvider = Provider<UpdateService>(
  (Ref ref) => UpdateService(currentVersion: ref.watch(appInfoProvider).version),
);

class UpdateController extends Notifier<UpdateState> {
  CancelToken? _downloadCancel;

  @override
  UpdateState build() {
    ref.onDispose(() {
      _downloadCancel?.cancel();
      _downloadCancel = null;
    });
    return const UpdateState();
  }

  /// 应用启动后的静默检查：忽略网络错误与用户已忽略的版本，不打扰用户。
  Future<void> checkSilently() async {
    if (state.hasCheckedSilently || state.checking || state.downloading) return;
    state = state.copyWith(hasCheckedSilently: true);

    final UpdateService service = ref.read(updateServiceProvider);
    await service.cleanupResidualFiles();

    try {
      final UpdateCheckResult result = await service.checkForUpdate();
      final String? ignored = ref.read(ignoredUpdateVersionProvider);
      if (!result.hasUpdate) {
        state = state.copyWith(result: result);
        return;
      }
      if (ignored != null && normalizeVersion(ignored) == result.release.version) {
        // 用户已跳过该版本，静默检查不弹窗提示；在设置页仍可手动查看。
        state = state.copyWith(result: result, bannerVisible: false);
        return;
      }
      state = state.copyWith(
        result: result,
        bannerVisible: true,
        clearMessage: true,
        clearSavedPath: true,
        error: false,
      );
    } on UpdateException {
      // 静默检查失败时不弹窗、不报错。
    } on Object {
      // 忽略意外异常，保证启动流程稳定。
    }
  }

  /// 设置页手动触发检查更新。
  Future<void> checkManually() async {
    if (state.checking || state.downloading) return;
    state = state.copyWith(
      checking: true,
      clearMessage: true,
      clearSavedPath: true,
      error: false,
    );
    try {
      final UpdateCheckResult result = await ref.read(updateServiceProvider).checkForUpdate();
      String? message;
      if (!result.hasUpdate) {
        message = '当前已是最新版本';
      } else if (result.asset == null) {
        message = '发现新版本 v${result.release.version}，但未找到当前平台的安装包';
      }
      state = state.copyWith(
        checking: false,
        result: result,
        message: message,
        error: false,
        bannerVisible: result.hasUpdate ? state.bannerVisible : false,
      );
    } on UpdateException catch (err) {
      state = state.copyWith(
        checking: false,
        message: err.message,
        error: true,
      );
    }
  }

  /// 后台下载更新包，不阻塞页面交互。
  Future<void> startDownload() async {
    final UpdateCheckResult? check = state.result;
    final ReleaseAsset? asset = check?.asset;
    if (asset == null || state.downloading) return;

    final CancelToken token = CancelToken();
    _downloadCancel = token;
    state = state.copyWith(
      downloading: true,
      progress: 0,
      clearMessage: true,
      clearSavedPath: true,
      error: false,
      bannerVisible: true,
    );

    try {
      final String? saved = await ref.read(updateServiceProvider).downloadAsset(
        asset,
        checksumAsset: check?.checksumAsset,
        cancelToken: token,
        onProgress: (int received, int total) {
          if (total <= 0 || !state.downloading) return;
          state = state.copyWith(progress: (received / total).clamp(0.0, 1.0));
        },
      );
      if (saved == null) {
        state = state.copyWith(
          downloading: false,
          progress: 0,
          message: '已取消下载',
          error: false,
        );
      } else {
        state = state.copyWith(
          downloading: false,
          progress: 1,
          savedPath: saved,
          message: '安装包已保存并通过校验，可一键打开',
          error: false,
          bannerVisible: true,
        );
      }
    } on UpdateException catch (err) {
      state = state.copyWith(
        downloading: false,
        progress: 0,
        message: err.message,
        error: true,
        bannerVisible: true,
      );
    } finally {
      _downloadCancel = null;
    }
  }

  /// 取消当前下载，底层 `UpdateService.downloadAsset` 会自动删除 `.part` 残留文件。
  void cancelDownload() {
    _downloadCancel?.cancel();
  }

  /// 忽略/跳过指定版本，静默检查将不再提醒该版本。
  Future<void> ignoreVersion(String version) async {
    await ref.read(ignoredUpdateVersionProvider.notifier).setIgnored(normalizeVersion(version));
    state = state.copyWith(bannerVisible: false);
  }

  /// 取消忽略版本。
  Future<void> clearIgnoredVersion() async {
    await ref.read(ignoredUpdateVersionProvider.notifier).setIgnored(null);
  }

  /// 暂时隐藏悬浮提示条（不取消正在进行的下载）。
  void dismissBanner() {
    state = state.copyWith(bannerVisible: false);
  }

  /// 唤起系统文件管理器打开已保存的安装包所在位置。
  Future<bool> openSavedLocation() async {
    final String? path = state.savedPath;
    if (path == null || path.isEmpty) return false;
    return openDownloadedLocation(path);
  }
}

final NotifierProvider<UpdateController, UpdateState> updateControllerProvider =
    NotifierProvider<UpdateController, UpdateState>(UpdateController.new);
