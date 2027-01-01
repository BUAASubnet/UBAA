import 'dart:async';

import 'package:meta/meta.dart';
import 'package:ubaa_app/domain.dart';

import 'credentials.dart';
import 'media.dart'
    show
        PlatformCapabilityException,
        PlatformPermission,
        PlatformPermissionStatus;
import 'secure_material.dart';

/// Core 错误载荷的安全解析投影。
///
/// `message` 只作为可选的开发诊断输入，默认不会进入 [UiError] 的可展示
/// 文本。解析器只接受稳定的错误字段，不保留未知字段或上游响应正文。
@immutable
class CoreErrorPayload {
  const CoreErrorPayload({
    required this.code,
    this.kind,
    this.retryable,
    this.message,
    this.issueId,
    this.resolvedRoute,
    this.routeDecision,
    this.authStage,
    this.authReason,
    this.diagnostic,
    this.cacheFailure,
  });

  final UbaaErrorCode code;
  final UbaaErrorKind? kind;
  final bool? retryable;
  final String? message;
  final String? issueId;
  final ConnectionMode? resolvedRoute;
  final BridgeRouteDecision? routeDecision;
  final AuthFailureStage? authStage;
  final AuthFailureReason? authReason;
  final ErrorDiagnostic? diagnostic;
  final CacheError? cacheFailure;

  /// 从 Core 错误对象或当前 CLI schema-v10（兼容历史版本）envelope 中解析。
  factory CoreErrorPayload.fromJson(Object? value) {
    final parsed = tryParse(value);
    return parsed ?? const CoreErrorPayload(code: UbaaErrorCode.internalError);
  }

  /// 解析失败时返回 `null`，绝不抛出类型转换异常。
  static CoreErrorPayload? tryParse(Object? value) {
    final map = _extractErrorMap(value);
    if (map == null) return null;
    final rawCode = map['code'];
    if (rawCode is! String || rawCode.trim().isEmpty) return null;
    final rawKind = map['kind'];
    final rawRetryable = map['retryable'];
    final rawMessage = map['message'];
    final rawIssueId = map['issueId'] ?? map['issue_id'];
    final stage = map['authStage'];
    final reason = map['authReason'];
    return CoreErrorPayload(
      code: UbaaErrorCode.tryParse(rawCode) ?? UbaaErrorCode.internalError,
      diagnostic: map['diagnostic'] is String
          ? ErrorDiagnostic.parse(map['diagnostic'] as String)
          : null,
      authStage: AuthFailureStage.parse(stage is String ? stage : null),
      authReason: AuthFailureReason.parse(reason is String ? reason : null),
      kind: rawKind is String ? UbaaErrorKind.tryParse(rawKind) : null,
      retryable: rawRetryable is bool ? rawRetryable : null,
      message: rawMessage is String ? rawMessage : null,
      issueId: rawIssueId is String ? rawIssueId : null,
      resolvedRoute: _parseRoute(_extractRoute(value, map)),
    );
  }

  Map<Object?, Object?> toJson({bool includeMessage = false}) =>
      <Object?, Object?>{
        'code': code.wireName,
        if (authStage != null) 'authStage': authStage!.wireName,
        if (authReason != null) 'authReason': authReason!.wireName,
        if (kind != null) 'kind': kind!.wireName,
        if (retryable != null) 'retryable': retryable,
        if (includeMessage && message != null) 'message': message,
        if (issueId != null) 'issueId': issueId,
        if (resolvedRoute != null) 'resolvedRoute': resolvedRoute!.name,
      };
}

/// 与 Core `ErrorKind` 对齐的 UI 错误类别。
typedef UiErrorKind = UbaaErrorKind;

extension UiErrorKindText on UiErrorKind {
  String get wireName => switch (this) {
    UiErrorKind.input => 'input',
    UiErrorKind.authentication => 'authentication',
    UiErrorKind.network => 'network',
    UiErrorKind.upstream => 'upstream',
    UiErrorKind.parse => 'parse',
    UiErrorKind.internal => 'internal',
    UiErrorKind.unknown => 'unknown',
  };
}

/// 把 Core/CLI 错误归约为不泄露上游细节的界面错误。
class UiErrorMapper {
  const UiErrorMapper();

