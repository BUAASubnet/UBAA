import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show PanicException;
import 'package:ubaa_bindings/ubaa_bindings.dart' show BridgeError;
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';

import '../bridge/bridge_exceptions.dart';
import '../bridge/support/mapping.dart';

/// 兼容应用入口；展示模板和恢复策略只由 platform 的映射器拥有。
class UbaaErrorMapper {
  const UbaaErrorMapper._();

  static UiError fromCode(UbaaErrorCode code) =>
      const UiErrorMapper().fromCore(CoreErrorPayload(code: code));

  static UiError fromException(BackendException error, {FeatureId? feature}) =>
      const UiErrorMapper().fromCore(
        CoreErrorPayload(
          code: error.code,
          kind: error.kind,
          retryable: error.retryable,
          resolvedRoute: error.resolvedRoute,
          routeDecision: error.routeDecision,
          issueId: error.issueId,
          authStage: error.authStage,
          authReason: error.authReason,
          diagnostic: error.diagnostic,
          cacheFailure: error.cacheFailure,
        ),
        feature: feature,
      );

  /// 不把异常正文作为用户提示；已验证的 typed 错误保留机器元数据。
  static UiError fromObject(Object error) => switch (error) {
    BackendException value => fromException(value),
    BridgeError value => fromException(bridgeMapError(value)),
    PanicException _ => fromCode(UbaaErrorCode.internalError),
    UiError value => value,
    _ => const UiErrorMapper().fromException(error),
  };
}
