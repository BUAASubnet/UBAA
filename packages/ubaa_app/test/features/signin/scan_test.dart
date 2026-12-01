import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../support/controller/fakes.dart';

const _target = '排课甲';
const _scan = '脱敏扫码样本';

void main() {
  test('同课扫码只提交一次并刷新首页和今日课程列表', () async {
    final (controller, backend) = await _start();
    final agendaEpoch = controller.agendaProjectionEpoch;
    expect(
      await _submit(controller, confirm: () async => fail('同课无需确认')),
      isTrue,
    );
    expect(backend.parsed, [_scan]);
    expect(backend.writes, [_scan]);
    expect(backend.reads, 1);
    expect(_signStatus(controller.snapshots[FeatureId.signin]!), 1);
    expect(_signStatus(controller.homeSnapshots[FeatureId.signin]!), 1);
    expect(controller.agendaProjectionEpoch, greaterThan(agendaEpoch));
  });

  test('取消扫码不会解析、提交或读取课程', () async {
    final (controller, backend) = await _start();
    expect(await _submit(controller, scan: () async => null), isFalse);
    expect(backend.parsed, isEmpty);
    expect(backend.writes, isEmpty);
    expect(backend.reads, 0);
  });

  test('非法二维码仅本地报错，隐藏异常正文', () async {
    final (controller, backend) = await _start();
    backend.parseError = const BackendException(
      UbaaErrorCode.invalidInput,
      detail: _scan,
    );
    await expectLater(
      _submit(controller),
      throwsA(_error(UbaaErrorCode.invalidInput, '该二维码不含有效的 iClass 签到信息')),
    );
    expect(backend.parsed, [_scan]);
    expect(backend.writes, isEmpty);
    expect(backend.reads, 0);
  });

  for (final confirmed in [false, true]) {
    test('扫描另一排课时等待确认（确认结果 $confirmed）', () async {
      final (controller, backend) = await _start();
      backend.scannedCourse = '排课乙';
      var confirmations = 0;
      expect(
        await _submit(
          controller,
          confirm: () async {
            confirmations++;
            expect(backend.writes, isEmpty);
            expect(backend.reads, 0);
            return confirmed;
          },
        ),
        confirmed,
      );
      expect(confirmations, 1);
      expect(backend.writes, confirmed ? [_scan] : isEmpty);
      expect(backend.reads, confirmed ? 1 : 0);
    });
  }

  for (final (error, message) in [
    (UbaaErrorCode.authenticationRequired, 'i 北航原生登录会话'),
    (UbaaErrorCode.outcomeUnknown, '刷新今日课程核对'),
    (UbaaErrorCode.invalidInput, '该二维码不含有效的 iClass 签到信息'),
  ]) {
    test('提交错误 ${error.name} 提示后结束且不重试', () async {
      final (controller, backend) = await _start();
      backend.send = () async => throw BackendException(error, detail: _scan);
      await expectLater(_submit(controller), throwsA(_error(error, message)));
      expect(backend.writes, [_scan]);
      expect(backend.reads, 0);
    });
  }

  test('学校返回签到失败时提示失败且不重试', () async {
    final (controller, backend) = await _start();
    backend.send = () async => false;
    await expectLater(
      _submit(controller),
      throwsA(_error(UbaaErrorCode.businessRejected, '学校未接受本次签到')),
    );
    expect(backend.writes, [_scan]);
    expect(backend.reads, 0);
  });

  test('第二个入口不能重复扫码或提交', () async {
    final (controller, backend) = await _start();
    final sending = Completer<void>();
    final reply = Completer<bool>();
    backend.send = () {
      sending.complete();
      return reply.future;
    };
    final first = _submit(controller);
    await sending.future;
    expect(controller.writeCoordinator.hasPendingOperation, isTrue);
    expect(
      await _submit(controller, scan: () async => fail('不能重复扫码')),
      isFalse,
    );
    reply.complete(true);
    expect(await first, isTrue);
    expect(backend.writes, [_scan]);
  });

  test('在另一门课的确认期间退出账号时停止提交', () async {
    final (controller, backend) = await _start();
    backend.scannedCourse = '排课乙';
    expect(
      await _submit(
        controller,
        confirm: () async {
          await controller.logout();
          return true;
        },
      ),
      isFalse,
    );
    expect(backend.writes, isEmpty);
    expect(backend.reads, 0);
  });

  test('成功后读回失败仍保留已确认的提交结果', () async {
    final (controller, backend) = await _start();
    backend.read = () async =>
        throw const BackendException(UbaaErrorCode.networkError);
    expect(await _submit(controller), isTrue);
    expect(backend.writes, [_scan]);
    expect(backend.reads, 1);
  });

  test('签到读回不复用提交前启动的状态读取', () async {
    final (controller, backend) = await _start();
    final reading = Completer<void>();
    final old = Completer<FeatureResult>();
    backend.read = () {
      reading.complete();
      return old.future;
    };
    final oldResult = expectLater(
      controller.checkSigninSigned(_target),
      throwsA(isA<BackendException>()),
    );
    await reading.future;
    backend.read = () async => _result(1);
    final newResult = _submit(controller);
    await Future<void>.delayed(Duration.zero);
    old.complete(_result(0));
    await oldResult;
    expect(await newResult, isTrue);
    expect(backend.reads, 2);
    expect(_signStatus(controller.snapshots[FeatureId.signin]!), 1);
  });
}

