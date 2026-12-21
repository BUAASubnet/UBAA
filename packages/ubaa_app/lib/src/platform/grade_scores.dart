import 'package:ubaa_app/domain.dart';

abstract interface class GradeScoreStore {
  /// 保存本次完整观察，返回同账号、路线、学期的原基线。
  Future<GradeScoreBaseline?> update(
    String account,
    ConnectionMode route,
    GradeScoreBaseline value,
  );
  Future<void> clearAccount(String account);
}
