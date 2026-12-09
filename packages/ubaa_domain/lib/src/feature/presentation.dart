/// 仅含已公开业务 DTO 的展示投影，不承载写入资格或上游材料。
library;

import 'presentation/bykc_models.dart';
import 'presentation/cgyy_models.dart';
import 'presentation/libbook_models.dart';
import 'spoc_files.dart';

export 'presentation/bykc_models.dart';
export 'presentation/cgyy_models.dart';
export 'presentation/libbook_models.dart';

part 'presentation/schedule.dart';
part 'presentation/exam.dart';
part 'presentation/grade.dart';
part 'presentation/classroom.dart';
part 'presentation/assignment.dart';
part 'presentation/signin.dart';
part 'presentation/evaluation.dart';
part 'presentation/libbook.dart';
part 'presentation/cgyy.dart';
part 'presentation/bykc.dart';
part 'presentation/ygdk.dart';

sealed class FeaturePresentation {
  const FeaturePresentation();
}
