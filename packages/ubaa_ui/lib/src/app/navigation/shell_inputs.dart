import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../features/agenda/format.dart' show AgendaAccess;
import '../../features/cgyy/access.dart' show CgyyDetailAccess;
import '../../features/cloud_print/access.dart' show CloudPrintAccess;
import '../../features/course_hub/pages.dart' show SetJudgeLink;
import '../../features/coursework/assignment_access.dart'
    show AssignmentDetailAccess;
import '../../features/evaluation/access.dart' show EvaluationDetailAccess;
import '../../features/exam/access.dart' show ExamDetailAccess;
import '../../features/grades/access.dart' show GradesDetailAccess;
import '../../features/libbook/access.dart' show LibbookDetailAccess;
import '../../features/schedule/access.dart' show ScheduleDetailAccess;
import '../../features/signin/access.dart' show SigninDetailAccess;
import '../../features/ygdk/access.dart' show YgdkDetailAccess;
import '../../theme.dart' show UiAppearanceSettings;
import '../../write_callbacks.dart';
import '../app_service/notices.dart' show AppServiceNotices;
import '../app_service/settings.dart' show AppServiceControls;

/// 主界面会话与账号生命周期输入（已移除全部常规路由策略状态）。
final class ShellSessionInputs {
  const ShellSessionInputs({
    this.connecting = false,
    this.connectionStatus,
    this.onReconnect,
    this.onCompleteLogin,
    required this.onLogout,
    required this.onLogoutAndClearAccount,
    this.onReadDiagnostics,
    this.onResetNetworkRouting,
  });

  final bool connecting;
  final String? connectionStatus;
  final VoidCallback? onReconnect;
  final ValueChanged<BuildContext>? onCompleteLogin;
  final Future<void> Function() onLogout;
  final Future<void> Function() onLogoutAndClearAccount;
  final String Function()? onReadDiagnostics;
  final Future<void> Function()? onResetNetworkRouting;
}

/// 主界面只读业务快照、局部监听源与刷新查询输入。
final class ShellReadInputs {
  const ShellReadInputs({
    required this.snapshots,
    this.snapshotListenables = const {},
    this.featureMutations = const {},
    required this.onRefresh,
    required this.onRetryFeature,
    this.onFeatureQuery,
    this.onFeatureEnter,
    this.onFeatureExit,
    this.agendaEpoch = 0,
  });

  final Map<FeatureId, FeatureSnapshot> snapshots;
  final Map<FeatureId, int> featureMutations;
  final Map<FeatureId, ValueListenable<FeatureSnapshot>> snapshotListenables;
  final Future<void> Function() onRefresh;
  final Future<void> Function(FeatureId feature) onRetryFeature;
  final Future<void> Function(FeatureId feature, FeatureQuery query)?
  onFeatureQuery;
  final void Function(FeatureId feature)? onFeatureEnter, onFeatureExit;
  final int agendaEpoch;
}

/// 主界面直接写入能力输入（无两段式意图协商或回读横幅）。
final class ShellWriteInputs {
  const ShellWriteInputs({
    this.enabled = true,
    this.onBhpanWrite,
    this.onWriteCompleted,
  });

  final bool enabled;
  final Future<ActionResult> Function(BhpanMutation request)? onBhpanWrite;
  final Future<void> Function(WriteOperation operation)? onWriteCompleted;
}

/// 主界面本机缓存代次、容量读取与清理输入。
final class ShellCacheInputs {
  const ShellCacheInputs({
    this.readCacheEpoch = 0,
    this.businessCacheEpoch = 0,
    this.localPreferencesRevision = 0,
    this.cacheAccountId,
    this.canClearBusinessCache = true,
    this.onReadCacheUsage,
    this.onClearBusinessCache,
  });

  final int readCacheEpoch;
  final int businessCacheEpoch;
  final int localPreferencesRevision;
  final String? cacheAccountId;
  final bool canClearBusinessCache;
  final Future<CacheUsageSummary> Function(String)? onReadCacheUsage;
  final Future<CacheClearOutcome> Function(String)? onClearBusinessCache;
}

/// 主界面首页状态、局部监听源、时钟与常用功能记录输入。
final class ShellHomeInputs {
  const ShellHomeInputs({
    this.homeState,
    this.homeStateListenable,
    this.homeActivity,
    this.homeClock,
    this.onRefreshHome,
    this.onRetryHomeSource,
    this.onHomeVisibilityChanged,
    this.onFeatureOpened,
    this.onLoadRecentFeatures,
    this.onSaveRecentFeatures,
  });

  final HomeState? homeState;
  final ValueListenable<HomeState>? homeStateListenable;
  final ValueListenable<SyncActivity>? homeActivity;
  final Clock? homeClock;
  final Future<void> Function()? onRefreshHome;
  final Future<void> Function(FeatureId)? onRetryHomeSource;
  final ValueChanged<bool>? onHomeVisibilityChanged;
  final ValueChanged<String>? onFeatureOpened;
  final Future<List<FeatureId>> Function()? onLoadRecentFeatures;
  final Future<void> Function(List<FeatureId>)? onSaveRecentFeatures;
}

