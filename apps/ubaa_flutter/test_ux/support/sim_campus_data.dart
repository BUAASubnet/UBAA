part of 'sim_campus_state.dart';

/// 沿用现有脱敏响应，只把教学周、上课日、考试和截止日期移到运行当周。
class CampusFixtures {
  CampusFixtures(this.readFixtureText, {this.peer = false});
  final String Function(String) readFixtureText;
  final bool peer;
  String get title => peer ? '数值分析' : '拓扑学';
  String get classroomCourseId => jsonDecode(
    readFixtureText('readonly/spoc_classroom/course-list.json'),
  )['content'][0]['kcid'];
  String get room => peer ? '丙楼303' : '甲楼101';
  final today = campusNow();
  String day(int offset) => campusDay(today.add(Duration(days: offset)));
  String get nextWednesday => day(10 - today.weekday);
  final seen = <String>{};
  // 业务验收仅计数，不记录信封、身份或模型消息。
  bool compareElectives = false;
  int catalogReads = 0, loanReads = 0, postRenewReads = 0;

  SimHttpReply? reply(SimRecordedRequest request) {
    final uri = Uri.parse(request.unwrappedUrl ?? request.url);
    final path = uri.path;
    final monday = 1 - today.weekday;
    Map<String, dynamic> fixture(String name) =>
        jsonDecode(readFixtureText('readonly/$name.json'))
            as Map<String, dynamic>;
    SimHttpReply send(String source, Object response) {
      seen.add(source);
      return SimHttpReply.text(jsonEncode(response), finalUrl: request.url);
    }

    if (path.endsWith('/getTermWeeks.do')) {
      final body = fixture('schedule-weeks');
      final week = body['datas'][0] as Map<String, dynamic>;
      body['datas'] = [
        for (var i = 0; i <= 1; i++)
          {
            ...week,
            'startDate': day(monday + i * 7),
            'endDate': day(monday + i * 7 + 6),
            'serialNumber': i + 1,
            'curWeek': i == 0,
            'name': 'Week ${i + 1}',
          },
      ];
      return send('周次', body);
    }
    if (path.endsWith('/getMyScheduleDetail.do')) {
      final body = fixture('schedule-week');
      final course = body['datas']['arrangedList'][0] as Map<String, dynamic>;
      body['datas']['arrangedList'] = [
        {
          ...course,
          'courseName': '组合数学',
          'placeName': '甲楼301',
          'courseCode': 'FIX-3',
          'dayOfWeek': today.weekday,
          'beginSection': 6,
          'endSection': 7,
          'beginTime': '14:00',
          'endTime': '15:35',
        },
        // 两个有实际课程、上午仍空闲的未来教学日，用于跨会话对照。
        for (final (offset, name) in [(2, '离散结构'), (3, '算法设计')])
          {
            ...course,
            'courseName': name,
            'placeName': '丁楼20$offset',
            'courseCode': 'FIX-${offset + 2}',
            'dayOfWeek': (today.weekday + offset - 1) % 7 + 1,
            'beginSection': 6,
            'endSection': 7,
            'beginTime': '14:00',
            'endTime': '15:35',
          },
        for (final (i, title, place) in [
          (1, title, room),
          (2, peer ? '概率论' : '图论', '乙楼202'),
        ])
          {
            ...course,
            'courseName': title,
            'placeName': place,
            'courseCode': 'FIX-$i',
            'dayOfWeek': today.weekday % 7 + 1,
            'beginSection': 2 * i - 1,
            'endSection': 2 * i,
            'beginTime': i == 1 ? '08:00' : '09:50',
            'endTime': i == 1 ? '09:35' : '11:25',
          },
      ];
      return send('课表', body);
    }
    if (path.endsWith('/exams.do')) {
      final body = jsonDecode(readFixtureText('readonly/exam.json'));
      body['datas'][0].addAll({
        'examDate': day(0),
        'courseName': title,
        'examPlace': room,
        'startTime': '10:00',
        'endTime': '11:00',
      });
      return send('考试', body);
    }
    if (uri.host == 'spoc.buaa.edu.cn') {
      return _spoc(request, path, send);
    }
    if (uri.host == 'judge.buaa.edu.cn' &&
        path.endsWith('/assignment/index.jsp') &&
        uri.queryParameters.containsKey('assignID')) {
      seen.add('希冀');
      return SimHttpReply.text(
        readFixtureText('readonly/judge-detail.html')
            .replaceAll('2026-08-31 23:00', '${day(0)} 22:30')
            .replaceAll('2026-08-01', day(-2)),
        contentType: 'text/html; charset=utf-8',
        finalUrl: request.url,
      );
    }
    if (path == '/buaafreeclass/wap/default/search1') {
      final campus = uri.queryParameters['xqid'];
      final date = DateTime.tryParse(uri.queryParameters['date'] ?? '');
      if (date == null || !const {'1', '2', '3'}.contains(campus)) return null;
      final body = fixture('classroom');
      final rows = body['d']['list']['Main'] as List;
      final first = rows.first as Map;
      first['kxsds'] = '6,7,8,9';
      if (campus == '1') {
        rows.add({
          ...first,
          'id': 'room-301',
          'name': '甲楼301',
          'kxsds': date.weekday == today.weekday ? '8,9' : '6,7,8,9',
        });
      } else {
        first['id'] = 'campus-$campus-room';
        first['name'] = campus == '2' ? '沙河教学楼102' : '杭州教学楼203';
      }
      return send('教室', body);
    }
    return null;
  }