  /// 根据 Core 稳定错误字段生成 UI 错误。
  UiError fromCore(CoreErrorPayload payload, {FeatureId? feature}) {
    final code = payload.code;
    final kind = kindOf(payload);
    final template = code == UbaaErrorCode.outcomeUnknown
        ? _templateFor(code)
        : _authTemplate(payload.authReason) ??
              _diagnosticTemplate(code, kind, payload.diagnostic) ??
              _templateFor(code);
    final retryable =
        code == UbaaErrorCode.outcomeUnknown ||
            code == UbaaErrorCode.updateRequired
        ? false
        : payload.retryable ?? _defaultRetryable(code);
    final issueId = _safeIssueId(payload.issueId);
    return UiError(
      code: code,
      title: feature == null
          ? template.title
          : '${feature.title}：${template.title}',
      message:
          code == UbaaErrorCode.outcomeUnknown ||
              payload.diagnostic?.upstreamMessage == null
          ? template.message
          : '学校返回：${payload.diagnostic!.upstreamMessage}',
      actionLabel: template.actionLabel,
      retryable: retryable,
      issueId: issueId,
      kind: kind,
      resolvedRoute: payload.resolvedRoute,
      routeDecision: payload.routeDecision,
      authStage: payload.authStage,
      authReason: payload.authReason,
      diagnostic: payload.diagnostic,
      cacheFailure: payload.cacheFailure,
    );
  }

  /// 解析 Core 错误对象或当前 schema-v10（兼容历史版本）envelope。
  UiError fromJson(Object? value, {FeatureId? feature}) =>
      fromCore(CoreErrorPayload.fromJson(value), feature: feature);

  /// 把平台异常转换为稳定 UI 错误；不保留异常正文。
  UiError fromException(Object error, {FeatureId? feature}) {
    if (error is PlatformCapabilityException) {
      final permission = switch (error.permission) {
        PlatformPermission.camera => '相机',
        PlatformPermission.photos || PlatformPermission.photoAdd => '相册',
        PlatformPermission.files => '文件',
        PlatformPermission.foregroundLocation => '定位',
      };
      final denied = error.status == PlatformPermissionStatus.denied;
      return UiError(
        code: denied
            ? UbaaErrorCode.permissionDenied
            : UbaaErrorCode.unsupported,
        title: '无法使用$permission',
        needsSystemSettings: denied,
        message: denied
            ? '请在系统设置中允许 UBAA 访问$permission'
            : '当前设备暂时无法使用$permission',
      );
    }
    if (error is InitializationException) {
      final failure = error.failure;
      return UiError(
        code: failure == InitializationFailure.resourceBusy
            ? UbaaErrorCode.operationConflict
            : UbaaErrorCode.internalError,
        kind: UiErrorKind.internal,
        title: '应用暂时无法打开',
        message: switch (failure) {
          InitializationFailure.configuration => '应用配置无法读取，请检查配置或恢复备份后重新打开。',
          InitializationFailure.session => '登录信息无法读取，请检查访问权限或恢复备份后重新打开。',
          InitializationFailure.resourceBusy => 'UBAA 已在另一个窗口打开，请先关闭它后重新打开。',
          InitializationFailure.bridgeIncompatible => '应用组件版本不一致，请重新安装完整的同一版本。',
          InitializationFailure.componentUnavailable =>
            '应用运行组件暂不可用，请重新打开；若仍失败，请重新安装完整版本。',
        },
        retryable:
            failure == InitializationFailure.resourceBusy ||
            failure == InitializationFailure.componentUnavailable,
        actionLabel: '重新打开',
        initializationFailure: failure,
      );
    }
    if (error is CredentialVaultException) {
      if (error.code == CredentialVaultErrorCode.invalidCredential) {
        return fromCore(
          const CoreErrorPayload(code: UbaaErrorCode.invalidInput),
        );
      }
      return const UiError(
        code: UbaaErrorCode.internalError,
        kind: UiErrorKind.internal,
        title: '本机安全存储不可用',
        message: '无法读取本机保存的登录信息，请手动登录',
      );
    }
    if (error is MaterialTransactionUnrecoverable) {
      return UiError(
        code: UbaaErrorCode.internalError,
        kind: UiErrorKind.internal,
        title: '本地安全数据无法恢复',
        message: error.toString(),
      );
    }
    if (error is SecureMaterialException) {
      return const UiError(
        code: UbaaErrorCode.internalError,
        kind: UiErrorKind.internal,
        title: '本机安全存储不可用',
        message: '无法读取本机安全存储，离线数据暂不可用，请手动登录',
      );
    }
    final typeName = error.runtimeType.toString().toLowerCase();
    final code = error is TimeoutException || typeName.contains('timeout')
        ? UbaaErrorCode.timeout
        : _looksLikeNetworkError(typeName)
        ? UbaaErrorCode.networkError
        : UbaaErrorCode.internalError;
    return fromCore(CoreErrorPayload(code: code), feature: feature);
  }

