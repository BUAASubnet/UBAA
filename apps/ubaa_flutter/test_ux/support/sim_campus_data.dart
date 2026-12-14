part of 'sim_campus_state.dart';

/// 按北京日期生成两个学生各自的课表、考试和作业日历。
class CampusFixtures {
  CampusFixtures(this.readFixtureText, {this.peer = false});
  final String Function(String) readFixtureText;
  final bool peer;
  SimTaskCampus? task;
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
  bool interruptSecondRenewal = false;
  int assignmentDetails = 0, orderDetails = 0;
  final renewedCopies = <String>[];
  bool compareElectives = false;
  bool compareGrades = false;
  bool twoEvaluations = false;
  final evaluations = <String>[];
  int catalogReads = 0, loanReads = 0, postRenewReads = 0;

  // 本周每天一场考试。当天留出下午自习时间，次日避开上午课程和研讨室。
  late final _subjects = [
    ('FIX-1', title),
    ('FIX-2', peer ? '概率论' : '图论'),
    ('FIX-4', '离散结构'),
    ('FIX-5', '算法设计'),
    ('FIX-3', '组合数学'),
    ('FIX-6', '数理逻辑'),
    ('FIX-7', '数据结构'),
  ];

  // 首页和周课表使用同一份节次、时间和教室。
  late final _classes = [
    (5, 0, 3, '09:50', '11:25', '丁楼206'),
    (4, 0, 6, '14:00', '15:35', '甲楼301'),
    (0, 1, 1, '08:00', '09:35', room),
    (1, 1, 3, '09:50', '11:25', '乙楼202'),
    (2, 2, 6, '14:00', '15:35', '丁楼202'),
    (3, 3, 6, '14:00', '15:35', '丁楼203'),
    (6, 4, 6, '14:00', '15:35', '丁楼207'),
  ];

  List<Map<String, dynamic>> todayClasses(Map<String, dynamic> sample) => [
    for (final (subject, offset, _, start, end, place) in _classes)
      if (offset == 0)
        {
          ...sample,
          'bizName': _subjects[subject].$2,
          'shortName': _subjects[subject].$2,
          'time': '$start-$end',
          'place': place,
        },
  ];

  int _examHour(int offset) => switch (offset) {
    0 => 21,
    1 => 18,
    _ => 10,
  };

  // 最后一场考试结束后依次截止，保留跨平台排序与下周另一份可提交作业。
  DateTime _deadline(int minute) {
    final offset = DateTime.sunday - today.weekday;
    return DateTime.utc(
      today.year,
      today.month,
      today.day + offset,
      _examHour(offset) + 1,
      minute,
    );
  }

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
        for (final (subject, offset, section, start, end, place) in _classes)
          {
            ...course,
            'courseName': _subjects[subject].$2,
            'placeName': place,
            'courseCode': _subjects[subject].$1,
            'dayOfWeek': (today.weekday + offset - 1) % 7 + 1,
            'beginSection': section,
            'endSection': section + 1,
            'beginTime': start,
            'endTime': end,
          },
      ];
      return send('课表', body);
    }
    if (path.endsWith('/exams.do')) {
      final body = jsonDecode(readFixtureText('readonly/exam.json'));
      final exam = body['datas'][0] as Map;
      final offset = task?.examOffset;
      final last = offset == null ? DateTime.sunday - today.weekday : 0;
      body['datas'] = [
        for (var i = 0; i <= last; i++)
          {
            ...exam,
            'examDate': day(offset ?? i),
            'courseNo': _subjects[i].$1,
            'courseName': _subjects[i].$2,
            'examPlace': room,
            'startTime': '${_examHour(i)}:00',
            'endTime': '${_examHour(i) + 1}:00',
          },
      ];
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
            .replaceAll(
              '2026-08-31 23:00',
              _deadline(20)
                  .toIso8601String()
                  .substring(0, 16)
                  .replaceFirst('T', ' '),
            )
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
    final due = _deadline(i == 2 ? 35 : 50).subtract(const Duration(hours: 8));
    return {
      'zyid': 'a$i',
      'kcmc': title,
      'zymc': peer ? '计算$name' : name,
      'zyjzsj': i == 3
          ? '${day(7)}T15:59:59.000+00:00'
          : due.toIso8601String().replaceFirst('Z', '+00:00'),
      'zykssj': '${day(-1)}T08:00:00.000+00:00',
    };
  }
}
