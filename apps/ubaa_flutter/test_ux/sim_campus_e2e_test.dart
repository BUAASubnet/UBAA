import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import 'support/sim_campus_client.dart';
import 'support/sim_campus_server.dart';

Future<LibraryLoan> loan(BridgeSessionClient client) async =>
    (await client.fetchDynamicSlot(
      const LibraryLoansKey(),
      forceRefresh: true,
    ) as List<LibraryLoan>).single;

Future<BykcCoursePresentation> boya(BridgeSessionClient client) async {
  final detail = await client.fetchDynamicSlot(
    const BykcCourseDetailKey(courseId: 42),
    forceRefresh: true,
  ) as FeatureResult;
  return detail.details
      .map((d) => d.presentation)
      .whereType<BykcCoursePresentation>()
      .first;
}

void main() {
  test('未覆盖的学校业务不能伪装为成功空列表', () async {
    final server = await SimCampusServer.start();
    addTearDown(server.close);
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    addTearDown(client.close);
    final request = await client.postUrl(
      Uri.parse('${server.baseUrl}/__ubaa_sim/http'),
    );
    request.write(
      jsonEncode({
        'url': 'https://example.invalid/unknown',
        'method': 'POST',
        'kind': 'write',
      }),
    );
    final response = jsonDecode(
      await utf8.decoder.bind(await request.close()).join(),
    );
    expect(response['status'], 404);
  });
  test('动态路由不接受未知写入或错误校区，也不保留凭据与请求体', () async {
    final server = await openSchool();
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    addTearDown(client.close);
    for (final (method, url) in [
      ('POST', 'https://example.invalid/unknown'),
      (
        'GET',
        'https://app.buaa.edu.cn/buaafreeclass/wap/default/search1?xqid=999&date=2026-12-13',
      ),
      ('GET', 'https://sso.buaa.edu.cn/unmatched/login'),
      (
        'GET',
        'https://sso.buaa.edu.cn/login?service=https%3A%2F%2Funsupported.buaa.edu.cn%2Funknown',
      ),
    ]) {
      final request = await client.postUrl(
        Uri.parse('${server.baseUrl}/__ubaa_sim/http'),
      );
      request.write(
        jsonEncode({
          'url': url,
          'method': method,
          'headers': {'Cookie': 'CASTGC=sim-1'},
        }),
      );
      final result = jsonDecode(
        await utf8.decoder.bind(await request.close()).join(),
      );
      expect(result['status'], 404);
    }
    expect(server.requests, isEmpty);
  });
  test('媒体清单只开放已登记的课堂图像和可定位的两路回放', () async {
    final server = await openSchool();
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    addTearDown(client.close);
    Future<HttpClientResponse> get(String path, {String? range}) async {
      final req = await client.getUrl(
        Uri.parse('${server.baseUrl}/__ubaa_sim/$path'),
      );
      if (range != null) req.headers.set('Range', range);
      return req.close();
    }

    final response = await get('media-manifest');
    expect(response.statusCode, 200);
    final manifest =
        jsonDecode(await utf8.decoder.bind(response).join()) as Map;
    expect(manifest, hasLength(4));
    for (final name in manifest.values) {
      final media = await get('media/$name', range: 'bytes=0-11');
      expect(media.statusCode, 206);
      final bytes = await media.fold<List<int>>(
        [],
        (value, chunk) => value..addAll(chunk),
      );
      expect(bytes, hasLength(12));
      if (name.endsWith('.jpg')) {
        expect(bytes.take(2), [255, 216]);
      } else {
        expect(ascii.decode(bytes.sublist(4, 8)), 'ftyp');
      }
    }
    expect((await get('media/other.mp4')).statusCode, 404);
  });
  test('业务拒绝和资格失效不能更新续借，断网、超时和会话过期均明确失败', () async {
    final server = await openSchool();
    final c = await student(server);
    final item = await loan(c);
    for (final fault in [SimFault.business, SimFault.ineligible]) {
      server.fault = fault;
      await expectLater(
        c.libraryLoanRenew(LibraryLoanRenewRequest.fromLoan(item)),
        throwsA(isA<BackendException>()),
      );
      expect((await loan(c)).renewTimes, 1);
    }
    for (final fault in [
      SimFault.offline,
      SimFault.timeout,
      SimFault.expired,
    ]) {
      server.fault = fault;
      await expectLater(loan(c), throwsA(isA<BackendException>()));
    }
  });
  test('正式会话选课后可读回并退选', () async {
    final server = await openSchool();
    final client = await student(server);
    expect((await boya(client)).selected, isFalse);
    expect((await client.bykcSelectCourse(42)).success, isTrue);
    expect((await boya(client)).selected, isTrue);
    expect((await client.bykcDeselectCourse(42)).success, isTrue);
    expect((await boya(client)).selected, isFalse);
  });
  test('两个虚拟学生续借隔离，重启服务后保留，重置后恢复', () async {
    final dir = await Directory.systemTemp.createTemp('campus-');
    addTearDown(() => dir.delete(recursive: true));
    final server = await openSchool(dir);
    final a = await student(server);
    final b = await student(server, 'fixture-peer');
    final previous = await loan(a);
    final other = await loan(b);
    expect(other.title, isNot(previous.title));
    expect(
      (await a.libraryLoanRenew(LibraryLoanRenewRequest.fromLoan(previous)))
          .success,
      isTrue,
    );
    expect((await loan(a)).renewTimes, 2);
    expect((await loan(b)).renewTimes, 1);
    await server.close();
    final restored = await openSchool(dir);
    final same = await student(restored);
    expect((await loan(same)).renewTimes, 2);
    restored.reset();
    expect((await loan(same)).renewTimes, 1);
  });
  const term = '2025-2026-1';
  test('同一学生课表和考试按本周和当日关联', () async {
    final server = await openSchool();
    final c = await student(server);
    final schedule = await c.fetchDynamicSlot(
      const ScheduleWeekKey(term: term, week: 1),
      forceRefresh: true,
    ) as FeatureResult;
    expect(
      schedule.details.map((r) => r.title),
      containsAll(['组合数学', '拓扑学', '图论', '离散结构', '算法设计']),
    );
    final exams = await c.fetchDynamicSlot(
      const ExamArrangementKey(term),
      forceRefresh: true,
    ) as FeatureResult;
    final row = exams.details.firstWhere((r) => r.title == '拓扑学');
    expect(
      (row.presentation as ExamPresentation).date,
      CampusFixtures(server.readFixtureText).day(0),
    );
  });
  test('两位学生成绩与本人课程关联', () async {
    final server = await openSchool();
    for (final (who, name, score) in [
      ('fixture-user', '拓扑学', '95'),
      ('fixture-peer', '数值分析', '89'),
    ]) {
      final c = await student(server, who);
      final grades = await c.fetchDynamicSlot(
        const GradesTermKey(term),
        forceRefresh: true,
      ) as FeatureResult;
      final overview = grades.overview as GradesTermOverview;
      final grade = overview.grades.single;
      expect(overview.summary.weightedAverage, double.parse(score));
      expect(grade.courseName, name);
      expect(grade.score, score);
    }
  });
  test('教室返回指定日期和连续空闲节次', () async {
    final server = await openSchool();
    final c = await student(server);
    final day = CampusFixtures(server.readFixtureText).nextWednesday;
    final data = await c.fetchDynamicSlot(
      ClassroomsKey(campus: 1, date: day),
      forceRefresh: true,
    ) as FeatureResult;
    final room = data.details
        .map((detail) => detail.space)
        .whereType<ClassroomRecord>()
        .singleWhere((item) => item.name == 'Fixture Room');
    expect(room.queryDate, day);
    expect(room.availableSections, '6,7,8,9');
  });
  test('组合数学占用的教室在相应日期不显示第六、七节空闲', () async {
    final server = await openSchool();
    final c = await student(server);
    final school = CampusFixtures(server.readFixtureText);
    Future<String> free(int offset) async {
      final data = await c.fetchDynamicSlot(
        ClassroomsKey(campus: 1, date: school.day(offset)),
        forceRefresh: true,
      ) as FeatureResult;
      final row = data.details.singleWhere((r) => r.title == '甲楼301');
      return (row.space as ClassroomRecord).availableSections;
    }

    expect(await free(0), '8,9');
    expect(await free(2), '6,7,8,9');
  });
  test('同一份作业列表和详情的课程、标题、截止时间相符', () async {
    final c = await student(await openSchool());
    final tasks = await c.fetchCoreSlot(
      CoreSlotId.spocAssignments,
      forceRefresh: true,
    ) as FeatureResult;
    final task =
        tasks.details.singleWhere((r) => r.title == '向量练习').presentation
            as SpocAssignmentPresentation;
    final detail = await c.fetchDynamicSlot(
      SpocDetailKey(task.assignmentId),
      forceRefresh: true,
    ) as FeatureResult;
    final row = detail.details.single;
    final body = row.presentation as SpocAssignmentPresentation;
    expect(row.title, '向量练习');
    expect(body.contentPlainText, contains('拓扑学'));
    expect(body.courseId, task.courseId);
    expect(body.dueTime, task.dueTime);
    expect(body.status, AssignmentSubmissionStatus.unsubmitted);
  });
  for (final (key, title) in [
    (CoreSlotId.spocAssignments, '矩阵练习'),
    (CoreSlotId.judgeSummaries, 'Lab & Review'),
  ]) {
    test('作业读取：$title', () async {
      final c = await student(await openSchool());
      final data =
          await c.fetchCoreSlot(key, forceRefresh: true) as FeatureResult;
      expect(data.details.map((d) => d.title), contains(title));
    });
  }
  test('真实课堂从课程映射到回放、转写、章节和两页 PPT', () async {
    final client = await student(await openSchool());
    final c = client.classroom!;
    final courses = await client.fetchCoreSlot(
      CoreSlotId.spocCourses,
      forceRefresh: true,
    ) as List<SpocCourse>;
    final idFromList = courses.singleWhere((c) => c.name == '组合数学').courseId;
    final course = (await c.catalog(idFromList)).data;
    final id = course.sessions.single.subId;
    final session = (await c.session(course.courseId, id)).data;
    final resource = session.sources
        .firstWhere((s) => s.kind == ClassroomPlaybackKind.teacher)
        .resourceGuid!;
    final lines = (await c.transcript(id, resource)).data;
    expect(lines.segments.last.text, contains('握手定理'));
    expect((await c.summary(id, resource)).data.chapters, isNotEmpty);
    expect(
      (await c.slides(
        course.courseId,
        id,
        resource,
      )).data.slides.map((s) => s.offsetMs),
      [0, 12000],
    );
  });
  test('研讨室取消结果能重新读取', () async {
    final c = await student(await openSchool());
    Future<int?> status() async {
      final result = await c.fetchDynamicSlot(
        const CgyyOrdersKey(),
        forceRefresh: true,
      ) as FeatureResult;
      return (result.details.single.space as CgyyOrderRecord).orderStatus;
    }

    expect(await status(), 1);
    expect((await c.cgyyCancelOrder(9)).success, isTrue);
    expect(await status(), 2);
    await expectLater(c.cgyyCancelOrder(9), throwsA(isA<BackendException>()));
  });
  test('写入回执缺失后先只读核对，模拟服务只提交一次', () async {
    final server = await openSchool();
    final c = await student(server);
    final item = await loan(c);
    server.fault = SimFault.unknown;
    await expectLater(
      c.libraryLoanRenew(LibraryLoanRenewRequest.fromLoan(item)),
      throwsA(
        isA<BackendException>().having(
          (e) => e.code,
          '结果',
          UbaaErrorCode.outcomeUnknown,
        ),
      ),
    );
    expect((await loan(c)).renewTimes, 2);
  });
}
