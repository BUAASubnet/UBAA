import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_test_support/recovery.dart' show widgetAccounts;
import 'package:ubaa_app/ui.dart';
import '../support/host/fakes.dart' show fixtureSafeHostPhoto;
import '../support/host/recording_backend.dart' show FixtureRecordingBackend;
import '../support/host_harness.dart';

void _registerCapabilityGateTests() {
  testWidgets('共享宿主在照片选择器不可用时整组关闭阳光打卡能力', (tester) async {
    final accounts = await widgetAccounts(tester);
    final backend = FixtureRecordingBackend()..signedIn = true;
    await tester.pumpWidget(
      buildTestHost(
        backend: backend.adapter,
        localAccountStore: accounts,
        photoPicker: const UnavailablePhotoPicker(),
        permissionGateway: MemoryPermissionGateway(),
        initialDestination: UiDestination.campus,
      ),
    );
    await accounts.settle(tester);
    await tester.pumpAndSettle();

    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    expect(shell.host.ygdkSubmit, isNull);
    expect(shell.host.ygdkPickPhoto, isNull);
    expect(shell.host.ygdkCapturePhoto, isNull);
  });

  testWidgets('共享宿主在权限网关缺失时整组关闭阳光打卡能力', (tester) async {
    final accounts = await widgetAccounts(tester);
    final backend = FixtureRecordingBackend()..signedIn = true;
    await tester.pumpWidget(
      buildTestHost(
        backend: backend.adapter,
        localAccountStore: accounts,
        photoPicker: MemoryPhotoPicker(photo: fixtureSafeHostPhoto),
        initialDestination: UiDestination.campus,
      ),
    );
    await accounts.settle(tester);
    await tester.pumpAndSettle();

    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    expect(shell.host.ygdkSubmit, isNull);
    expect(shell.host.ygdkPickPhoto, isNull);
    expect(shell.host.ygdkCapturePhoto, isNull);
  });

  testWidgets('共享宿主把提交异常隔离为 domain UiError', (tester) async {
    final accounts = await widgetAccounts(tester);
    final backend = FixtureRecordingBackend()..signedIn = true;
    await tester.pumpWidget(
      buildTestHost(backend: backend.adapter, localAccountStore: accounts),
    );
    await accounts.settle(tester);
    await tester.pumpAndSettle();
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    const targets = <EvaluationSubmitTarget>[
      EvaluationSubmitTarget(rwid: 'r1', wjid: 'w1', kcdm: 'c1'),
    ];

    backend.writeFailure = const BackendException(UbaaErrorCode.networkError);
    await expectLater(
      shell.host.evaluationSubmit!(targets),
      throwsA(
        isA<UiError>().having(
          (error) => error.code,
          'code',
          UbaaErrorCode.networkError,
        ),
      ),
    );

    backend.writeFailure = StateError('/private/token=secret');
    await expectLater(
      shell.host.evaluationSubmit!(targets),
      throwsA(
        isA<UiError>().having(
          (error) => error.code,
          'code',
          UbaaErrorCode.internalError,
        ),
      ),
    );
  });
}

void main() {
  _registerCapabilityGateTests();
}