  /// Core `kind` 的安全映射。
  UiErrorKind kindOf(CoreErrorPayload payload) =>
      payload.kind ?? _defaultKindForCode(payload.code);
}

/// Core 错误字段到 UI 错误的便捷函数。
UiError mapCoreError({
  required UbaaErrorCode code,
  UbaaErrorKind? kind,
  bool? retryable,
  String? message,
  String? issueId,
  FeatureId? feature,
  ConnectionMode? resolvedRoute,
}) => UiErrorMapper().fromCore(
  CoreErrorPayload(
    code: code,
    kind: kind,
    retryable: retryable,
    message: message,
    issueId: issueId,
    resolvedRoute: resolvedRoute,
  ),
  feature: feature,
);

/// 从 JSON/CLI envelope 生成 UI 错误。
UiError mapCoreErrorJson(Object? value, {FeatureId? feature}) =>
    UiErrorMapper().fromJson(value, feature: feature);

/// 从平台异常生成 UI 错误。
UiError mapExceptionToUiError(Object error, {FeatureId? feature}) =>
    UiErrorMapper().fromException(error, feature: feature);

/// 把现有领域 [UiError] 投影为安全的 wire 字段。
Map<String, Object?> uiErrorToJson(UiError error) => <String, Object?>{
  'code': error.code.wireName,
  if (error.authStage != null) 'authStage': error.authStage!.wireName,
  if (error.authReason != null) 'authReason': error.authReason!.wireName,
  'retryable': error.retryable,
  'message': error.message,
  if (error.issueId != null) 'issueId': error.issueId,
  'kind': error.kind.name,
  if (error.resolvedRoute != null) 'resolvedRoute': error.resolvedRoute!.name,
};

UiErrorKind _defaultKindForCode(UbaaErrorCode code) => switch (code) {
  UbaaErrorCode.invalidInput ||
  UbaaErrorCode.confirmationRequired ||
  UbaaErrorCode.intentExpired ||
  UbaaErrorCode.operationConflict => UiErrorKind.input,
  UbaaErrorCode.authenticationRequired ||
  UbaaErrorCode.invalidCredentials ||
  UbaaErrorCode.passwordRiskConfirmationFailed ||
  UbaaErrorCode.permissionDenied => UiErrorKind.authentication,
  UbaaErrorCode.networkError ||
  UbaaErrorCode.timeout ||
  UbaaErrorCode.upstreamUnavailable ||
  UbaaErrorCode.outcomeUnknown => UiErrorKind.network,
  UbaaErrorCode.upstreamChanged ||
  UbaaErrorCode.businessUnavailable ||
  UbaaErrorCode.businessRejected ||
  UbaaErrorCode.updateRequired => UiErrorKind.upstream,
  UbaaErrorCode.parseError => UiErrorKind.parse,
  UbaaErrorCode.internalError ||
  UbaaErrorCode.unsupported => UiErrorKind.internal,
};

bool _defaultRetryable(UbaaErrorCode code) => switch (code) {
  UbaaErrorCode.networkError ||
  UbaaErrorCode.timeout ||
  UbaaErrorCode.upstreamUnavailable ||
  UbaaErrorCode.businessUnavailable => true,
  UbaaErrorCode.invalidInput ||
  UbaaErrorCode.authenticationRequired ||
  UbaaErrorCode.invalidCredentials ||
  UbaaErrorCode.passwordRiskConfirmationFailed ||
  UbaaErrorCode.permissionDenied ||
  UbaaErrorCode.businessRejected ||
  UbaaErrorCode.upstreamChanged ||
  UbaaErrorCode.parseError ||
  UbaaErrorCode.internalError ||
  UbaaErrorCode.unsupported ||
  UbaaErrorCode.confirmationRequired ||
  UbaaErrorCode.intentExpired ||
  UbaaErrorCode.operationConflict ||
  UbaaErrorCode.outcomeUnknown ||
  UbaaErrorCode.updateRequired => false,
};