Matcher _error(UbaaErrorCode code, String message) => isA<UiError>()
    .having((error) => error.code, '错误类型', code)
    .having((error) => error.message, '提示', contains(message))
    .having((error) => error.technicalDetail, '技术细节', isNull);

Future<bool> _submit(
  AppController controller, {
  Future<String?> Function()? scan,
  Future<bool> Function()? confirm,
}) => controller.scanSignin(
  actionTarget: _target,
  scan: scan ?? () async => _scan,
  confirmMismatch: confirm ?? () async => fail('无需确认'),
);

Future<(AppController, _ScanBackend)> _start() async {
  final backend = _ScanBackend();
  final controller = AppController(backend: backend);
  addTearDown(controller.dispose);
  await controller.initialize();
  await controller.refreshHome(only: [FeatureId.signin]);
  return (controller, backend);
}

int? _signStatus(FeatureSnapshot snapshot) =>
    (snapshot.details.single.presentation as SigninPresentation).signStatus;

FeatureResult _result(int status) => FeatureResult.success(
  resolvedRoute: ConnectionMode.direct,
  details: [
    FeatureDetail(
      title: '课程',
      presentation: SigninPresentation(
        courseId: '展示课程',
        actionTarget: _target,
        classBeginTime: '08:00',
        classEndTime: '09:40',
        signStatus: status,
      ),
    ),
  ],
);

final class _ScanBackend extends FixtureSigninWriteBackend
    implements SigninScanBackend, SigninReadbackBackend {
  final parsed = <String>[];
  final writes = <String>[];
  int reads = 0;
  String scannedCourse = _target;
  BackendException? parseError;
  Future<bool> Function() send = () async => true;
  Future<FeatureResult> Function() read = () async => _result(1);

  @override
  ScannedSigninQr parseSigninScanQr(String raw) {
    parsed.add(raw);
    if (parseError case final error?) throw error;
    return ScannedSigninQr(courseId: scannedCourse, timestamp: '1700000000000');
  }

  @override
  Future<bool> performSigninScan(String qrContent) {
    writes.add(qrContent);
    return send();
  }

  @override
  Future<FeatureResult> readSigninAfterWrite() {
    reads++;
    return read();
  }

  @override
  Future<FeatureResult> loadFeature(FeatureId feature) async =>
      feature == FeatureId.signin ? _result(0) : const FeatureResult.empty();
}
