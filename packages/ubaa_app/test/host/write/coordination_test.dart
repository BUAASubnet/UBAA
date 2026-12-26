import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_test_support/fake_bridge.dart'
    show MemoryLocalAccountStore;
import 'package:ubaa_test_support/recovery.dart'
    show pumpRecoveryUntil, widgetAccounts;
import 'package:ubaa_app/ui.dart';
import '../support/host/fakes.dart' show fixtureSafeHostPhoto;
import '../support/host/recording_backend.dart' show FixtureRecordingBackend;
import '../support/host_harness.dart';

void _registerWriteCoordinationTests() {
  for (final next in ['student-fixture', 'student-peer']) {
    testWidgets('注销后登录 $next，旧博雅回调不能交给新会话', (tester) async {
      final backend = FixtureRecordingBackend();
      await tester.pumpWidget(
        buildTestHost(
          backend: backend.adapter,
          credentialVault: MemoryCredentialVault(),
          localAccountStore: MemoryLocalAccountStore(),
        ),
      );
      Future<UbaaMainShell> login(String user) async {
        await tester.pumpAndSettle();
        final view = tester.widget<UbaaLoginView>(find.byType(UbaaLoginView));
        view.onUsernameChanged(user);
        view.onPasswordChanged('fixture-password');
        view.onSubmit();
        await tester.pump();
        final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
        expect(shell.host.user?.username, user);
        return shell;
      }

      const action = BykcSignAction(
        courseId: 41003,
        kind: BykcSignKind.signIn,
        eligibility: ActionEligibility.allowed,
        requiresCoordinates: false,
      );
      final first = await login('student-fixture');
      final stale = first.host.bykcSign!;
      await pumpHostLogout(tester, first.host.logout);
      final current = await login(next);
      await expectLater(
        stale(action),
        throwsA(
          isA<UiError>().having(
            (e) => e.code,
            'code',
            UbaaErrorCode.operationConflict,
          ),
        ),
      );
      expect(backend.writeOperations, isEmpty);
      await current.host.bykcSign!(action);
      expect(backend.writeOperations, [WriteOperation.bykcSignCourse]);
    });
  }

  testWidgets('照片等待期间注销后继续表单不再调用阳光打卡写入', (tester) async {
    final accounts = await widgetAccounts(tester);
    final backend = FixtureRecordingBackend()..signedIn = true;
    backend.client.remoteCoreData[CoreSlotId.ygdk] =
        const ReadResult<YgdkOverview>(
          resolvedRoute: ConnectionMode.direct,
          data: YgdkOverview(
            complete: true,
            retainedCounts: false,
            summary: YgdkTermSummary(termCount: 0, termCountUnobserved: false),
            classifyId: 31,
            classifyName: '体育',
            defaultItemId: 7,
            defaultItemName: '跑步项目',
            items: <YgdkItem>[
              YgdkItem(
                itemId: 7,
                name: '跑步项目',
                submitEligibility: ActionEligibility.allowed,
                submitTarget: YgdkSubmitTarget(classifyId: 31, itemId: 7),
              ),
            ],
          ),
        );
    final picker = _DeferredHostPhotoPicker();
    await tester.pumpWidget(
      buildTestHost(
        backend: backend.adapter,
        localAccountStore: accounts,
        photoPicker: picker,
        permissionGateway: MemoryPermissionGateway(
          initial: <PlatformPermission, PlatformPermissionStatus>{
            PlatformPermission.photos: PlatformPermissionStatus.granted,
          },
        ),
        initialDestination: UiDestination.campus,
      ),
    );
    await accounts.settle(tester);
    await tester.pumpAndSettle();
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    final ygdkCard = find.widgetWithText(Card, '阳光打卡');
    await tester.ensureVisible(ygdkCard);
    await tester.pumpAndSettle();
    await tester.tap(ygdkCard);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('新增打卡'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: find.byType(Dialog), matching: find.text('填写阳光打卡信息')),
      findsOneWidget,
    );
    await tester.enterText(
      find.widgetWithText(TextField, '开始时间'),
      '2026-09-05 08:00',
    );
    await tester.enterText(
      find.widgetWithText(TextField, '结束时间'),
      '2026-09-05 09:00',
    );
    await tester.ensureVisible(find.text('选择照片'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选择照片'));
    await tester.pump();
    expect(picker.started, isTrue);

    await tester.runAsync(() async {
      final logout = shell.host.logout();
      await pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaLoginView).evaluate().isNotEmpty,
      );
      await logout;
    });
    await tester.pumpAndSettle();
    expect(backend.logoutCalls, 1);
    expect(find.byType(UbaaMainShell), findsNothing);
    picker.pending.complete(fixtureSafeHostPhoto);
    await tester.pumpAndSettle();
    expect(find.text('提交打卡'), findsNothing);
    expect(find.text('填写阳光打卡信息'), findsNothing);
    expect(backend.writeOperations, isEmpty);
    expect(find.byType(UbaaLoginView), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

class _DeferredHostPhotoPicker implements PlatformPhotoPicker {
  final pending = Completer<YgdkPhotoInput?>();
  bool started = false;

  @override
  bool get isAvailable => true;

  @override
  Future<YgdkPhotoInput?> pickPhoto() {
    started = true;
    return pending.future;
  }
}

void main() {
  _registerWriteCoordinationTests();
}