  // 认证、学期和课程响应沿用 Core 的 DuplicateSpocTransport 合成样本。
  SimHttpReply? _spoc(
    SimRecordedRequest request,
    String path,
    SimHttpReply Function(String, Object) send,
  ) {
    switch (path) {
      case '/spocnewht/cas':
        return SimHttpReply.redirect(
          'https://spoc.buaa.edu.cn/spocnew/cas?token=synthetic-${peer ? SimStudent.second.tag : SimStudent.first.tag}',
          finalUrl: request.url,
        );
      case '/spocnewht/sys/casLogin':
        return send('SPOC 登录', {
          'code': 200,
          'content': {'jsdm': '01'},
        });
      case '/spocnewht/inco/ht/queryOne':
        return send('SPOC 学期', {
          'code': 200,
          'content': {'mrxq': '2025-20262', 'dqxq': '合成学期'},
        });
      case '/spocnewht/jxkj/queryKclb':
        return send('SPOC 课程', {
          'code': 200,
          'content': [
            {
              'kcid': 'course-1',
              'kcmc': title,
              'skjs': '教师',
              'jw_kcdm': 'FIX-1',
            },
            {
              'kcid': classroomCourseId,
              'kcmc': '组合数学',
              'jw_kcdm': 'FIX-3',
              'skjs': '教师',
            },
          ],
        });
    }
    if (!path.endsWith('/queryListByPage')) return null;
    final body = jsonDecode(readFixtureText('readonly/spoc-page.json'));
    final page = body['content'] as Map<String, dynamic>;
    final row = page['list'][0] as Map<String, dynamic>;
    page.addAll({
      'total': 3,
      'pages': 1,
      'hasNextPage': false,
      'list': [
        for (var i = 1; i <= 3; i++) {...row, ...assignment(i)},
      ],
    });
    return send('SPOC', body);
  }

  Map<String, String> assignment(int i) {
    final name = const ['矩阵练习', '向量练习', '下周练习'][i - 1];
    final h = i == 2 ? '14' : '15';
    return {
      'zyid': 'a$i',
      'kcmc': title,
      'zymc': peer ? '计算$name' : name,
      'zyjzsj': '${day(i == 3 ? 7 : 0)}T$h:59:59.000+00:00',
      'zykssj': '${day(-1)}T08:00:00.000+00:00',
    };
  }
}
