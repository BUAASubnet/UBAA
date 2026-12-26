import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

class _SignClient extends FakeBridgeSessionClient {
  final signs = <(int, BykcSignKind, double?, double?)>[];

  @override
  Future<ActionResult> bykcSignCourse({
    required int courseId,
    required BykcSignKind kind,
    double? lat,
    double? lng,
  }) {
    signs.add((courseId, kind, lat, lng));
    return super.bykcSignCourse(courseId: courseId, kind: kind);
  }
}

void main() {
  test('AppSession 直接调用也拒绝缺点、失效和无编号的动作，有效动作不传坐标', () async {
    final client = _SignClient()
      ..remoteCoreData[CoreSlotId.bykcChosen] =
          const ReadResult<List<BykcChosenCourse>>(data: <BykcChosenCourse>[]);
    final session = AppSession(
      configDir: '/tmp/ubaa-test-bykc-sign',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id', username: 'fixture-user'),
      ),
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    for (final (id, eligibility, needsCoordinates) in [
      (6, ActionEligibility.allowed, true),
      (6, ActionEligibility.denied, false),
      (6, ActionEligibility.unknown, false),
      (0, ActionEligibility.allowed, false),
    ]) {
      await expectLater(
        session.current.bykcSignCourse(
          BykcSignAction(
            courseId: id,
            kind: BykcSignKind.signIn,
            eligibility: eligibility,
            requiresCoordinates: needsCoordinates,
          ),
        ),
        throwsA(
          isA<BackendException>().having(
            (e) => e.code,
            'code',
            UbaaErrorCode.invalidInput,
          ),
        ),
      );
    }
    expect(client.signs, isEmpty);
    expect(session.current.featureMutations, isEmpty);
    final result = await session.current.bykcSignCourse(
      const BykcSignAction(
        courseId: 6,
        kind: BykcSignKind.signOut,
        eligibility: ActionEligibility.allowed,
        requiresCoordinates: false,
      ),
    );
    expect(result.success, isTrue);
    expect(client.signs, [(6, BykcSignKind.signOut, null, null)]);
    expect(session.current.featureMutations[FeatureId.bykc], 1);
    await Future<void>.delayed(Duration.zero);
    expect(client.fetchedCoreSlots, contains(CoreSlotId.bykcChosen));
  });

  test('评教回执立即撤销旧资格，续借不改变其他功能的写代次', () async {
    final client = FakeBridgeSessionClient();
    final session = AppSession(
      configDir: '/tmp/ubaa-test-write-domain',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id', username: 'fixture-user'),
      ),
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    session.store.evaluation.seed(
      const ReadResult<EvaluationCoursesResponse>(
        data: EvaluationCoursesResponse(
          failedScopes: <String>[],
          courses: <EvaluationCourse>[],
          progress: EvaluationProgress(
            totalCourses: 0,
            evaluatedCourses: 0,
            pendingCourses: 0,
          ),
        ),
      ),
      updatedAt: DateTime.now(),
    );
    await session.current.evaluationSubmitCourses(const [
      EvaluationSubmitTarget(rwid: 'r', wjid: 'w', kcdm: 'k'),
    ]);
    expect(session.store.evaluation.value.stale, isTrue);
    expect(session.current.featureMutations, {FeatureId.evaluation: 1});
    await session.current.libraryLoanRenew(
      libraryLoanRenewRequestFromLoan(
        const LibraryLoan(
          id: 'book',
          title: '合成图书',
          status: LibraryLoanStatus.normal,
        ),
      ),
    );
    expect(session.current.featureMutations, {FeatureId.evaluation: 1});
    expect(client.fetchedCoreSlots, isNot(contains(CoreSlotId.campusMetrics)));
  });

  test(
    '直接写操作直连 Bridge 执行并触发对应槽位轻量刷新（无 WriteIntent / OutcomeUnknown）',
    () async {
      final client = FakeBridgeSessionClient(accountId: 'writer')
        ..remoteCoreData[CoreSlotId.bykcChosen] =
            const ReadResult<List<BykcChosenCourse>>(
              data: <BykcChosenCourse>[],
            );
      final adapter = FakeBridgeAdapter(accountClientFactory: (_, _) => client);
      final accounts = MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id-w', username: 'writer'),
      );
      final session = AppSession(
        configDir: '/tmp/ubaa-writes',
        bridge: adapter,
        localAccountStore: accounts,
      );
      addTearDown(session.dispose);

      await session.bootstrap(triggerStartupRevalidation: false);

      final bykcRes = await session.current.bykcSelectCourse(
        const BykcSelectAction(
          courseId: 42,
          eligibility: ActionEligibility.allowed,
        ),
      );
      expect(bykcRes.success, isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(client.writeOperations, contains(WriteOperation.bykcSelectCourse));
      expect(client.fetchedCoreSlots, contains(CoreSlotId.bykcChosen));

      final scan = await session.prepareSigninScan();
      final qr = session.current.parseSigninScanQr('raw-qr');
      expect(qr.courseId, '1');
      final scanRes = await scan.commit('raw-qr');
      expect(scanRes.operation, WriteOperation.signinCommitScan);
      expect(scanRes.success, isTrue);

      final ygdkRes = await session.current.ygdkSubmit(
        YgdkSubmitInput(
          action: const YgdkSubmitAction(
            classifyId: 1,
            itemId: 2,
            eligibility: ActionEligibility.allowed,
          ),
          startTime: '2026-09-21 08:00',
          endTime: '2026-09-21 08:30',
          place: '沙河操场',
          shareToSquare: false,
          photo: YgdkPhotoInput(
            bytes: Uint8List.fromList(<int>[1, 2, 3, 4]),
            fileName: 'run.jpg',
            mimeType: 'image/jpeg',
          ),
        ),
      );
      expect(ygdkRes.operation, WriteOperation.ygdkSubmit);
      expect(ygdkRes.success, isTrue);

      final cgyyRes = await session.current.cgyySubmitReservation(
        const CgyySubmitInput(
          actions: <CgyyReserveAction>[
            CgyyReserveAction(
              venueSiteId: 10,
              reservationDate: '2026-09-21',
              spaceId: 20,
              timeId: 30,
              venueSpaceGroupId: null,
              timeOrdinal: 1,
              eligibility: ActionEligibility.allowed,
            ),
          ],
          phone: '10000000000',
          theme: '小组讨论',
          purposeType: 1,
          joinerNum: 3,
          activityContent: '课程研讨',
          joiners: '张三',
          isPhilosophySocialSciences: false,
          isOffSchoolJoiner: false,
        ),
      );
      expect(cgyyRes.operation, WriteOperation.cgyySubmitReservation);
      expect(cgyyRes.success, isTrue);
    },
  );

  test('直接写操作透传 Bridge 异常为 BackendException 且不自动重试', () async {
    var attempts = 0;
    final client = FakeBridgeSessionClient(accountId: 'writer')
      ..onWrite = (op) async {
        attempts++;
        throw const BackendException(UbaaErrorCode.networkError);
      };
    final adapter = FakeBridgeAdapter(accountClientFactory: (_, _) => client);
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(id: 'id-w2', username: 'writer'),
    );
    final session = AppSession(
      configDir: '/tmp/ubaa-write-fail',
      bridge: adapter,
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);

    await session.bootstrap(triggerStartupRevalidation: false);
    await expectLater(
      session.current.libraryLoanRenew(
        const LibraryLoanRenewRequest(loanId: 'loan-1'),
      ),
      throwsA(
        isA<BackendException>().having(
          (e) => e.code,
          'code',
          UbaaErrorCode.networkError,
        ),
      ),
    );
    expect(attempts, 1);
  });
}
