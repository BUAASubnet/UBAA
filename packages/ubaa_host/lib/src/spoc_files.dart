import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

/// 选择要提交给 SPOC 的本机文件。
///
/// 与云盘共用系统文件选择器；选中后只交付路径和名称，大小与扩展名由
/// Core 在准备阶段复核。读取失败时释放原生句柄。
Future<SpocSubmitFile?> pickSpocSubmitFile(BhpanFilePicker picker) async {
  final selected = await picker.pick();
  if (selected == null) return null;
  return SpocSubmitFile(
    path: selected.path,
    name: selected.name,
    release: selected.release,
  );
}

/// 课件与课堂 PDF 在系统选择器、下载和交付之间保持同一账号。
final class CourseFileSaver implements BhpanFileSaver {
  const CourseFileSaver(this.saver, this.isOwner);
  final BhpanFileSaver saver;
  final bool Function() isOwner;

  @override
  Future<BhpanDownloadDestination?> select(
    String name,
    bool Function() current,
  ) async {
    bool active() => isOwner() && current();
    if (!active()) return null;
    final selected = await saver.selectCourseFile(name, active);
    if (selected == null) return null;
    if (!active()) {
      await selected.discard();
      return null;
    }
    return _CourseDestination(selected, active);
  }
}

final class _CourseDestination implements BhpanDownloadDestination {
  const _CourseDestination(this.selected, this.active);
  final BhpanDownloadDestination selected;
  final bool Function() active;
  @override
  String get path => selected.path;
  @override
  bool get overwrite => selected.overwrite;
  @override
  Future<void> discard() => selected.discard();
  @override
  Future<void> deliver(bool Function() current) async {
    bool valid() => active() && current();
    if (!valid()) {
      throw const UiError(
        code: UbaaErrorCode.operationConflict,
        title: '账号已变化',
        message: '已停止交付文件。',
      );
    }
    await selected.deliver(valid);
    // 成功后也要清理暂存目录。失败时由原下载流程回收授权。
    try {
      await discard();
    } on Object {
      // 已交付，不能把清理错误当成保存失败。
    }
  }
}
