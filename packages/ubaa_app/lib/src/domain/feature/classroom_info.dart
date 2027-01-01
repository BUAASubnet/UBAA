import 'package:ubaa_bindings/ubaa_bindings.dart' show ClassroomInfo;

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        BridgeClassroomFloor,
        BridgeClassroomQuery,
        ClassroomCourseSession,
        ClassroomDetail,
        ClassroomInfo;

extension ClassroomInfoX on ClassroomInfo {
  /// 冻结节次为逗号分隔令牌；保持顺序，不把缺失/非法文本转换为数字。
  List<String> get sectionTokens => List<String>.unmodifiable(
    availableSections
        .split(',')
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty),
  );
}