/// 主界面云盘文件收发与云打印服务输入。
final class ShellFileInputs {
  const ShellFileInputs({
    this.bhpanService,
    this.onPickBhpanFile,
    this.onPickBhpanDownload,
    this.onPreviewBhpanFile,
    this.onBhpanDeliveryFailure,
    this.cloudPrintService,
  });

  final BhpanService? bhpanService;
  final Future<BhpanLocalFile?> Function()? onPickBhpanFile;
  final Future<BhpanDownloadDestination?> Function(String, bool Function())?
  onPickBhpanDownload;
  final Future<BhpanDownloadDestination?> Function(String, bool Function())?
  onPreviewBhpanFile;
  final UiError Function(BhpanService, Object, StackTrace)?
  onBhpanDeliveryFailure;
  final CloudPrintAccess? cloudPrintService;
}

/// 主界面校园卡、iHome、体测与财务等校园只读服务输入。
final class ShellCampusInputs {
  const ShellCampusInputs({
    this.campusAccountService,
    this.campusOverview,
    this.onVisibilityChanged,
    this.ihomeService,
    this.healthCloudRead,
    this.financeService,
    this.dormitoryService,
  });

  final CampusAccountService? campusAccountService;
  final ValueListenable<CampusAccountOverview>? campusOverview;
  final ValueChanged<bool>? onVisibilityChanged;
  final IhomeService? ihomeService;
  final ReadHealthCloud? healthCloudRead;

  /// 财务收入只读服务；为空时不显示入口。
  final FinanceService? financeService;

  /// 宿舍与电量只读服务；为空时不显示入口。
  final DormitoryService? dormitoryService;
}

/// 主界面图书馆借阅与续借输入。
final class ShellLibraryInputs {
  const ShellLibraryInputs({
    this.readLibraryLoans,
    this.onVisibilityChanged,
    this.onLibraryLoanRenew,
    this.libbookAccess = const LibbookDetailAccess(),
  });

  final LibraryLoansReader? readLibraryLoans;
  final ValueChanged<bool>? onVisibilityChanged;
  final LibraryLoanRenewExecutor? onLibraryLoanRenew;
  final LibbookDetailAccess libbookAccess;
}

/// 主界面学习页课程中心与希冀绑定输入。
final class ShellCourseHubInputs {
  const ShellCourseHubInputs({
    this.courseHub,
    this.onEnterCourseHub,
    this.onNeedCourseHub,
    this.onLeaveCourseHub,
    this.onRefreshCourseHub,
    this.onSetJudgeLink,
  });

  final ValueListenable<CourseHubSnapshot>? courseHub;
  final VoidCallback? onEnterCourseHub;
  final VoidCallback? onNeedCourseHub;
  final VoidCallback? onLeaveCourseHub;
  final Future<void> Function()? onRefreshCourseHub;
  final SetJudgeLink? onSetJudgeLink;
}

/// 主界面应用服务控件、公告、版本信息与外观输入。
final class ShellAppInputs {
  const ShellAppInputs({
    this.appService,
    this.appNotices,
    this.onLoadAppVersion,
    this.onOpenAppLink,
    this.appearance = const UiAppearanceSettings(),
  });

  final AppServiceControls? appService;

  /// 首页的更新与公告横幅；未接入应用服务或无需提示时为 null。
  final AppServiceNotices? appNotices;
  final Future<String?> Function()? onLoadAppVersion;
  final Future<bool> Function(AppLink)? onOpenAppLink;
  final UiAppearanceSettings appearance;
}

/// 主界面地点偏好与博雅课程过滤偏好输入。
final class ShellPreferenceInputs {
  const ShellPreferenceInputs({
    this.placePreferences = const {},
    this.onSavePlacePreference,
    this.onLoadBykcFilters,
    this.onSaveBykcFilters,
  });

  final Map<String, String> placePreferences;
  final Future<void> Function(String key, String value)? onSavePlacePreference;
  final Future<BykcCourseFilters?> Function()? onLoadBykcFilters;
  final Future<void> Function(BykcCourseFilters)? onSaveBykcFilters;
}

/// 主界面各业务详情页 Access 与直接写操作回调输入。
final class ShellDetailInputs {
  const ShellDetailInputs({
    this.agenda = const AgendaAccess(),
    this.examAccess = const ExamDetailAccess(),
    this.scheduleAccess = const ScheduleDetailAccess(),
    this.gradesAccess = const GradesDetailAccess(),
    this.ygdkAccess = const YgdkDetailAccess(),
    this.cgyyAccess = const CgyyDetailAccess(),
    this.signinAccess = const SigninDetailAccess(),
    this.evaluationAccess = const EvaluationDetailAccess(),
    this.assignmentAccess = const AssignmentDetailAccess(),
    this.onBykcCourseAction,
    this.onBykcSign,
  });

  final AgendaAccess agenda;
  final ExamDetailAccess examAccess;
  final ScheduleDetailAccess scheduleAccess;
  final GradesDetailAccess gradesAccess;
  final YgdkDetailAccess ygdkAccess;
  final CgyyDetailAccess cgyyAccess;
  final SigninDetailAccess signinAccess;
  final EvaluationDetailAccess evaluationAccess;
  final AssignmentDetailAccess assignmentAccess;
  final Future<ActionResult> Function(WriteOperation operation, int courseId)?
  onBykcCourseAction;
  final BykcSignExecutor? onBykcSign;
}
