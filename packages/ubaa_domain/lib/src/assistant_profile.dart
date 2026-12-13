import '../ai_endpoint.dart';

export '../ai_endpoint.dart' show AiDialect;

/// 按实际查询来源授权。混合查询需要所有涉及类别，例如同时读取课表和本机日程。
enum AiDataCategory {
  calendar('课表与考试'),
  assignments('作业'),
  loans('图书借阅'),
  classrooms('空教室'),
  venues('场馆、座位与研讨室'),
  boya('博雅课程与进度'),
  grades('成绩与 GPA'),
  profile('个人资料摘要'),
  cardBalance('校园卡余额'),
  unreadMail('未读邮件数'),
  network('网费与流量'),
  ihome('iHome 公开诉求与个人互动'),
  exercise('阳光打卡记录与进度'),
  notices('公告摘要'),
  agenda('本机日程与待办'),
  mailBody('校园邮件正文', sensitive: true),
  finance('财务收入', sensitive: true),
  cardTransactions('校园卡消费流水', sensitive: true),
  health('体测与健康', sensitive: true),
  files('云盘与选定文件正文', sensitive: true);

  const AiDataCategory(this.label, {this.sensitive = false});
  final String label;
  final bool sensitive;
}

/// 仅保存长期选择。仅本次放行由任务持有，不进入模型档案。
final class AiProfilePermissions {
  AiProfilePermissions({
    Iterable<AiDataCategory> categories = const [],
    this.automatic = false,
  }) : categories = Set.unmodifiable(categories);

  /// 只在用户同意后创建。落盘保存具体类别，升级时不会自动加入新类别。
  AiProfilePermissions.daily({bool automatic = false})
    : this(
        categories: AiDataCategory.values.where((item) => !item.sensitive),
        automatic: automatic,
      );

  final Set<AiDataCategory> categories;
  final bool automatic;

  bool expands(AiProfilePermissions? previous) =>
      (automatic && previous?.automatic != true) ||
      categories.any((item) => previous?.categories.contains(item) != true);
}

/// 普通模式仅根据实际降级记录选择。只观察到一段文字，并不表示流式失败。
typedef AiProbeRecord = ({
  bool streaming,
  bool tools,
  bool nonStreaming,
  bool? structuredOutput,
});

/// 模型服务的展示配置。密钥只在用户提交设置时传入。
final class AiModelProfile {
  const AiModelProfile({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.model,
    this.fullAccess = false,
    this.campusAccess = false,
    AiDialect? dialect,
    this.permissions,
    this.probe,
  }) : dialectSetting = dialect;
  final String id, name, baseUrl, model;

  /// 仅供旧版单笔办理与校园摘要路径使用，不能用作新任务授权。
  final bool fullAccess, campusAccess;
  final AiDialect? dialectSetting;
  AiDialect get dialect => dialectSetting ?? AiDialect.auto;
  final AiProbeRecord? probe;

  /// null 表示还未决定扩展范围。明确拒绝扩权时保存空权限，保留旧许可。
  final AiProfilePermissions? permissions;
  bool get automatic => permissions?.automatic == true;
  bool allows(AiDataCategory category) =>
      permissions?.categories.contains(category) == true;

  bool requiresConfirmation(AiModelProfile? previous) =>
      previous == null ||
      id.isEmpty ||
      id != previous.id ||
      !sameAiEndpoint(baseUrl, previous.baseUrl) ||
      (fullAccess && !previous.fullAccess) ||
      (campusAccess && !previous.campusAccess) ||
      permissions?.expands(previous.permissions) == true;

  /// 新任务比较冻结的配置和当前配置。任何方向的授权变化都要求重新开始。
  bool matchesTask(AiModelProfile expected) =>
      id.isNotEmpty &&
      id == expected.id &&
      model == expected.model &&
      sameAiEndpoint(baseUrl, expected.baseUrl) &&
      dialect == expected.dialect &&
      permissions?.expands(expected.permissions) != true &&
      expected.permissions?.expands(permissions) != true;

  AiModelProfile copyWith({
    String? name,
    String? baseUrl,
    String? model,
    AiDialect? dialect,
    AiProfilePermissions? permissions,
    AiProbeRecord? probe,
  }) {
    final moved = baseUrl != null && !sameAiEndpoint(this.baseUrl, baseUrl);
    final sameModel =
        !moved &&
        (model == null || this.model == model) &&
        (dialect == null || this.dialect == dialect);
    return AiModelProfile(
      id: id,
      name: name ?? this.name,
      baseUrl: baseUrl ?? this.baseUrl,
      model: model ?? this.model,
      dialect: dialect ?? dialectSetting,
      fullAccess: !moved && fullAccess,
      campusAccess: !moved && campusAccess,
      permissions: permissions ?? (moved ? null : this.permissions),
      probe: probe ?? (sameModel ? this.probe : null),
    );
  }
}
