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
