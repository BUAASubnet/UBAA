import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/recovery.dart'
    show pumpRecoveryUntil, widgetAccounts;
import 'package:ubaa_ui/ubaa_ui.dart';
import '../support/host/fakes.dart' show fixtureSafeHostPhoto;
import '../support/host/recording_backend.dart' show FixtureRecordingBackend;
import '../support/host_harness.dart';

void _registerWriteCoordinationTests() {
  testWidgets('位置等待期间注销后不再调用博雅业务写入', (tester) async {
    final accounts = await widgetAccounts(tester);
    final backend = FixtureRecordingBackend()..signedIn = true;
    final location = _DeferredHostLocation();
    await tester.pumpWidget(
      buildTestHost(
        backend: backend.adapter,
        localAccountStore: accounts,
        locationProvider: location,
        permissionGateway: MemoryPermissionGateway(
          initial: <PlatformPermission, PlatformPermissionStatus>{
            PlatformPermission.foregroundLocation:
                PlatformPermissionStatus.granted,
          },
        ),
      ),
    );
    await accounts.settle(tester);
    await tester.pumpAndSettle();
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    final pending = shell.details.onBykcSign!(
      const BykcSignAction(
        courseId: 41003,
        kind: BykcSignKind.signIn,
        eligibility: ActionEligibility.allowed,
        requiresCoordinates: true,
      ),
    );
    await tester.pump();
    expect(location.started, isTrue);
    await tester.runAsync(() async {
      final logout = shell.session.onLogout();
      await pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaLoginView).evaluate().isNotEmpty,
      );
      await logout;
    });
    location.pending.complete(PlatformLocation(lat: 39.9, lng: 116.3));
    await expectLater(pending, throwsA(isA<UiError>()));
    await tester.pumpAndSettle();
    expect(backend.writeOperations, isEmpty);
    expect(find.byType(UbaaLoginView), findsOneWidget);
  });

  testWidgets('照片等待期间注销后继续表单不再调用阳光打卡写入', (tester) async {
    final accounts = await widgetAccounts(tester);
    final backend = FixtureRecordingBackend()..signedIn = true;
    backend.client.remoteCoreData[CoreSlotId.ygdk] =
        const FeatureResult.success(
          summary: '已加载',
          details: <FeatureDetail>[
            FeatureDetail(
              title: '跑步项目',
              actions: <FeatureAction>[
                YgdkSubmitAction(
                  classifyId: 31,
                  itemId: 7,
                  eligibility: ActionEligibility.allowed,
                ),
              ],
            ),
          ],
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
    await tester.tap(find.widgetWithText(Card, '阳光打卡'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(OutlinedButton, '阳光打卡'));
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
      final logout = shell.session.onLogout();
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

class _DeferredHostLocation implements PlatformLocationProvider {
  final pending = Completer<PlatformLocation?>();
  bool started = false;

  @override
  bool get isAvailable => true;

  @override
  Future<PlatformLocation?> currentLocation() {
    started = true;
    return pending.future;
  }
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
