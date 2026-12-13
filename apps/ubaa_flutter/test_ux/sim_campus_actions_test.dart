import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import 'support/sim_campus_client.dart';
import 'support/sim_campus_server.dart';

Future<List<CgyyReserveAction>> available(
  BridgeSessionClient c,
  String date,
) async {
  final data = await read(c, CgyyDayKey(siteId: 4, date: date));
  return data.details
      .expand((r) => r.actions)
      .whereType<CgyyReserveAction>()
      .toList();
}

Future<List<CgyyOrderPresentation>> orders(BridgeSessionClient c) async =>
    (await read(c, const CgyyOrdersKey())).details
        .map((r) => r.presentation)
        .whereType<CgyyOrderPresentation>()
        .toList();

void main() {
  for (final unknown in [false, true]) {
    test('正式预约、查单、取消和空闲时段恢复，回执未知=$unknown', () async {
      final server = await openSchool();
      final c = await student(server);
      final date = CampusFixtures(server.readFixtureText).day(3);
      final selection = (await available(c, date)).first;
      final purpose = (await c.cgyyPurposeTypes(forceRefresh: true)).details
          .map((r) => r.presentation)
          .whereType<CgyyPurposePresentation>()
          .first;
      expect(purpose.isStaticFallback, isFalse);
      final input = CgyySubmitInput(
        actions: [selection],
        phone: '010-00000000',
        theme: '图论研讨',
        purposeType: purpose.key,
        joinerNum: 1,
        activityContent: '讨论课堂练习',
        joiners: '合成同学',
        isPhilosophySocialSciences: false,
        isOffSchoolJoiner: false,
      );
      if (unknown) server.fault = SimFault.unknown;
      final result = c.cgyySubmitReservation(input);
      int? receipt;
      if (unknown) {
        await expectLater(
          result,
          throwsA(
            isA<BackendException>().having(
              (e) => e.code,
              '写入结果',
              UbaaErrorCode.outcomeUnknown,
            ),
          ),
        );
      } else {
        receipt = (await result).cgyyReceipt!.orderId;
      }
      expect(server.roomSubmitCount, 1);
      server.fault = SimFault.none;
      final order = (await orders(c))
          .singleWhere((r) => r.reservationDate == date);
      expect(order.theme, '图论研讨');
      if (!unknown) expect(receipt, order.id);
      expect(await available(c, date), isEmpty);
      await expectLater(
        c.cgyySubmitReservation(input),
        throwsA(isA<BackendException>()),
      );
      expect(
        (await orders(c)).where((r) => r.reservationDate == date),
        hasLength(1),
      );
      expect((await c.cgyyCancelOrder(order.id)).success, isTrue);
      expect(
        (await orders(c)).singleWhere((r) => r.id == order.id).orderStatus,
        2,
      );
      expect((await available(c, date)).single.timeId, selection.timeId);
    });
  }
  test('课程资料从真实课程进入子目录并下载合成讲义', () async {
    final c = await student(await openSchool());
    final files = c.spocFiles!;
    final course = (await files.courses()).data.singleWhere(
      (e) => e.name == '组合数学',
    );
    final folder = (await files.courseFiles(course.courseId)).data
        .singleWhere((e) => e.isFolder);
    final file = (await files.courseFiles(
      course.courseId,
      folderId: folder.id,
    )).data.single;
    expect(file.downloadAllowed, isTrue);
    final dir = await Directory.systemTemp.createTemp('notes-');
    addTearDown(() => dir.delete(recursive: true));
    final target = File('${dir.path}/${file.name}');
    final receipt = (await files.downloadCourseFile(file, target.path)).data;
    expect(receipt.byteLen, await target.length());
    expect(await target.readAsString(), contains('握手定理'));
  });
  for (final unknown in [false, true]) {
    test('人工交接上传，重启后仅原学生可读回，最终回执未知=$unknown', () async {
      final dir = await Directory.systemTemp.createTemp('handover-');
      addTearDown(() => dir.delete(recursive: true));
      final server = await openSchool(dir);
      final c = await student(server);
      Future<FeatureDetail> detail(BridgeSessionClient student) async =>
          (await read(student, const SpocDetailKey('a3'))).details.single;
      final row = await detail(c);
      final action = row.action<SpocSubmitAction>()!;
      final file = await File('${dir.path}/notes.txt')
          .writeAsString('合成作业：每条边贡献两个度数。');
      if (unknown) server.fault = SimFault.unknown;
      final receipt = (await c.spocSubmitAssignment(
        action: action,
        path: file.path,
        name: 'notes.txt',
      )).spocReceipt!;
      expect(receipt.fileName, 'notes.txt');
      expect(server.assignmentSubmitCount, 1);
      await server.close();
      final restored = await openSchool(dir);
      final a = await student(restored);
      final b = await student(restored, 'fixture-peer');
      final info = (await detail(a)).presentation as SpocAssignmentPresentation;
      expect(info.status, AssignmentSubmissionStatus.submitted);
      expect(info.submittedFile!.fileId, receipt.fileId);
      expect(
        ((await detail(b)).presentation as SpocAssignmentPresentation)
            .submittedFile,
        isNull,
      );
      final target = File('${dir.path}/copy.txt');
      await a.spocFiles!.downloadAssignmentFile(
        info.submittedFile!,
        target.path,
      );
      expect(await target.readAsBytes(), await file.readAsBytes());
      restored.reset();
      expect(Directory('${dir.path}/school-blobs').existsSync(), isFalse);
      expect(
        ((await detail(a)).presentation as SpocAssignmentPresentation)
            .submittedFile,
        isNull,
      );
    });
  }
  test('资料卡五项指标与借阅数量一致', () async {
    final c = await student(await openSchool());
    final m = await c.fetchCoreSlot(
      CoreSlotId.campusMetrics,
      forceRefresh: true,
    ) as CampusMetrics;
    expect((m.borrowedBooks as CampusMetricValue<int>).value, 1);
    expect((m.unreadMail as CampusMetricValue<int>).value, 3);
    for (final item in [
      m.networkBalance,
      m.cardBalance,
      m.cloudStorageRemaining,
    ]) {
      expect(item, isA<CampusMetricValue<CampusAmount>>());
    }
  });
  test('校园网流量套餐', () async {
    final c = await student(await openSchool());
    final usage = await c.fetchCoreSlot(
      CoreSlotId.networkUsage,
      forceRefresh: true,
    ) as NetworkUsage;
    expect(usage.products, isNotEmpty);
  });
  test('财务收入以分为单位', () async {
    final c = await student(await openSchool());
    expect((await c.fetchFinanceIncomes()).entries.single.amountCents, 12345);
  });
  test('体测正式页面含本年和往年成绩', () async {
    final c = await student(await openSchool());
    final page = await c.fetchHealthCloudPage();
    expect(page.years, hasLength(2));
    expect(page.report!.events, isNotEmpty);
    final key = page.years.firstWhere((y) => y.key != page.selectedYear).key;
    expect((await c.fetchHealthCloudPage(year: key)).selectedYear, key);
  });
}
