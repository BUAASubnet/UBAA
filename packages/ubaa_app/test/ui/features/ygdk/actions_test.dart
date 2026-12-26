import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart' show CoreErrorPayload, UiErrorMapper;
import 'package:ubaa_app/ui.dart';
import '../../support/ui/ygdk_writes.dart'
    show
        fixtureOpenAndFillYgdkForm,
        fixtureOpenYgdkDetails,
        fixturePumpYgdkShell,
        fixtureValidYgdkPhoto,
        fixtureYgdkSnapshots,
        fixtureYgdkStore;
import '../../support/write_harness.dart';

void _registerYgdkWriteResultTests() {
  testWidgets('阳光表单底部按钮不被上一操作的SnackBar遮挡', (tester) async {
    await fixturePumpYgdkShell(
      tester,
      key: const ValueKey('snackbar-footer'),
      submit: (_) async => throw StateError('不应提交'),
      picker: fixtureValidYgdkPhoto,
    );
    await tester.pumpAndSettle();
    await fixtureOpenYgdkDetails(tester);
    await tester.tap(find.byTooltip('新增打卡'));
    await tester.pumpAndSettle();
    final button = find.widgetWithText(FilledButton, '提交打卡');
    ScaffoldMessenger.of(tester.element(button)).showSnackBar(
      const SnackBar(content: Text('上一操作结果'), duration: Duration(minutes: 1)),
    );
    await tester.pumpAndSettle();
    expect(button.hitTestable(), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('阳光打卡缺少 submit 或 picker 时隐藏入口且提交前能力丢失失败关闭', (tester) async {
    for (final missing in ['submit', 'picker']) {
      await fixturePumpYgdkShell(
        tester,
        key: ValueKey('missing-$missing'),
        submit: missing == 'submit'
            ? null
            : (_) async => throw StateError('不应提交'),
        picker: missing == 'picker' ? null : fixtureValidYgdkPhoto,
      );
      await fixtureOpenYgdkDetails(tester);
      expect(
        find.byTooltip('新增打卡'),
        findsNothing,
        reason: '缺少 $missing 时必须 fail-closed',
      );

      final missingCapability = ValueNotifier<String?>(null);
      var submitCalls = 0;
      final store = fixtureYgdkStore();
      await tester.pumpWidget(
        MaterialApp(
          theme: UbaaTheme.light(),
          home: ValueListenableBuilder<String?>(
            valueListenable: missingCapability,
            builder: (context, unavailable, _) => coordinatedShell(
              key: ValueKey('confirm-missing-$missing'),
              user: const UserSummary(username: 'student'),
              store: store,
              snapshots: fixtureYgdkSnapshots(),
              onRefresh: () async {},
              onRetryFeature: (_) async {},
              onSubmitYgdk: unavailable == 'submit'
                  ? null
                  : (_) async {
                      submitCalls++;
                      return const ActionResult(
                        operation: WriteOperation.ygdkSubmit,
                        success: true,
                        message: '不应提交',
                      );
                    },
              onPickYgdkPhoto: unavailable == 'picker'
                  ? null
                  : fixtureValidYgdkPhoto,
              onLogout: () async {},
              onLogoutAndClearAccount: () async {},
            ),
          ),
        ),
      );

      await fixtureOpenAndFillYgdkForm(tester);
      missingCapability.value = missing;
      await tester.pump();
      await tester.tap(find.text('提交打卡'));
      await tester.pumpAndSettle();

      expect(submitCalls, 0, reason: '缺少 $missing 时不得调用 submit');
      await tester.pumpWidget(const SizedBox.shrink());
      missingCapability.dispose();
    }
  });

  testWidgets('阳光打卡直写超时失败时直接提示错误且不触发完成回调', (tester) async {
    var completedCalls = 0;
    await fixturePumpYgdkShell(
      tester,
      key: const ValueKey<String>('thrown-direct-timeout'),
      picker: fixtureValidYgdkPhoto,
      submit: (_) async => throw const UiError(
        code: UbaaErrorCode.timeout,
        title: '提交超时',
        message: '请求超时，请刷新确认后再试',
        retryable: false,
      ),
      onWriteCompleted: (_) async => completedCalls++,
    );

    await fixtureOpenAndFillYgdkForm(tester);
    await tester.tap(find.text('提交打卡'));
    await tester.pumpAndSettle();

    expect(completedCalls, 0);
    expect(find.text('请求超时，请刷新确认后再试'), findsOneWidget);
    expect(find.textContaining('已核对'), findsNothing);
  });

  testWidgets('阳光打卡照片上传不可用时明确不自动重试且提示失败', (tester) async {
    var submitCalls = 0;
    await fixturePumpYgdkShell(
      tester,
      key: const ValueKey<String>('upload-unavailable'),
      picker: fixtureValidYgdkPhoto,
      submit: (_) async {
        submitCalls++;
        return const ActionResult(
          operation: WriteOperation.ygdkSubmit,
          success: false,
          message: '照片上传失败，打卡未提交，请重试',
        );
      },
    );

    await fixtureOpenAndFillYgdkForm(tester);
    await tester.tap(find.text('提交打卡'));
    await tester.pumpAndSettle();

    expect(submitCalls, 1);
    expect(find.text('照片上传失败，打卡未提交，请重试'), findsOneWidget);
  });

  testWidgets('照片上传业务认证拒绝提示刷新打卡页面', (tester) async {
    var submitCalls = 0;
    final error = const UiErrorMapper().fromCore(
      CoreErrorPayload(
        code: UbaaErrorCode.authenticationRequired,
        kind: UbaaErrorKind.authentication,
        retryable: false,
        diagnostic: ErrorDiagnostic.parse(
          '{"source":"crates/ubaa_core/src/features/ygdk/upload.rs:110",'
          '"stage":"ygdk_photo_upload","reason":"ygdk_photo_upload_session_required"}',
        ),
      ),
    );
    await fixturePumpYgdkShell(
      tester,
      key: const ValueKey<String>('upload-authentication'),
      picker: fixtureValidYgdkPhoto,
      submit: (_) async {
        submitCalls++;
        throw error;
      },
    );

    await fixtureOpenAndFillYgdkForm(tester);
    await tester.tap(find.text('提交打卡'));
    await tester.pumpAndSettle();

    expect(submitCalls, 1);
    expect(find.text('阳光打卡会话已失效，打卡未提交，请刷新打卡页面后重新操作'), findsOneWidget);
    expect(error.actionLabel, isNull);
  });

  testWidgets('阳光打卡表单不洗白时间文件名或 MIME 原始输入', (tester) async {
    YgdkSubmitInput? submittedInput;
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: coordinatedShell(
          user: const UserSummary(username: 'student'),
          store: fixtureYgdkStore(),
          snapshots: fixtureYgdkSnapshots(),
          onRefresh: () async {},
          onRetryFeature: (_) async {},
          onSubmitYgdk: (input) async {
            submittedInput = input;
            return const ActionResult(
              operation: WriteOperation.ygdkSubmit,
              success: true,
              message: '已提交',
            );
          },
          onPickYgdkPhoto: () async => const YgdkPhotoInput(
            bytes: <int>[1, 2, 3],
            fileName: ' photo.png ',
            mimeType: ' IMAGE/PNG ',
          ),
          onLogout: () async {},
          onLogoutAndClearAccount: () async {},
        ),
      ),
    );

    await fixtureOpenAndFillYgdkForm(tester);
    await tester.enterText(
      find.widgetWithText(TextField, '开始时间'),
      ' 2026-09-01 08:00 ',
    );
    await tester.enterText(
      find.widgetWithText(TextField, '结束时间'),
      ' 2026-09-01 09:00 ',
    );
    await tester.tap(find.text('提交打卡'));
    await tester.pumpAndSettle();

    expect(submittedInput?.startTime, ' 2026-09-01 08:00 ');
    expect(submittedInput?.endTime, ' 2026-09-01 09:00 ');
    expect(submittedInput?.photo.fileName, ' photo.png ');
    expect(submittedInput?.photo.mimeType, ' IMAGE/PNG ');
  });
}

void main() {
  _registerYgdkWriteResultTests();
}
