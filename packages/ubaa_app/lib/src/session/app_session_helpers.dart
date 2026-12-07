import 'dart:typed_data';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';

import '../bridge/support/mapping.dart';
import '../controller/error_mapper.dart';

UiError resolveLoginFailureUiError(BridgeLoginOutcome outcome) {
  final err = outcome.routes
      .map((r) => r.error)
      .whereType<BridgeSafeError>()
      .firstOrNull;
  return err == null
      ? UbaaErrorMapper.fromCode(UbaaErrorCode.authenticationRequired)
      : UbaaErrorMapper.fromCode(
          UbaaErrorCode.values.firstWhere(
            (c) => c.wireName == err.code || c.name == err.code,
            orElse: () => UbaaErrorCode.authenticationRequired,
          ),
        );
}

Future<void> persistLoginCredentials({
  required CredentialVault? vault,
  required LoginInput input,
  required String username,
}) async {
  if (vault == null) return;
  if (input.rememberPassword) {
    await vault.save(
      Credential(
        username: username,
        password: input.password,
        autoLogin: input.autoLogin,
      ),
    );
    return;
  }
  try {
    await vault.clear();
  } on Object {}
}

Future<(LocalAccount, Uint8List)> retainLoginAccount({
  required LocalAccountStore? store,
  required String username,
}) async {
  var account = LocalAccount(id: username, username: username);
  if (store != null) {
    final retained = await store.retain(username, retainSession: true);
    account = retained.account ?? account;
    final cacheKey = await store.cacheKey(account);
    return (account, cacheKey);
  }
  return (account, Uint8List(32));
}

UserSummary? mergeSessionUserSummary({
  required String? activeUsername,
  UserSummary? base,
  UserSummary? override,
  PortalIdentity? identity,
}) {
  final username =
      bridgeNonBlank(activeUsername) ??
      bridgeNonBlank(base?.username) ??
      bridgeNonBlank(override?.username);
  if (username == null) return null;
  return UserSummary(
    username: username,
    displayName:
        bridgeNonBlank(override?.displayName) ??
        bridgeNonBlank(base?.displayName),
    department:
        bridgeNonBlank(identity?.department) ??
        bridgeNonBlank(override?.department) ??
        bridgeNonBlank(base?.department),
    schoolId:
        bridgeNonBlank(override?.schoolId) ?? bridgeNonBlank(base?.schoolId),
    email: bridgeNonBlank(override?.email) ?? bridgeNonBlank(base?.email),
    phone: bridgeNonBlank(override?.phone) ?? bridgeNonBlank(base?.phone),
    idCardTypeName:
        bridgeNonBlank(identity?.identity) ??
        bridgeNonBlank(override?.idCardTypeName) ??
        bridgeNonBlank(base?.idCardTypeName),
    accountScope:
        bridgeNonBlank(override?.accountScope) ??
        bridgeNonBlank(base?.accountScope),
    profileEvidence: override?.profileEvidence ?? base?.profileEvidence,
    profileRoute: override?.profileRoute ?? base?.profileRoute,
    profileNotice: override?.profileNotice ?? base?.profileNotice,
  );
}
