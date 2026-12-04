import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/materials.dart';
import 'package:ubaa_test_support/recovery.dart' as support;

import '../../support/controller/fakes.dart';

const _target = '排课甲';
const _scan = '脱敏扫码样本';

void main() {
  test('取得签名材料后才打开扫码并在结束后释放句柄', () async {
    final (controller, backend) = await _start();
    expect(
      await _submit(
        controller,
        scan: () async {
          expect(backend.preparations, 1);
          expect(backend.writes, isEmpty);
          return _scan;
        },
      ),
      isTrue,
    );
    expect(backend.releases, 1);
    expect(backend.writes, [_scan]);
  });

  test('签名准备失败不打开扫码也不提交', () async {
    final (controller, backend) = await _start();
    backend.prepareError = const BackendException(
      UbaaErrorCode.upstreamChanged,
    );
    var scans = 0;
    await expectLater(
      _submit(
        controller,
        scan: () async {
          scans++;
          return _scan;
        },
      ),
      throwsA(isA<UiError>()),
    );
    expect(scans, 0);
    expect(backend.writes, isEmpty);
  });

  test('自动模式在扫码提交前恢复签到所需的 WebVPN 会话', () async {
    final (controller, backend) = await _startRecovery();
    expect(await _submit(controller), isTrue);
    expect(backend.recoveryTargets, contains(FeatureId.signin));
    expect(backend.loginRoutes, [ConnectionMode.webvpn]);
    expect(backend.writes, [_scan]);
  });

  test('签到会话已就绪时，签名准备可越过在途 Judge 读取', () async {
    final backend = _ScheduledRecoveryBackend();
    final (controller, _) = await _startRecovery(backend: backend);
    await controller.recoverSession(
      feature: FeatureId.signin,
      refreshHomeAfter: false,
    );
    backend.recoveryTargets.clear();
    final started = Completer<void>(), release = Completer<void>();
    final judge = controller.internalReadScheduler.run(
      ReadPriority.home,
      () => true,
      () {
        started.complete();
        return release.future;
      },
      lane: ReadLane.judge,
    );
    await started.future;
    final opened = Completer<void>();
    final pending = _submit(
      controller,
      scan: () async {
        opened.complete();
        return null;
      },
    );
    try {
      await Future<void>.delayed(Duration.zero);
      expect(opened.isCompleted, isTrue);
      expect(backend.invalidations, 0);
      expect(backend.recoveryTargets, isEmpty);
    } finally {
      release.complete();
      await judge;
      expect(await pending, isFalse);
    }
  });

  test('过期时只恢复并重试签名准备一次，提交认证错误不重试', () async {
    final backend = _ScheduledRecoveryBackend();
    final (controller, _) = await _startRecovery(backend: backend);
    await controller.recoverSession(
      feature: FeatureId.signin,
      refreshHomeAfter: false,
    );
    backend.recoveryTargets.clear();
    backend.webvpnReady = false;
    backend.send = () async =>
        throw const BackendException(UbaaErrorCode.authenticationRequired);
    await expectLater(
      _submit(controller),
      throwsA(_error(UbaaErrorCode.authenticationRequired, '重新登录')),
    );
    expect(backend.prepareAttempts, 2);
    expect(backend.invalidations, 1);
    expect(backend.recoveryTargets, [FeatureId.signin]);
    expect(backend.writes, [_scan]);
  });

  test('扫码暂停新首页与后台读取，取消后主动恢复调度', () async {
    final (controller, _) = await _start();
    final opened = Completer<void>(), release = Completer<String?>();
    final pending = _submit(
      controller,
      scan: () {
        opened.complete();
        return release.future;
      },
    );
    await opened.future;
    final started = <ReadPriority>[];
    Future<void> schedule(ReadPriority priority, ReadLane lane) =>
        controller.internalReadScheduler.run(priority, () => true, () async {
          started.add(priority);
        }, lane: lane);
    final home = schedule(ReadPriority.home, ReadLane.judge);
    final background = schedule(ReadPriority.background, ReadLane.academic);
    try {
      await schedule(ReadPriority.urgent, ReadLane.signin);
      await schedule(ReadPriority.writeReadback, ReadLane.spoc);
      expect(started, [ReadPriority.urgent, ReadPriority.writeReadback]);
    } finally {
      release.complete(null);
      expect(await pending, isFalse);
      await Future.wait([home, background]);
    }
    expect(started, [
      ReadPriority.urgent,
      ReadPriority.writeReadback,
      ReadPriority.home,
      ReadPriority.background,
    ]);
  });

  test('WebVPN 未就绪且未开启自动登录时不提交，也不误报原生登录', () async {
    final (controller, backend) = await _startRecovery(autoLogin: false);
    await expectLater(
      _submit(controller),
      throwsA(
        isA<UiError>()
            .having((e) => e.code, '认证错误', UbaaErrorCode.authenticationRequired)
            .having((e) => e.title, '路线认证提示', isNot('扫码需要原生登录')),
      ),
    );
    expect(backend.loginRoutes, isEmpty);
    expect(backend.writes, isEmpty);
  });

  test('签到会话恢复失败时停止，不发送签到请求', () async {
    final (controller, backend) = await _startRecovery();
    backend.recoveryError = const BackendException(UbaaErrorCode.networkError);
    await expectLater(_submit(controller), throwsA(isA<UiError>()));
    expect(backend.writes, isEmpty);
  });

  test('恢复签到会话期间退出账号后不提交', () async {
    final (controller, backend) = await _startRecovery();
    final started = Completer<void>();
    final gate = Completer<void>();
    backend.beforeRecovery = () async {
      started.complete();
      await gate.future;
    };
    final pending = _submit(controller);
    final expectation = expectLater(pending, completion(isFalse));
    await started.future;
    await controller.logout();
    gate.complete();
    await expectation;
    expect(backend.writes, isEmpty);
  });

  test('扫码期间退出账号立即释放准备句柄且返回后不提交', () async {
    final (controller, backend) = await _start();
    expect(
      await _submit(
        controller,
        scan: () async {
          expect(backend.preparations, 1);
          await controller.logout();
          expect(backend.releases, 1);
          return _scan;
        },
      ),
      isFalse,
    );
    expect(backend.writes, isEmpty);
    expect(backend.releases, 1);
  });

  test('路线切换后立即释放旧扫码占用，旧扫码返回不影响新扫码', () async {
    final (controller, backend) = await _start();
    final oldOpened = Completer<void>(), oldRelease = Completer<String?>();
    final old = _submit(
      controller,
      scan: () {
        oldOpened.complete();
        return oldRelease.future;
      },
    );
    await oldOpened.future;
    try {
      await controller.setRoutePolicy(RoutePolicy.webvpn);
      expect(backend.releases, 1);
      expect(controller.internalCanRunScheduledRead(ReadPriority.home), isTrue);

      final newOpened = Completer<void>(), newRelease = Completer<String?>();
      final scan = _submit(
        controller,
        scan: () {
          newOpened.complete();
          return newRelease.future;
        },
      );
      try {
        await Future<void>.delayed(Duration.zero);
        expect(newOpened.isCompleted, isTrue);
        oldRelease.complete(_scan);
        expect(await old, isFalse);
        expect(
          controller.internalCanRunScheduledRead(ReadPriority.home),
          isFalse,
        );
      } finally {
        newRelease.complete(null);
        expect(await scan, isFalse);
      }
    } finally {
      if (!oldRelease.isCompleted) oldRelease.complete(_scan);
      expect(await old, isFalse);
    }
    expect(backend.writes, isEmpty);
  });

  test('销毁控制器立即释放扫码准备和读取占用', () async {
    final (controller, backend) = await _start();
    final opened = Completer<void>(), release = Completer<String?>();
    final pending = _submit(
      controller,
      scan: () {
        opened.complete();
        return release.future;
      },
    );
    await opened.future;
    try {
      controller.dispose();
      expect(backend.releases, 1);
      expect(controller.internalSigninScanInFlight, isFalse);
    } finally {
      release.complete(_scan);
      expect(await pending, isFalse);
    }
    expect(backend.writes, isEmpty);
  });

  test('清理业务缓存开始时释放扫码准备，清理未完成也不提交', () async {
    final backend = _CacheClearingBackend();
    final (controller, _) = await _startRecovery(backend: backend);
    final opened = Completer<void>(), release = Completer<String?>();
    final pending = _submit(
      controller,
      scan: () {
        opened.complete();
        return release.future;
      },
    );
    await opened.future;
    final clearing = controller.clearBusinessCache(
      accountId: controller.cacheAccountId!,
    );
    await backend.clearStarted.future;
    try {
      expect(backend.releases, 1);
      expect(controller.internalSigninScanInFlight, isFalse);
      release.complete(_scan);
      expect(await pending, isFalse);
      expect(backend.writes, isEmpty);
    } finally {
      if (!release.isCompleted) release.complete(_scan);
      backend.finishClear.complete();
      await clearing;
      await pending;
    }
  });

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
    expect(backend.preparations, 1);
    expect(backend.releases, 1);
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
    (UbaaErrorCode.authenticationRequired, '重新登录'),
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

  test('原生会话失效时仅重建原生会话后重试扫码准备，不触发 CAS 恢复', () async {
    final backend = _IbuaaRecoveryBackend(
      prepareQueue: [_ibuaaNativeUnavailable()],
    )..webvpnReady = true;
    final (controller, _) = await _startRecovery(backend: backend);
    await controller.recoverSession(
      feature: FeatureId.signin,
      refreshHomeAfter: false,
    );
    backend.recoveryTargets.clear();

    expect(await _submit(controller), isTrue);
    expect(backend.reauthInputs.map((i) => i.username), ['fixture-user']);
    expect(backend.prepareAttempts, 2);
    expect(backend.recoveryTargets, isEmpty);
    expect(backend.loginRoutes, isEmpty);
    expect(backend.invalidations, 0);
    expect(backend.writes, [_scan]);
  });

  test('原生会话失效且未开启自动登录时不读取密码重认证，直接提示重新登录', () async {
    final vault = _CountingCredentialVault(
      initial: const Credential(
        username: 'fixture-user',
        password: 'synthetic',
        autoLogin: false,
      ),
    );
    final backend = _IbuaaRecoveryBackend(
      prepareQueue: [_ibuaaNativeUnavailable()],
    )..webvpnReady = true;
    final (controller, _) = await _startRecoveryWithVault(
      backend: backend,
      vault: vault,
    );
    await controller.recoverSession(
      feature: FeatureId.signin,
      refreshHomeAfter: false,
    );
    final readsBefore = vault.reads;

    await expectLater(
      _submit(controller),
      throwsA(_error(UbaaErrorCode.authenticationRequired, '登录')),
    );
    expect(backend.reauthInputs, isEmpty);
    expect(backend.prepareAttempts, 1);
    expect(backend.writes, isEmpty);
    expect(vault.reads, readsBefore + 1);
  });

  test('不记住密码的本次会话原生失效时不读取已保存密码', () async {
    final materials = syntheticMaterials(support.MemoryMaterials());
    await materials.probe();
    final accounts = SecureLocalAccountStore(materials);
    final vault = _CountingCredentialVault(
      initial: const Credential(
        username: 'fixture-user',
        password: 'synthetic',
        autoLogin: true,
      ),
    );
    final backend = _IbuaaRecoveryBackend(
      prepareQueue: [_ibuaaNativeUnavailable()],
    )..webvpnReady = true;
    final controller = AppController(
      backend: backend,
      localAccountStore: accounts,
      credentialVault: vault,
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    controller.setUsername('fixture-user');
    controller.setPassword('synthetic');
    controller.setRememberPassword(false);
    await controller.submitLogin();
    expect(controller.internalCurrentSessionGrant, isNotNull);
    final readsBefore = vault.reads;

    await expectLater(
      _submit(controller),
      throwsA(_error(UbaaErrorCode.authenticationRequired, '登录')),
    );
    expect(vault.reads, readsBefore);
    expect(backend.reauthInputs, isEmpty);
    expect(backend.prepareAttempts, 1);
    expect(backend.writes, isEmpty);
  });

  test('原生重认证后第二次准备仍报原生失效时不循环也不误走 CAS 恢复', () async {
    final backend = _IbuaaRecoveryBackend(
      prepareQueue: [_ibuaaNativeUnavailable(), _ibuaaNativeUnavailable()],
    )..webvpnReady = true;
    final (controller, _) = await _startRecovery(backend: backend);
    await controller.recoverSession(
      feature: FeatureId.signin,
      refreshHomeAfter: false,
    );
    backend.recoveryTargets.clear();

    await expectLater(
      _submit(controller),
      throwsA(_error(UbaaErrorCode.authenticationRequired, '登录')),
    );
    expect(backend.reauthInputs, hasLength(1));
    expect(backend.prepareAttempts, 2);
    expect(backend.recoveryTargets, isEmpty);
    expect(backend.loginRoutes, isEmpty);
    expect(backend.writes, isEmpty);
  });

  for (final error in [
    const BackendException(UbaaErrorCode.networkError),
    BackendException(
      UbaaErrorCode.authenticationRequired,
      diagnostic: ErrorDiagnostic.parse(
        '{"source":"crates/ubaa_core/src/auth/ibuaa/reauth.rs:74","stage":"ibuaa_native","reason":"native_reauth_rejected"}',
      ),
    ),
  ]) {
    test('原生重认证本身失败 (${error.code.name}) 时透传错误且保留凭据', () async {
      final vault = _CountingCredentialVault(
        initial: const Credential(
          username: 'fixture-user',
          password: 'synthetic',
          autoLogin: true,
        ),
      );
      final backend = _IbuaaRecoveryBackend(
        prepareQueue: [_ibuaaNativeUnavailable()],
        reauthError: error,
      )..webvpnReady = true;
      final (controller, _) = await _startRecoveryWithVault(
        backend: backend,
        vault: vault,
      );
      await controller.recoverSession(
        feature: FeatureId.signin,
        refreshHomeAfter: false,
      );

      await expectLater(
        _submit(controller),
        throwsA(isA<UiError>().having((e) => e.code, '错误码', error.code)),
      );
      expect(backend.reauthInputs, hasLength(1));
      expect(backend.prepareAttempts, 1);
      expect(backend.writes, isEmpty);
      expect((await vault.read())?.password, 'synthetic');
    });
  }

  for (final action in ['logout', 'route']) {
    test('原生重认证期间 ($action) 失效后不再重试准备或打开扫码', () async {
      final started = Completer<void>();
      final gate = Completer<void>();
      final backend = _IbuaaRecoveryBackend(
        prepareQueue: [_ibuaaNativeUnavailable()],
        onReauth: (_) async {
          started.complete();
          await gate.future;
        },
      )..webvpnReady = true;
      final (controller, _) = await _startRecovery(backend: backend);
      await controller.recoverSession(
        feature: FeatureId.signin,
        refreshHomeAfter: false,
      );

      var scans = 0;
      final pending = _submit(
        controller,
        scan: () async {
          scans++;
          return _scan;
        },
      );
      await started.future;
      if (action == 'logout') {
        await controller.logout();
      } else {
        await controller.setRoutePolicy(RoutePolicy.webvpn);
      }
      gate.complete();
      expect(await pending, isFalse);
      expect(backend.prepareAttempts, 1);
      expect(scans, 0);
      expect(backend.writes, isEmpty);
    });
  }

  test('双过期：原生重建成功后若第二次准备报非原生 CAS 失效，仍执行一次 CAS 恢复', () async {
    final backend = _IbuaaRecoveryBackend(
      prepareQueue: [_ibuaaNativeUnavailable()],
      onReauth: (self) async {
        self.webvpnReady = false;
      },
    )..webvpnReady = true;
    final (controller, _) = await _startRecovery(backend: backend);
    await controller.recoverSession(
      feature: FeatureId.signin,
      refreshHomeAfter: false,
    );
    backend.recoveryTargets.clear();

    expect(await _submit(controller), isTrue);
    expect(backend.reauthInputs, hasLength(1));
    expect(backend.recoveryTargets, [FeatureId.signin]);
    expect(backend.loginRoutes, [ConnectionMode.webvpn]);
    expect(backend.prepareAttempts, 3);
    expect(backend.writes, [_scan]);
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
  int preparations = 0;
  int releases = 0;
  BackendException? prepareError;
  Future<_PreparedFake> prepareSigninScan() async {
    preparations++;
    if (prepareError case final error?) throw error;
    return _PreparedFake(this);
  }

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

Future<(AppController, _RecoveryBackend)> _startRecovery({
  bool autoLogin = true,
  _RecoveryBackend? backend,
}) => _startRecoveryWithVault(
  backend: backend,
  vault: MemoryCredentialVault(
    initial: Credential(
      username: 'fixture-user',
      password: 'synthetic',
      autoLogin: autoLogin,
    ),
  ),
);

Future<(AppController, _RecoveryBackend)> _startRecoveryWithVault({
  _RecoveryBackend? backend,
  required CredentialVault vault,
}) async {
  backend ??= _RecoveryBackend();
  final controller = AppController(
    backend: backend,
    localAccountStore: await support.savedAccounts(),
    credentialVault: vault,
  );
  addTearDown(controller.dispose);
  await controller.initialize();
  await controller.recoverSession(refreshHomeAfter: false);
  backend.recoveryTargets.clear();
  return (controller, backend);
}

base class _RecoveryBackend extends _ScanBackend
    implements RequiredSessionBackend {
  final recoveryTargets = <FeatureId>[];
  final loginRoutes = <ConnectionMode>[];
  bool webvpnReady = false;
  BackendException? recoveryError;
  Future<void> Function()? beforeRecovery;

  @override
  Future<_PreparedFake> prepareSigninScan() async {
    if (!webvpnReady)
      throw const BackendException(
        UbaaErrorCode.authenticationRequired,
        resolvedRoute: ConnectionMode.webvpn,
      );
    return super.prepareSigninScan();
  }

  @override
  Future<UserSummary?> userInfo() async =>
      const UserSummary(username: 'fixture-user');

  @override
  Future<RecoveredRouteSession> recoverRequiredSession(
    FeatureId feature,
  ) async {
    recoveryTargets.add(feature);
    if (feature == FeatureId.signin) {
      await beforeRecovery?.call();
      if (recoveryError case final error?) throw error;
      if (!webvpnReady)
        throw const BackendException(
          UbaaErrorCode.authenticationRequired,
          resolvedRoute: ConnectionMode.webvpn,
        );
    }
    return RecoveredRouteSession(
      route: feature == FeatureId.signin
          ? ConnectionMode.webvpn
          : ConnectionMode.direct,
      profile: (await userInfo())!,
    );
  }

  @override
  Future<RecoveredRouteSession> loginRequiredRoute(
    ConnectionMode route,
    LoginInput input,
  ) async {
    loginRoutes.add(route);
    webvpnReady = true;
    return RecoveredRouteSession(route: route, profile: (await userInfo())!);
  }

  Future<bool> performSigninScan(String qrContent) {
    if (!webvpnReady) {
      writes.add(qrContent);
      throw const BackendException(
        UbaaErrorCode.authenticationRequired,
        resolvedRoute: ConnectionMode.webvpn,
      );
    }
    return super.performSigninScan(qrContent);
  }
}

final class _ScheduledRecoveryBackend extends _RecoveryBackend
    implements ProgressiveReadBackend, HomeRecoveryBatchBackend {
  int invalidations = 0;
  int prepareAttempts = 0;

  @override
  Future<_PreparedFake> prepareSigninScan() {
    prepareAttempts++;
    return super.prepareSigninScan();
  }

  @override
  Future<FeatureReadTask?> beginFeatureRead(
    FeatureId feature,
    FeatureQuery? query,
  ) async => null;

  @override
  Future<int> beginHomeRecoveryBatch() async => 0;

  @override
  Future<void> endHomeRecoveryBatch(int batch) async {}

  @override
  Future<void> invalidateHomeRecoveryBatch() async {
    invalidations++;
  }
}

BackendException _ibuaaNativeUnavailable() => BackendException(
  UbaaErrorCode.authenticationRequired,
  resolvedRoute: ConnectionMode.webvpn,
  diagnostic: ErrorDiagnostic.parse(
    '{"source":"crates/ubaa_core/src/auth/ibuaa/mod.rs:151","stage":"ibuaa_native","reason":"native_session_unavailable"}',
  ),
);

final class _CountingCredentialVault extends MemoryCredentialVault {
  _CountingCredentialVault({super.initial});
  int reads = 0;

  @override
  Future<Credential?> read() {
    reads++;
    return super.read();
  }
}

final class _IbuaaRecoveryBackend extends _ScheduledRecoveryBackend
    implements IbuaaReauthBackend {
  _IbuaaRecoveryBackend({
    List<BackendException> prepareQueue = const [],
    this.reauthError,
    this.onReauth,
  }) : _prepareQueue = List<BackendException>.of(prepareQueue);

  final List<BackendException> _prepareQueue;
  final BackendException? reauthError;
  final Future<void> Function(_IbuaaRecoveryBackend self)? onReauth;
  final reauthInputs = <LoginInput>[];

  @override
  Future<_PreparedFake> prepareSigninScan() async {
    prepareAttempts++;
    if (_prepareQueue.isNotEmpty) {
      throw _prepareQueue.removeAt(0);
    }
    if (!webvpnReady) {
      throw const BackendException(
        UbaaErrorCode.authenticationRequired,
        resolvedRoute: ConnectionMode.webvpn,
      );
    }
    return _ScanPrepareHelper.superPrepare(this);
  }

  @override
  Future<void> reauthenticateIbuaa(LoginInput input) async {
    reauthInputs.add(input);
    await onReauth?.call(this);
    if (reauthError case final error?) throw error;
  }
}

abstract final class _ScanPrepareHelper {
  static Future<_PreparedFake> superPrepare(_ScanBackend backend) async {
    backend.preparations++;
    if (backend.prepareError case final error?) throw error;
    return _PreparedFake(backend);
  }
}

final class _CacheClearingBackend extends _RecoveryBackend
    implements CacheManagementBackend {
  final clearStarted = Completer<void>();
  final finishClear = Completer<void>();

  @override
  Future<CacheUsageSummary> cacheUsage({required String accountId}) =>
      throw StateError('此用例不读取容量');

  @override
  Future<CacheClearOutcome> clearBusinessCache({
    required String accountId,
  }) async {
    clearStarted.complete();
    await finishClear.future;
    return const CacheClearOutcome(compacted: true);
  }
}

final class _PreparedFake implements SigninScanPreparation {
  _PreparedFake(this.backend);
  final _ScanBackend backend;
  bool consumed = false;
  bool released = false;
  Future<bool> submit(String raw) {
    if (consumed) throw const BackendException(UbaaErrorCode.invalidInput);
    consumed = true;
    return backend.performSigninScan(raw);
  }

  void cancel() {
    if (released) return;
    released = true;
    consumed = true;
    backend.releases++;
  }
}
