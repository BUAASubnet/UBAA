import 'dart:async';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../store/resource_keys.dart';

/// 跨层取消令牌：用于动态槽位 60s 回收时取消在途 Bridge 请求。
final class RequestCancellation {
  bool _cancelled = false;
  final List<void Function()> _listeners = [];

  bool get isCancelled => _cancelled;

  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final listeners = List<void Function()>.of(_listeners);
    _listeners.clear();
    for (final listener in listeners) {
      listener();
    }
  }
}

/// 业务缓存和本地日程各自独立的变更水位。
final class StorageWatermark {
  const StorageWatermark({
    required this.cacheMutationSeq,
    required this.agendaChangeFingerprint,
  });

  final int cacheMutationSeq;
  final int agendaChangeFingerprint;
}

/// Core/Bridge 单向推送事件领域投影。
@immutable
sealed class AppBridgeEvent {
  const AppBridgeEvent();
}

final class ResourceNeedsRefreshEvent extends AppBridgeEvent {
  const ResourceNeedsRefreshEvent(this.resource, {this.mutationSeq});
  final String resource;
  final int? mutationSeq;
}

final class ResourceUpdatedEvent extends AppBridgeEvent {
  const ResourceUpdatedEvent({
    required this.resource,
    required this.mutationSeq,
    required this.batchFinal,
    this.scopeKey,
  });

  final String resource;
  final int mutationSeq;
  final bool batchFinal;
  final String? scopeKey;
}

final class ScheduleImportProgressEvent extends AppBridgeEvent {
  const ScheduleImportProgressEvent({
    required this.term,
    required this.completedWeeks,
    required this.totalWeeks,
  });
  final String term;
  final int completedWeeks, totalWeeks;
}

final class RequestL0bCredentialEvent extends AppBridgeEvent {
  const RequestL0bCredentialEvent({required this.requestId});

  final String requestId;
}

final class AuthNeedsInteractionEvent extends AppBridgeEvent {
  const AuthNeedsInteractionEvent({this.reason});

  final String? reason;
}

final class SessionChangedEvent extends AppBridgeEvent {
  const SessionChangedEvent({this.route, required this.authenticated});

  final ConnectionMode? route;
  final bool authenticated;
}

final class AccountInvalidatedEvent extends AppBridgeEvent {
  const AccountInvalidatedEvent({required this.reason});

  final String reason;
}

/// `open_account` / `activate_account` 同步携带的离线基线快照（零网络调用）。
@immutable
final class BootstrapData {
  const BootstrapData({
    this.todaySchedule,
    this.weekSchedule,
    required this.homeTodos,
    this.homeOverlayFailure,
    this.homeSources = const <AgendaSource>[],
    this.maskedProfile,
    this.displayProfile,
    this.campusProfile,
    required this.mutationSeq,
    this.agendaChangeFingerprint = 0,
    required this.accountEpoch,
    this.fetchedAt,
  });

  final FeatureResult? todaySchedule;
  final FeatureResult? weekSchedule;
  final List<HomeTodo> homeTodos;
  final AgendaFailure? homeOverlayFailure;
  final List<AgendaSource> homeSources;
  final UserSummary? maskedProfile;
  final UserSummary? displayProfile;
  final PortalIdentity? campusProfile;
  final int mutationSeq;
  final int accountEpoch;
  final int agendaChangeFingerprint;
  final DateTime? fetchedAt;

  UserSummary? get effectiveProfile => displayProfile ?? maskedProfile;
}

/// 扫码签到一次性签名准备句柄。
abstract interface class SigninScanHandle {
  Future<ActionResult> commit(String qrContent);
  void cancel();
}

/// 一次带句柄的交互式验证码登录会话（仅保存在内存，退出登录页或取消时立刻释放）。
final class InteractiveLoginAttempt {
  InteractiveLoginAttempt({
    required this.verification,
    required this.readiness,
    this.rawOutcome,
  });

  final LoginVerificationState verification;
  final BridgeLoginReadiness readiness;
  final Object? rawOutcome;