({String title, String message, String? actionLabel}) _templateFor(
  UbaaErrorCode code,
) => switch (code) {
  UbaaErrorCode.invalidInput => (
    title: '输入有误',
    message: '请检查输入后重试',
    actionLabel: null,
  ),
  UbaaErrorCode.authenticationRequired => (
    title: '需要登录',
    message: '请先登录后再继续',
    actionLabel: '去登录',
  ),
  UbaaErrorCode.invalidCredentials => (
    title: '登录失败',
    message: '账号或密码不正确',
    actionLabel: '重试',
  ),
  UbaaErrorCode.passwordRiskConfirmationFailed => (
    title: '登录失败',
    message: '密码风险确认未完成，请重试',
    actionLabel: '重试',
  ),
  UbaaErrorCode.permissionDenied => (
    title: '没有权限',
    message: '当前账号没有执行此操作的权限',
    actionLabel: null,
  ),
  UbaaErrorCode.networkError => (
    title: '无法连接学校服务',
    message: '请检查网络或校园网连接后重试',
    actionLabel: '重试',
  ),
  UbaaErrorCode.timeout => (
    title: '学校系统响应超时',
    message: '学校服务响应较慢，可能是高峰期拥堵或维护，请稍后重试',
    actionLabel: '重试',
  ),
  UbaaErrorCode.upstreamUnavailable => (
    title: '学校服务暂不可用',
    message: '学校对应系统暂时无法访问或正在维护，请稍后重试',
    actionLabel: '重试',
  ),
  UbaaErrorCode.businessUnavailable => (
    title: '学校服务暂不可用',
    message: '学校当前未开放或暂时无法使用此服务，请稍后重试',
    actionLabel: '重试',
  ),
  UbaaErrorCode.businessRejected => (
    title: '操作未获受理',
    message: '学校服务未接受本次操作，请刷新并核对当前状态',
    actionLabel: null,
  ),
  UbaaErrorCode.upstreamChanged => (
    title: '暂时无法完成操作',
    message: '学校返回的数据格式有变化，请通过错误详情反馈本次问题',
    actionLabel: null,
  ),
  UbaaErrorCode.parseError => (
    title: '数据异常',
    message: '学校返回的数据无法识别',
    actionLabel: '重试',
  ),
  UbaaErrorCode.internalError => (
    title: '应用异常',
    message: '出现异常，请稍后重试',
    actionLabel: '重试',
  ),
  UbaaErrorCode.unsupported => (
    title: '暂不支持',
    message: '此功能暂不支持',
    actionLabel: null,
  ),
  UbaaErrorCode.confirmationRequired => (
    title: '需要确认',
    message: '请先确认本次操作',
    actionLabel: null,
  ),
  UbaaErrorCode.intentExpired => (
    title: '确认已过期',
    message: '操作已过期，请重新操作',
    actionLabel: '重新操作',
  ),
  UbaaErrorCode.operationConflict => (
    title: '操作状态已变化',
    message: '网络或登录状态已变化，请重新操作',
    actionLabel: '重新操作',
  ),
  UbaaErrorCode.updateRequired => (
    title: '需要更新',
    message: appUpdateRequiredMessage,
    actionLabel: null,
  ),
  UbaaErrorCode.outcomeUnknown => (
    title: '结果未确认',
    message: '结果未确认，请刷新后查看，勿重复提交',
    actionLabel: '刷新状态',
  ),
};

String? _safeIssueId(String? value) {
  if (value == null || !RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(value)) {
    return null;
  }
  return value;
}

bool _looksLikeNetworkError(String typeName) =>
    typeName.contains('socket') ||
    typeName.contains('network') ||
    typeName.contains('http') ||
    typeName.contains('handshake') ||
    typeName.contains('connection');

