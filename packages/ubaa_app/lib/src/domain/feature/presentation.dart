/// 仅含已公开业务 DTO 的展示投影，不承载写入资格或上游材料。
library;

part 'presentation/schedule.dart';

sealed class FeaturePresentation {
  const FeaturePresentation();
}
