import '../../write_callbacks.dart'
    show SpocSubmitFilePicker, SpocSubmitPreparer;
import 'spoc_classroom_access.dart';
import 'spoc_files_access.dart';

/// 宿主提供的 SPOC 文件、课堂与作业提交能力。
final class AssignmentDetailAccess {
  const AssignmentDetailAccess({
    this.files,
    this.classroom,
    this.prepare,
    this.pickFile,
  });

  final SpocFilesAccess? files;
  final SpocClassroomAccess? classroom;
  final SpocSubmitPreparer? prepare;
  final SpocSubmitFilePicker? pickFile;
}
