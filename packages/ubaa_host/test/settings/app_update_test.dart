import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../support/host_harness.dart';

void main() {
  testWidgets('动态功能遇到 updateRequired 错误时在宿主中正常映射且不崩溃', (tester) async {
    final client = FakeBridgeSessionClient()
      ..onFetchCoreSlot = (_, _, _) async {
        throw const BackendException(UbaaErrorCode.updateRequired);
      }
      ..onFetchDynamicSlot = (_, _, _) async {
        throw const BackendException(UbaaErrorCode.updateRequired);
      };
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
        ),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(
            id: 'fixture-user',
            username: 'fixture-user',
          ),
        ),
        preferenceValues: acceptedPrivacyPreferences(),
      ),
    );
    await tester.pumpAndSettle();

    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    await shell.reads.onRetryFeature(FeatureId.grades);
    await tester.pumpAndSettle();
    final gradesSnap = shell.reads.snapshotListenables[FeatureId.grades]!.value;
    expect(gradesSnap.error?.code, UbaaErrorCode.updateRequired);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
