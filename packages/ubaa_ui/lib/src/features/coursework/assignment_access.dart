import '../../write_callbacks.dart'
    show SpocSubmitExecutor, SpocSubmitFilePicker;
import 'spoc_classroom_access.dart';
import 'spoc_files_access.dart';

/// 宿主提供的 SPOC 文件、课堂与作业提交能力。
final class AssignmentDetailAccess {
  const AssignmentDetailAccess({
    this.files,
    this.classroom,
    this.submit,
    this.pickFile,
  });

  final SpocFilesAccess? files;
  final SpocClassroomAccess? classroom;
  final SpocSubmitExecutor? submit;
  final SpocSubmitFilePicker? pickFile;
}
