import 'package:ubaa_domain/ubaa_domain.dart';

final class BykcFilterPreferences {
  BykcCourseFilters value = const BykcCourseFilters.defaults();
  String? error;
  int _revision = 0;

  void reset() {
    value = const BykcCourseFilters.defaults();
    error = null;
    _revision++;
  }

  void bumpRevision() => _revision++;

  Future<void> load({
    required Future<BykcCourseFilters?> Function()? reader,
    required bool Function() isCurrentAccount,
    required void Function() notify,
  }) async {
    if (reader == null) return;
    final revision = _revision;
    bool current() => isCurrentAccount() && revision == _revision;
    try {
      final loaded = await reader();
      if (current()) {
        value = loaded ?? const BykcCourseFilters.defaults();
        error = null;
        notify();
      }
    } on Object {
      if (current()) {
        value = const BykcCourseFilters.defaults();
        error = '博雅筛选读取失败，已恢复默认选择。';
        notify();
      }
    }
  }

  Future<void> save({
    required BykcCourseFilters next,
    required Future<void> Function(BykcCourseFilters)? writer,
    required bool Function() isCurrentAccount,
    required void Function() notify,
  }) async {
    final revision = ++_revision;
    // 选择立即生效；持久化失败也不能撤销用户正在使用的筛选。
    value = next;
    error = null;
    notify();
    if (writer == null) return;
    try {
      await writer(next);
    } on Object {
      if (isCurrentAccount() && revision == _revision) {
        error = '筛选已生效，但未能保存，下次打开可能恢复原选择。';
        notify();
      }
    }
  }
}
