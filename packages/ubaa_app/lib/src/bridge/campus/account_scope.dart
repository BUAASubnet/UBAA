import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../contracts/backend.dart';
import '../context.dart';
import '../support/mapping.dart' show bridgeMapError;

mixin BridgeAccountScopeBackend implements AccountScopeBackend {
  BridgeContext get courseHubContext;

  @override
  Future<AccountScope> accountScope() =>
      _readScope((client) => client.accountScope(), (known) => known);

  @override
  Future<AccountScope> setCampusPreference(CampusPreference preference) =>
      _readScope(
        (client) => client.setCampusPreference(
          preference: switch (preference) {
            CampusPreference.auto => BridgeCampusPreference.auto,
            CampusPreference.beijing => BridgeCampusPreference.beijing,
            CampusPreference.hangzhou => BridgeCampusPreference.hangzhou,
          },
        ),
        (known) => courseHubContext.knownAccountScope = known.copyWith(
          campusPreference: preference,
        ),
      );

  Future<AccountScope> _readScope(
    Future<BridgeAccountScope> Function(BridgeClient) read,
    AccountScope Function(AccountScope) legacy,
  ) async {
    final context = courseHubContext;
    final client = context.client;
    final generation = context.accountScopeGeneration;
    if (client.contractVersion() < 96) return legacy(context.knownAccountScope);
    try {
      final value = await read(client);
      if (generation != context.accountScopeGeneration) {
        throw const BackendException(UbaaErrorCode.operationConflict);
      }
      final known = context.knownAccountScope;
      return AccountScope(
        academic: switch (value.academic) {
          BridgeStudentKind.undergraduate => StudentKind.undergraduate,
          BridgeStudentKind.graduate => StudentKind.graduate,
          null => known.academic,
        },
        detectedCampus: switch (value.detectedCampus) {
          BridgeCampusArea.beijing => CampusArea.beijing,
          BridgeCampusArea.hangzhou => CampusArea.hangzhou,
          null => known.detectedCampus,
        },
        campusPreference: switch (value.campusPreference) {
          BridgeCampusPreference.auto => CampusPreference.auto,
          BridgeCampusPreference.beijing => CampusPreference.beijing,
          BridgeCampusPreference.hangzhou => CampusPreference.hangzhou,
        },
      );
    } on BridgeError catch (error, stack) {
      Error.throwWithStackTrace(bridgeMapError(error), stack);
    }
  }
}
