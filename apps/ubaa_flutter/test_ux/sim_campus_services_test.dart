import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import 'support/sim_campus_client.dart';
import 'support/rust_sim_lib.dart' show locateRepoRoot;
import 'support/sim_campus_server.dart';

Future<FeatureResult> core(BridgeSessionClient c, CoreSlotId id) async =>
    await c.fetchCoreSlot(id, forceRefresh: true) as FeatureResult;

void main() {
  test('iHome 诉求、公告、支持及关注状态按账号独立', () async {
    final server = await openSchool();
    final a = (await student(server)).ihome!;
    final b = (await student(server, 'fixture-peer')).ihome!;
    const query = IhomeQuery(
      scope: IhomeScope.public,
      page: 1,
      limit: 15,
      keyword: '',
      filter: IhomeFilter.all,
      categoryId: null,
    );
    final page = await a.page(query);
    final id = page.data.entries.single.appeal.id;
    expect((await a.config()).data.supportEnabled, isTrue);
    final notice = (await a.notices()).data.single;
    expect((await a.notice(notice.id)).data.content, contains('图书馆'));
    await a.setReaction(id, IhomeReaction.follow, true, page.route);
    await a.setReaction(id, IhomeReaction.support, true, page.route);
    expect((await a.detail(id)).data.isFollowed, isTrue);
    expect((await a.detail(id)).data.isSupported, isTrue);
    expect((await b.detail(id)).data.isFollowed, isFalse);
    expect((await b.detail(id)).data.isSupported, isFalse);
  });
  test('博雅从个人资料和统计至可选目录', () async {
    final c = await student(await openSchool());
    final profile = await read(c, const BykcProfileKey());
    expect(
      profile.details
          .map((e) => e.presentation)
          .whereType<BykcProfilePresentation>()
          .single
          .realName,
      '林同学',
    );
    final stats = await read(c, const BykcStatisticsKey());
    expect(
      stats.details
          .map((e) => e.presentation)
          .whereType<BykcStatisticsPresentation>()
          .single
          .totalValidCount,
      3,
    );
    final catalog = await read(c, const BykcCoursesKey());
    expect(
      catalog.details
          .map((e) => e.presentation)
          .whereType<BykcCoursePresentation>()
          .single
          .courseName,
      '图论与城市交通',
    );
  });
  test('合成扫描 PDF 仅本人可删，删除后清单刷新', () async {
    final server = await openSchool();
    final print = (await student(server)).cloudPrint!;
    final scan = (await print.documents(scans: true)).single;
    final bytes = await print.scan(scan.id);
    expect(bytes.length, scan.bytes);
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    expect((await print.delete([scan.id], scans: true)).single, isNull);
    expect(await print.documents(scans: true), isEmpty);
    final peer = (await student(server, 'fixture-peer')).cloudPrint!;
    expect(await peer.documents(scans: true), hasLength(1));
  });
  test('云打印合成任务入队、核对名称与份数、删除并重新查询', () async {
    final c = await student(await openSchool());
    final print = c.cloudPrint!;
    final path =
        '${locateRepoRoot().path}/fixtures/readonly/spoc_classroom/0.jpg';
    expect(await print.documents(scans: false), isEmpty);
    final result = await print.upload(
      [PrintSource(path: path, name: 'notes.jpg')],
      const PrintOptions(
        color: false,
        paper: PrintPaper.a4,
        duplex: PrintDuplex.single,
        copies: 2,
      ),
    );
    expect(result.single, isNull);
    final job = (await print.documents(scans: false)).single;
    expect(job.copies, 2);
    expect(job.name, 'notes.jpg.pdf');
    expect((await print.delete([job.id], scans: false)).single, isNull);
    expect(await print.documents(scans: false), isEmpty);
    expect(await print.stations(), isNotEmpty);
  });
  for (final unknown in [false, true]) {
    test('杭州免费单人空间，完成一次零元确认后能查单取消，回执未知=$unknown', () async {
      final server = await openSchool();
      final c = await student(server);
      final date = CampusFixtures(server.readFixtureText).day(1);
      final sites = await read(c, const CgyySitesKey(hangzhou: true));
      final site = sites.details
          .map((d) => d.presentation)
          .whereType<CgyySitePresentation>()
          .single;
      final day = await read(
        c,
        CgyyDayKey(siteId: site.id, date: date, hangzhou: true),
      );
      final slot = day.details
          .expand((r) => r.actions)
          .whereType<CgyyReserveAction>()
          .first;
      final challenge = await c.hangzhouCgyyCaptcha();
      if (unknown) server.fault = SimFault.unknown;
      final response = c.hangzhouCgyySubmitReservation(
        HangzhouCgyySubmitInput(
          actions: [slot],
          phone: '10000000000',
          challengeId: challenge.challengeId,
          sliderOffsetX: 123.5,
          tapX: 612,
          tapY: 418,
        ),
      );
      int? receipt;
      if (unknown) {
        await expectLater(
          response,
          throwsA(
            isA<BackendException>().having(
              (e) => e.code,
              '写入结果',
              UbaaErrorCode.outcomeUnknown,
            ),
          ),
        );
        server.fault = SimFault.none;
      } else {
        receipt = (await response).hangzhouReceipt!.orderId;
      }
      expect(server.hangzhouConfirmCount, 1);
      Future<FeatureDetail> current() async =>
          (await read(c, const CgyyOrdersKey(hangzhou: true))).details.single;
      final order = (await current()).action<HangzhouCgyyCancelAction>()!;
      if (!unknown) expect(order.orderId, receipt);
      expect(
        (await c.hangzhouCgyyCancelOrder(
          orderId: order.orderId,
          reason: '合成日程冲突',
        )).success,
        isTrue,
      );
      final after = await current();
      expect(after.action<HangzhouCgyyCancelAction>(), isNull);
      expect(after.fields.any((e) => e.value == '已取消'), isTrue);
    });
  }
  test('评教依据本人可提交目标，提交后读取进度且不能再次办理', () async {
    final c = await student(await openSchool());
    final page = await core(c, CoreSlotId.evaluation);
    final row = page.details.singleWhere(
      (r) => r.presentation is EvaluationCoursePresentation,
    );
    final action = row.action<EvaluationSubmitAction>()!;
    expect(action.hasCanonicalTarget, isTrue);
    expect((await c.evaluationSubmitCourses([action.target!])).success, isTrue);
    final updated = await core(c, CoreSlotId.evaluation);
    expect(
      updated.details
          .map((e) => e.presentation)
          .whereType<EvaluationCoursePresentation>()
          .single
          .isEvaluated,
      isTrue,
    );
    expect(
      updated.details.every(
        (e) => e.action<EvaluationSubmitAction>()?.hasCanonicalTarget != true,
      ),
      isTrue,
    );
  });
  test('每日课程提供本人课表和官方二维码内容，不调用旧自动签到', () async {
    final c = await student(await openSchool());
    final page = await core(c, CoreSlotId.signinToday);
    final lesson = page.details
        .map((e) => e.presentation)
        .whereType<SigninPresentation>()
        .single;
    final qr = Uri.parse(await c.signinQr(lesson.courseId));
    expect(qr.queryParameters['courseSchedId'], lesson.courseId);
    expect(int.tryParse(qr.queryParameters['timestamp'] ?? ''), isPositive);
  });
  test('阳光体育读取项目，提交合成图片后按记录查询', () async {
    final server = await openSchool();
    final c = await student(server);
    final page = await core(c, CoreSlotId.ygdk);
    final action = page.details
        .expand((e) => e.actions)
        .whereType<YgdkSubmitAction>()
        .single;
    final day = CampusFixtures(server.readFixtureText).day(-1);
    final photo = File(
      '${locateRepoRoot().path}/fixtures/readonly/spoc_classroom/0.jpg',
    );
    final result = await c.ygdkSubmit(
      YgdkSubmitInput(
        action: action,
        startTime: '$day 10:00',
        endTime: '$day 10:40',
        place: '合成操场',
        shareToSquare: false,
        photo: YgdkPhotoInput(
          bytes: await photo.readAsBytes(),
          fileName: 'demo.jpg',
          mimeType: 'image/jpeg',
        ),
      ),
    );
    expect(result.success, isTrue);
    final records = await read(c, const YgdkRecordsKey(classifyId: 1));
    expect(
      records.details
          .map((r) => r.presentation)
          .whereType<YgdkRecordPresentation>()
          .single
          .place,
      '合成操场',
    );
  });
  test('图书馆楼馆、分区、可选时间和正式预约动作相互对应', () async {
    final server = await openSchool();
    final c = await student(server);
    final day = CampusFixtures(server.readFixtureText).day(1);
    final libraries = await read(c, LibbookLibrariesKey(day));
    final library =
        libraries.details.single.presentation as LibbookLibraryPresentation;
    final areas = await read(
      c,
      LibbookAreasKey(premisesId: library.id, day: day),
    );
    final area = areas.details.single.presentation as LibbookAreaPresentation;
    final schedule = await read(c, LibbookAreaDetailKey(area.id));
    final times =
        schedule.details.first.presentation as LibbookAreaSchedulePresentation;
    final time = times.days.singleWhere((d) => d.day == day).timeSlots.single;
    final key = LibbookSeatsKey(
      areaId: area.id,
      day: day,
      segment: time.id,
      startTime: time.start,
      endTime: time.end,
    );
    final seats = await read(c, key);
    final action = seats.details
        .expand((r) => r.actions)
        .whereType<LibbookReserveAction>()
        .first;
    expect(action.eligibility, ActionEligibility.allowed);
    expect((await c.libbookReserve(action)).success, isTrue);
    final bookings = await read(c, const LibbookBookingsKey());
    final entry = bookings.details.single;
    expect((entry.presentation as LibbookBookingPresentation).day, day);
    expect(
      (await c.libbookCancelBooking(entry.action<LibbookCancelAction>()!))
          .success,
      isTrue,
    );
    final after = await read(c, const LibbookBookingsKey());
    expect(
      after.details.where((r) => r.presentation is LibbookBookingPresentation),
      isEmpty,
    );
    final released = (await read(c, key)).details
        .expand((r) => r.actions)
        .whereType<LibbookReserveAction>()
        .single;
    expect(released.eligibility, ActionEligibility.allowed);
  });
}
