import 'package:ubaa_app/domain.dart';

import 'infrastructure/preferences.dart';

abstract interface class GradeScoreStore implements AccountScopedStore {
  /// 保存本次完整观察，返回同账号、路线、学期的原基线。
  Future<GradeScoreBaseline?> update(
    String account,
    ConnectionMode route,
    GradeScoreBaseline value,
  );
}
