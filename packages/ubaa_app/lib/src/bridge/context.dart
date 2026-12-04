import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';

/// 单个后端的客户端与状态所有者；领域适配显式借用，不依赖组合入口。
class BridgeContext {
  BridgeContext(this.client, {this.configDirectory});
  final BridgeClient client;
  final String? configDirectory;
  SharedAccountBinding? sharedAccount;
  BridgeSharedAccount? nativeAccount;
  bool closed = false;
  void Function(bool?)? onAcademicIdentity;
  ({String? accountId, bool graduate})? academicIdentity;

  AccountScope knownAccountScope = AccountScope.initial;
  int accountScopeGeneration = 0;
  String? _scopeUsername;

  void selectAccountScopeOwner(String username) {
    if (_scopeUsername != null &&
        _scopeUsername!.toLowerCase() != username.trim().toLowerCase()) {
      resetAccountScope();
    }
    _scopeUsername = username.trim();
  }

  void resetAccountScope() {
    accountScopeGeneration++;
    knownAccountScope = AccountScope.initial;
    academicIdentity = null;
    _scopeUsername = null;
  }

  void recordCampusProfile({
    required String? identity,
    required String? department,
  }) {
    final name = department?.trim();
    final campus = name == null || name.isEmpty
        ? null
        : const ['杭州', '中法航空', '中法未来'].any(name.contains)
        ? CampusArea.hangzhou
        : CampusArea.beijing;
    if (campus != null) {
      knownAccountScope = knownAccountScope.copyWith(detectedCampus: campus);
    }
    final graduate = switch (identity?.trim()) {
      '本科生' => false,
      '研究生' || '硕士研究生' || '博士研究生' => true,
      _ => null,
    };
    if (graduate != null) recordAcademicIdentity(graduate);
  }

  void recordAcademicIdentity(bool value) {
    knownAccountScope = knownAccountScope.copyWith(
      academic: value ? StudentKind.graduate : StudentKind.undergraduate,
    );
    academicIdentity = (accountId: cache.account?.id, graduate: value);
    onAcademicIdentity?.call(value);
  }

  final cache = BridgeCacheState();
  final authentication = BridgeAuthenticationState();
}

/// 账号句柄、失效代次与串行队列始终属于同一缓存上下文。
class BridgeCacheState {
  BridgeOfflineCache? handle;
  LocalAccount? account;
  Future<void> tail = Future<void>.value();
  final Object scopeKey = Object();
  int generation = 0;
  String? targetAccountId;
}

/// 每条交互挑战只能由创建它的后端实例消费或取消。
class BridgeAuthenticationState {
  int generation = 0;
  BridgeInteractiveLogin? login;
  LoginVerificationState? state;
  final Map<ConnectionMode, BridgeCaptchaChallenge> challenges = {};
}
