import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  test('FakeBridgeAdapter 提供确定性的打开、快照与读写夹具', () async {
    final adapter = FakeBridgeAdapter();
    final opened = adapter.openAccount(
      configDir: '/tmp/ubaa',
      accountId: 'id-2020',
      expectedIdentity: '2020000000',
      cacheKey: List<int>.filled(32, 1),
    );
    expect(opened.snapshot.maskedProfile?.username, '2020000000');
    expect(opened.snapshot.todaySchedule!.details.single.title, '高等数学');

    final client = opened.client as FakeBridgeSessionClient;
    final res = await client.fetchCoreSlot(CoreSlotId.scheduleToday);
    expect(res, isA<FeatureResult>());
    final action = await client.bykcSelectCourse(42);
    expect(action.success, isTrue);
    expect(client.writeOperations, [WriteOperation.bykcSelectCourse]);
  });

  test('FakeBridgeSessionClient 默认拒绝无会话前无效凭据可自定义', () async {
    final adapter = FakeBridgeAdapter(
      openClientFactory: () =>
          FakeBridgeSessionClient()
            ..loginError = const BackendException(UbaaErrorCode.invalidInput),
    );
    final preAuth = await adapter.open(configDir: '/tmp/ubaa');
    await expectLater(
      preAuth.login('', 'pw'),
      throwsA(isA<BackendException>()),
    );
  });

  test('演示课程包含四种节次状态及回放资料', () async {
    final client = FakeBridgeSessionClient();
    final courses = (await client.spocFiles.courses()).data;
    final service = client.classroom;
    final catalog = (await service.catalog(courses.single.courseId)).data;
    expect(catalog.sessions.map((period) => period.status), [
      ClassroomStatus.replay,
      ClassroomStatus.live,
      ClassroomStatus.noReplay,
      ClassroomStatus.upcoming,
    ]);
    for (final period in catalog.sessions) {
      final session = (await service.session(
        catalog.courseId,
        period.subId,
      )).data;
      expect(session.status, period.status);
      expect(
        session.sources.map((source) => source.kind),
        switch (period.status) {
          ClassroomStatus.replay => [
            ClassroomPlaybackKind.teacher,
            ClassroomPlaybackKind.slides,
          ],
          ClassroomStatus.live => [
            ClassroomPlaybackKind.teacher,
            ClassroomPlaybackKind.student,
          ],
          _ => <ClassroomPlaybackKind>[],
        },
      );
      if (period.status != ClassroomStatus.replay) continue;
      final guid = session.sources.first.resourceGuid!;
      expect(
        (await service.transcript(period.subId, guid)).data.segments,
        isNotEmpty,
      );
      expect(
        (await service.summary(period.subId, guid)).data.summary,
        isNotEmpty,
      );
      expect(
        (await service.slides(
          catalog.courseId,
          period.subId,
          guid,
        )).data.slides,
        isNotEmpty,
      );
    }
  });
}
