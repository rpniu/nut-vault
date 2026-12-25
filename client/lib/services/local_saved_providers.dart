import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'local_saved_service.dart';

final Provider<LocalSavedService> localSavedServiceProvider = Provider<LocalSavedService>(
  (Ref ref) => const LocalSavedService(),
);

/// 应用私有目录内已保存资源的响应式列表。
class LocalSavedNotifier extends AsyncNotifier<List<SavedResource>> {
  @override
  Future<List<SavedResource>> build() {
    return ref.read(localSavedServiceProvider).listSaved();
  }

  Future<void> refresh() async {
    if (!state.hasValue) {
      state = const AsyncValue<List<SavedResource>>.loading();
    }
    state = await AsyncValue.guard(
      () => ref.read(localSavedServiceProvider).listSaved(),
    );
  }

  Future<void> deleteIds(List<String> ids) async {
    await ref.read(localSavedServiceProvider).deleteByIds(ids);
    await refresh();
  }
}

final AsyncNotifierProvider<LocalSavedNotifier, List<SavedResource>> localSavedProvider =
    AsyncNotifierProvider<LocalSavedNotifier, List<SavedResource>>(LocalSavedNotifier.new);