  bool get needsCaptcha {
    final requiredRoute = verification.requiredRoute;
    if (requiredRoute == null) {
      if (readiness != BridgeLoginReadiness.noneReady) {
        return false;
      }
      return verification.hasCaptcha;
    }
    return verification.routes.any(
      (item) =>
          item.route == requiredRoute &&
          item.status == LoginRouteVerificationStatus.captchaRequired,
    );
  }

  bool get isReady =>
      readiness != BridgeLoginReadiness.noneReady && !needsCaptcha;
}

/// 支持图片验证码交互登录的会话客户端能力（生产 `LiveBridgeSessionClient` 实现）。
abstract interface class InteractiveLoginSessionClient {
  Future<InteractiveLoginAttempt> startInteractiveLogin(
    String username,
    String password,
  );

  Future<InteractiveLoginAttempt> submitInteractiveCaptcha(
    InteractiveLoginAttempt current, {
    required String username,
    required String password,
    required Map<ConnectionMode, String> answers,
  });

  Future<InteractiveLoginAttempt> refreshInteractiveCaptcha(
    InteractiveLoginAttempt current,
    ConnectionMode route,
  );

  Future<BridgeLoginOutcome> completeInteractiveLogin(
    InteractiveLoginAttempt current,
  );

  void cancelInteractiveLogin(InteractiveLoginAttempt? current);
}

/// 已打开的 Bridge 会话客户端抽象（生产实现直连 FRB v109 `BridgeClient`，测试使用 Fake）。
abstract interface class BridgeSessionClient {
  int get contractVersion;

  Stream<AppBridgeEvent> subscribeEvents();

  void supplyL0bCredential(String requestId, String password);

  void declineL0bCredential(String requestId);

  Future<bool> hasSavedSession();

  Future<BridgeLoginPreparation> prepareLogin();

  Future<BridgeLoginOutcome> login(String username, String password);

  Future<BootstrapData> activateAccount({
    required String accountId,
    required String expectedIdentity,
    required List<int> cacheKey,
  });

  Future<void> logout({BridgeSharedAccount? sharedScope});

  Future<void> dispose();

  void onNetworkChanged({required bool online});

  Future<void> resetNetworkRouting();

  Future<StorageWatermark> checkStorageWatermark();

  Future<void> bindSharedAccount(
    BridgeSharedAccount scope, {
    String? expectedUsername,
  });

  Future<void> bindIbuaaTicketKey({String? accountId, Uint8List? key});

  Future<void> releaseSharedAccountForLogin();

  Future<void> releaseRevokedSharedAccountForLogin(BridgeSharedAccount scope);

  Future<void> clearIbuaaTicket();

  Future<void> reauthenticateIbuaa(String username, String password);

  Future<String> exportRawDiagnostics();

  void endLocalSession();

  void clearBusinessSessionCache();

  Future<AccountScope> accountScope();

  Future<AccountScope> setCampusPreference(CampusPreference preference);

  ClassroomService? get classroom;

  SpocFilesService? get spocFiles;

  IhomeService? get ihome;

  BhpanService? get bhpan;

  CloudPrintService? get cloudPrint;

  AgendaBackend? get agendaBackend;

  Future<CacheUsageSummary> cacheUsage();

  Future<CacheClearOutcome> clearBusinessCache();

  Future<List<String>> readJudgeOverrides({required String term});

  Future<GradeScoreBaseline?> readGradeScoreBaseline({
    required String term,
    StudentKind? degree,
  });

  Future<GradeScoreBaseline?> updateGradeScoreBaseline({
    required GradeScoreBaseline latest,
    GradeScoreBaseline? legacy,
    StudentKind? degree,
  });

  Future<CampusAccountSnapshot> readCachedCampusAccount();

  Future<PortalIdentity> fetchPortalIdentity();

  Future<NetworkUsage> fetchNetworkUsage();

  Future<FinanceSnapshot?> readCachedFinance();

