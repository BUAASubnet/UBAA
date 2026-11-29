part of 'ubaa_app_host.dart';

/// 选择要提交给 SPOC 的本机文件。
///
/// 与云盘共用系统文件选择器；选中后只交付路径和名称，大小与扩展名由
/// Core 在准备阶段复核。读取失败时释放原生句柄。
extension _SpocSubmitFilePicker on _UbaaAppHostState {
  Future<SpocSubmitFile?> _pickSpocSubmitFile() async {
    final selected = await widget.bhpanFilePicker.pick();
    if (selected == null) return null;
    return SpocSubmitFile(path: selected.path, name: selected.name);
  }
}