Map<Object?, Object?>? _extractErrorMap(Object? value) {
  if (value is! Map) return null;
  final map = <Object?, Object?>{};
  value.forEach((key, item) => map[key] = item);
  final nested = map['error'];
  if (nested is Map) {
    final nestedMap = <Object?, Object?>{};
    nested.forEach((key, item) => nestedMap[key] = item);
    return nestedMap;
  }
  return map;
}

Object? _extractRoute(Object? value, Map<Object?, Object?> error) {
  if (value is Map) {
    final meta = value['meta'];
    if (meta is Map && meta.containsKey('resolvedRoute')) {
      return meta['resolvedRoute'];
    }
  }
  return error['resolvedRoute'] ?? error['resolved_route'];
}

ConnectionMode? _parseRoute(Object? value) => switch (value) {
  'direct' => ConnectionMode.direct,
  'webvpn' || 'webVpn' => ConnectionMode.webVpn,
  _ => null,
};

({String title, String message, String? actionLabel})? _diagnosticTemplate(
  UbaaErrorCode code,
  UiErrorKind kind,
  ErrorDiagnostic? diagnostic,
) => switch ((code, diagnostic?.reason)) {
  (
    UbaaErrorCode.authenticationRequired,
    'ygdk_photo_upload_session_required',
  ) =>
    (
      title: '阳光打卡会话已失效',
      message: '阳光打卡会话已失效，打卡未提交，请刷新打卡页面后重新操作',
      actionLabel: null,
    ),
  (UbaaErrorCode.unsupported, 'role_teacher_unsupported') => (
    title: '暂不支持',
    message: '暂不支持教师身份',
    actionLabel: null,
  ),
  (UbaaErrorCode.unsupported, 'role_unsupported' || 'role_shape') => (
    title: '暂不支持',
    message: '暂不支持当前身份',
    actionLabel: null,
  ),
  (UbaaErrorCode.businessUnavailable, 'bind_id_missing') => (
    title: '课堂未开通',
    message: '该课程未开通课堂直录播',
    actionLabel: null,
  ),
  (UbaaErrorCode.businessUnavailable, 'mapping_unbound_page') => (
    title: '课堂未开通',
    message: '该课程暂未在智学北航开通课堂',
    actionLabel: null,
  ),
  (UbaaErrorCode.invalidInput, 'spoc_file_changed') => (
    title: '文件已变化',
    message: '请重新选择文件并准备提交',
    actionLabel: null,
  ),
  (UbaaErrorCode.permissionDenied, 'library_webvpn_unsupported') => (
    title: '当前连接方式不支持图书馆借阅',
    message: '图书馆借阅暂不支持 WebVPN，请切换为自动或直连',
    actionLabel: null,
  ),
  (UbaaErrorCode.invalidInput, 'library_renew_unavailable') => (
    title: '当前不可续借',
    message: '这本书当前不可续借，请刷新后查看借阅记录',
    actionLabel: null,
  ),
  (UbaaErrorCode.operationConflict, 'library_renew_changed') => (
    title: '续借目标已变化',
    message: '续借目标已变化，请刷新后重试',
    actionLabel: '刷新',
  ),
  (UbaaErrorCode.businessRejected, 'library_renew_rejected_with_message') => (
    title: '暂未到续借时间',
    message: '尚未进入续借窗口，请稍后再试',
    actionLabel: null,
  ),
  (UbaaErrorCode.timeout, _)
      when kind == UiErrorKind.internal && diagnostic?.isCacheBusy == true =>
    (title: '本机缓存暂时繁忙', message: '本机缓存正在使用，请稍后重试', actionLabel: '重试'),
  (UbaaErrorCode.businessRejected, 'mail_authentication_failed') => (
    title: '邮箱专用密码无效或已失效',
    message: '邮箱专用密码无效或已失效，请确认输入的是客户端专用密码并重新绑定',
    actionLabel: null,
  ),
  (UbaaErrorCode.businessRejected, 'ihome_not_activated') => (
    title: '需先同意 iHome 用户须知',
    message: '请先阅读并同意 iHome 用户须知后继续使用',
    actionLabel: null,
  ),
  (UbaaErrorCode.businessUnavailable, 'outside_reservation_hours') => (
    title: '预约暂不可用',
    message: '当前无法预约，请稍后刷新',
    actionLabel: '重试',
  ),
  (UbaaErrorCode.upstreamUnavailable, 'http_rate_limited') => (
    title: '学校服务限制请求频率',
    message: '请稍后再次操作',
    actionLabel: '重试',
  ),
  (UbaaErrorCode.networkError, 'campus_network_required') => (
    title: '该服务仅限校园网访问',
    message: '请连接校园网或在可用网络环境下重试',
    actionLabel: '重试',
  ),
  (UbaaErrorCode.permissionDenied, 'http_forbidden' || 'http_unauthorized') => (
    title: '学校服务拒绝访问',
    message: '若仍无法访问，请通过错误详情反馈本次问题',
    actionLabel: null,
  ),
  (UbaaErrorCode.upstreamChanged, 'both_meters_ambiguous') => (
    title: '电表匹配不唯一',
    message: '空调和照明电表均不唯一，请人工核对，可通过完整诊断反馈本次问题',
    actionLabel: null,
  ),
  (UbaaErrorCode.upstreamChanged, 'air_conditioning_ambiguous') => (
    title: '空调电表不唯一',
    message: '空调电表匹配不唯一，请人工核对，可通过完整诊断反馈本次问题',
    actionLabel: null,
  ),
  (UbaaErrorCode.upstreamChanged, 'lighting_ambiguous') => (
    title: '照明电表不唯一',
    message: '照明电表匹配不唯一，请人工核对，可通过完整诊断反馈本次问题',
    actionLabel: null,
  ),
  (UbaaErrorCode.upstreamChanged, 'both_meters_not_found') => (
    title: '未找到房间电表',
    message: '当前宿舍可能尚未纳入已适配的电表目录；如确认属于已覆盖楼栋，可通过完整诊断反馈本次问题',
    actionLabel: null,
  ),
  (UbaaErrorCode.upstreamChanged, 'air_conditioning_not_found') => (
    title: '未找到空调电表',
    message: '未能从电表目录匹配到空调电表（部分楼栋仅收录照明表）；如确认应有空调表，可通过完整诊断反馈本次问题',
    actionLabel: null,
  ),
  (UbaaErrorCode.upstreamChanged, 'lighting_not_found') => (
    title: '未找到照明电表',
    message: '未能从电表目录匹配到照明电表；如确认属于已覆盖楼栋，可通过完整诊断反馈本次问题',
    actionLabel: null,
  ),
  (UbaaErrorCode.upstreamChanged, 'meter_match_mixed') => (
    title: '电表匹配不完整',
    message: '部分电表未找到或匹配不唯一，请人工核对，可通过完整诊断反馈本次问题',
    actionLabel: null,
  ),
  (UbaaErrorCode.upstreamChanged, 'location_unmatchable') => (
    title: '宿舍位置缺少可匹配字段',
    message: '宿舍位置缺少可用于匹配电表的楼栋、楼层或房间字段，或所在宿舍区暂未适配，可通过完整诊断反馈本次问题',
    actionLabel: null,
  ),
  _ => null,
};