  Future<FinanceSnapshot> fetchFinanceIncomes();

  Future<HealthCloudPage> fetchHealthCloudPage({String? year});

  Future<DormitorySnapshot> fetchDormitorySnapshot();

  Future<HomeTodoProjection?> projectHomeTodos({
    required HomeTodoRequest request,
  });

  /// 本地只读加载 `SqliteBacked` 槽位（用于 `mutation_seq` 同步或 `ResourceUpdated` 重载）。
  Future<Object?> readLocalCoreSlot(CoreSlotId id, {String? scopeKey});

  /// 在线（或带写入仓储的刷新）拉取常驻核心槽位。
  Future<Object?> fetchCoreSlot(
    CoreSlotId id, {
    String? scopeKey,
    bool forceRefresh = false,
    RequestCancellation? cancellation,
  });

  /// 本地只读加载 `SqliteBacked` 动态槽位（用于打开详情/列表页前秒出离线缓存）。
  Future<Object?> readLocalDynamicSlot(DynamicResourceKey key);

  /// 按引用计数键拉取动态槽位。
  Future<Object?> fetchDynamicSlot(
    DynamicResourceKey key, {
    bool forceRefresh = false,
    RequestCancellation? cancellation,
  });

  Future<ActionResult> bykcSelectCourse(int courseId);

  Future<ActionResult> bykcDeselectCourse(int courseId);

  Future<ActionResult> bykcSignCourse({
    required int courseId,
    required BykcSignKind kind,
    double? lat,
    double? lng,
  });

  ScannedSigninQr parseSigninScanQr(String raw);

  Future<SigninScanHandle> prepareSigninScan();

  Future<ActionResult> libbookReserve(LibbookReserveAction action);

  Future<ActionResult> libbookCancelBooking(LibbookCancelAction action);

  Future<ActionResult> libraryLoanRenew(LibraryLoanRenewRequest request);

  Future<ActionResult> ygdkSubmit(YgdkSubmitInput input);

  Future<ActionResult> cgyySubmitReservation(CgyySubmitInput input);

  Future<ActionResult> cgyyCancelOrder(int orderId);

  Future<HangzhouCgyyCaptcha> hangzhouCgyyCaptcha();

  Future<ActionResult> hangzhouCgyySubmitReservation(
    HangzhouCgyySubmitInput input,
  );

  Future<ActionResult> hangzhouCgyyCancelOrder({
    required int orderId,
    required String reason,
  });

  Future<ActionResult> evaluationSubmitCourses(
    List<EvaluationSubmitTarget> targets,
  );

  Future<ActionResult> spocSubmitAssignment({
    required SpocSubmitAction action,
    required String path,
    required String name,
  });

  Future<void> ihomeSetReaction({
    required int id,
    required IhomeReaction reaction,
    required bool enabled,
  });

  Future<List<UiError?>> cloudPrintUpload({
    required List<PrintSource> files,
    required PrintOptions options,
  });

  Future<List<UiError?>> cloudPrintDelete({
    required bool scans,
    required List<String> ids,
  });

  Future<ActionResult> bhpanWrite(BhpanMutation request);

  Future<ActionResult> bhpanUpload({
    required String parent,
    required String path,
    required String name,
  });

  Future<void> setCourseHubLink({
    required String term,
    required String courseId,
    required bool linked,
  });

  Future<String> signinQr(String courseId, {int offsetMs = 0});

  Future<FeatureResult> cgyyPurposeTypes({bool forceRefresh = false});

  Future<CgyyLockDisplaySession> openCgyyLockDisplay();
}

/// 打开登录前客户端或同步打开已保存账号的工厂边界。
abstract interface class BridgeAdapter {
  Future<BridgeSessionClient> open({
    required String configDir,
    BridgeAppService? appService,
  });

  ({BridgeSessionClient client, BootstrapData snapshot}) openAccount({
    required String configDir,
    BridgeAppService? appService,
    required String accountId,
    required String expectedIdentity,
    required List<int> cacheKey,
  });
}
