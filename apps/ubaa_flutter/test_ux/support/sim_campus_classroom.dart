import 'dart:convert';

import 'sim_campus_http.dart';
import 'sim_campus_state.dart';

extension CourseResourcesRoutes on CampusResources {
  SimHttpReply? materials(Uri uri, CampusFixtures school) {
    if (uri.path == '/spocnewht/kczy/queryKczyInfoByid') {
      final id = uri.queryParameters['id'];
      final i = const ['a1', 'a2', 'a3'].indexOf(id ?? '');
      if (i < 0) return null;
      final body = jsonDecode(readFixtureText('readonly/spoc-detail.json'));
      school.assignmentDetails++;
      final assignment = school.assignment(i + 1);
      for (final key in ['zymc', 'zykssj', 'zyjzsj']) {
        body['content'][key] = assignment[key];
      }
      body['content'].addAll({
        'id': id,
        if (id == 'a3') ...{'bhtjlx': '5', 'zylx': '1', 'xzwjlx': '.txt'},
        'zynr': '<p>结合${school.title}课堂例题，说明推导过程。</p>',
      });
      return SimHttpReply.json(body);
    }
    if (uri.queryParameters['kcid'] != school.classroomCourseId) return null;
    return switch (uri.path) {
      '/spocnewht/kc/queryYhSflx' => SimHttpReply.text(
        readFixtureText('readonly/spoc_classroom/identity.json'),
      ),
      '/spocnewht/yun/getHxyTimestampAndSignature2' => SimHttpReply.text(
        readFixtureText('readonly/spoc_classroom/signature-a.json'),
      ),
      _ => null,
    };
  }

  SimHttpReply classroom(SimRecordedRequest req, Uri uri) {
    if (req.method != 'GET') return SimHttpReply.unsupported(req);
    final q = uri.queryParameters;
    dynamic fixture(String name) =>
        jsonDecode(readFixtureText('readonly/spoc_classroom/$name.json'));
    SimHttpReply redirect(Map value) => SimHttpReply.text(
      '',
      status: value['status'],
      finalUrl: req.url,
      headers: (value['headers'] as Map).map(
        (k, v) => MapEntry(k as String, (v as List).cast<String>()),
      ),
    );
    final yj = uri.host == 'yjapi.msa.buaa.edu.cn';
    if (yj &&
        uri.path == '/coursescheduleapi/v2/bh-university/get-bh-course-url') {
      return redirect(fixture('course-url-a'));
    }
    if (yj && uri.path == '/casapi/index.php' && q['r'] == 'auth/login') {
      final step = q.containsKey('ticket')
          ? 2
          : req.cookieHeader.contains('_token=')
          ? 3
          : 0;
      return redirect(fixture('casapi-direct')[step]);
    }
    final now = campusNow();
    final day = DateTime.utc(now.year, now.month, now.day - 1, 14);
    String epoch(DateTime t) =>
        (t.subtract(const Duration(hours: 8)).millisecondsSinceEpoch ~/ 1000)
            .toString();
    if (yj &&
        uri.path == '/courseapi/v3/multi-search/get-course-detail' &&
        q['course_id'] == '100001') {
      final body = fixture('course-detail');
      final session = body['data']['sub_list']['2001']['9']['9'][0];
      session.addAll({
        'class_begin': epoch(day),
        'class_over': epoch(day.add(const Duration(seconds: 24))),
        'room_name': '甲楼301',
        'sub_title': '图论与组合计数',
      });
      body['data'].addAll({
        'title': '组合数学',
        'sub_list': {
          '${day.year}': {
            '${day.month}': {
              '${day.day}': [session],
            },
          },
        },
      });
      return SimHttpReply.json(body);
    }
    if (q['sub_id'] != '200001') return SimHttpReply.unsupported(req);
    const room = 'classroom.msa.buaa.edu.cn';
    if (uri.host == room &&
        uri.path == '/courseapi/v3/portal-home-setting/get-sub-info' &&
        q['course_id'] == '100001') {
      final body = fixture('sub-recording');
      final data = body['data'];
      data.addAll({
        'start_at': epoch(day),
        'begin_time': epoch(day),
        'end_at': epoch(day.add(const Duration(seconds: 24))),
        'room_name': '甲楼301',
        'sub_title': '图论与组合计数',
      });
      for (final entry in (data['video_list'] as Map).values) {
        entry['duration'] = '24';
        entry['time_offset'] = '0';
      }
      return SimHttpReply.json(body);
    }
    if (!{
      'fedcba9876543210fedcba9876543210',
      'abcdef0123456789abcdef0123456789',
    }.contains(q['resource_guid'])) {
      return SimHttpReply.unsupported(req);
    }
    if (yj && uri.path == '/courseapi/v3/web-socket/search-trans-result') {
      final body = fixture('transcript');
      final item = body['list'][0];
      final lines = item['all_content'];
      lines[0].addAll({'Text': '一条无向边连接两个顶点，两端各贡献一次度数。', 'EndSec': 12});
      lines[1].addAll({
        'Text': '握手定理：所有顶点度数之和等于边数的两倍。',
        'BeginSec': 12,
        'EndSec': 24,
      });
      item['trans_content'] = jsonEncode(lines);
      return SimHttpReply.json(body);
    }
    if (uri.host == room &&
        uri.path == '/courseapi/v2/intelligent-summary/detail') {
      final data = readFixtureText('readonly/spoc_classroom/summary.json')
          .replaceAll('测试主题', '无向图中的握手定理')
          .replaceAll('测试关键词', '顶点度数')
          .replaceAll('测试章节', '无向图与顶点');
      return SimHttpReply.text(data);
    }
    if (uri.host == room &&
        uri.path == '/pptnote/v1/schedule/search-ppt' &&
        q['course_id'] == '100001') {
      return SimHttpReply.text(
        readFixtureText('readonly/spoc_classroom/ppt.json'),
      );
    }
    return SimHttpReply.unsupported(req);
  }
}