({String title, String message, String? actionLabel})? _authTemplate(
  AuthFailureReason? reason,
) => switch (reason) {
  AuthFailureReason.identityMismatch => (
    title: '登录身份核对失败',
    message: '学校返回的身份与本次登录账号不匹配，请重新登录；若仍失败，请通过错误详情反馈本次问题',
    actionLabel: null,
  ),
  AuthFailureReason.captchaExpired => (
    title: '登录验证已失效',
    message: '请刷新验证码后重新验证；验证窗口已关闭时，请重新登录',
    actionLabel: null,
  ),
  AuthFailureReason.verificationIncomplete => (
    title: '登录验证未通过',
    message: '请检查登录信息并重新验证，当前无法确定是密码还是验证码有误',
    actionLabel: null,
  ),
  AuthFailureReason.loginPageInvalid => (
    title: '无法识别登录页面',
    message: '应用无法处理当前登录页面，请通过错误详情反馈本次问题',
    actionLabel: null,
  ),
  AuthFailureReason.redirectInvalid => (
    title: '登录跳转异常',
    message: '登录跳转未能完成，请通过错误详情反馈本次问题',
    actionLabel: null,
  ),
  AuthFailureReason.identityResponseInvalid => (
    title: '无法确认登录身份',
    message: '学校返回的身份信息无法核验，请通过错误详情反馈本次问题',
    actionLabel: null,
  ),
  null => null,
};
