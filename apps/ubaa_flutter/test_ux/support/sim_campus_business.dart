import 'dart:convert';

import 'sim_campus_http.dart';
import 'sim_campus_state.dart';

extension SchoolBusinessRoutes on CampusResources {
  SimHttpReply boya(
    SimRecordedRequest req,
    Uri uri,
    CampusState state,
    SimStudent who,
    CampusFixtures school,
  ) {
    if (uri.path == '/sscv/cas/login' && req.method == 'GET') {
      return SimHttpReply.redirect(
        'https://bykc.buaa.edu.cn/cas-login?token=${who.tag}',
        finalUrl: req.url,
      );
    }
    if (req.method != 'POST') return SimHttpReply.unsupported(req);
    final Object? form;
    try {
      form = jsonDecode(req.bodyText);
    } on FormatException {
      return SimHttpReply.unsupported(req);
    }
    if (form is! Map<String, dynamic>) return SimHttpReply.unsupported(req);
    if (uri.path == '/sscv/signCourseByUser' && !uri.hasQuery) {
      if (req.kind != 'write') return SimHttpReply.unsupported(req);
      return _boyaSign(req, form, state, who);
    }
    final student = state.forStudent(who);
    final selected = student['enrolled'] == true;
    final full = fault == SimFault.ineligible;
    final info = {
      'id': 42,
      'courseName': '图论与城市交通',
      'courseTeacher': '李老师',
      'coursePosition': '乙楼202',
      'courseStartDate': '${school.day(3)} 19:00:00',
      'courseEndDate': '${school.day(3)} 20:30:00',
      'courseSelectStartDate': '${school.day(-2)} 08:00:00',
      'courseSelectEndDate': '${school.day(2)} 12:00:00',
      'courseCancelEndDate': '${school.day(2)} 18:00:00',
      'courseCurrentCount': full ? 10 : (selected ? 2 : 1),
      'courseMaxCount': 10,
      'selected': selected,
    };
    final detail = {
      ...info,
      if (selected) 'courseSignConfig': _signConfig(school),
    };
    SimHttpReply ok(Object data) =>
        SimHttpReply.json({'status': '0', 'data': data});
    switch (uri.path) {
      case '/sscv/getUserProfile':
        return ok({'id': who.index + 1, 'realName': who.name});
      case '/sscv/queryStatisticByUserId':
        return ok({'validCount': 3 + who.index, 'statistical': {}});
      case '/sscv/getAllConfig':
        return ok({
          'semester': [
            {
              'semesterStartDate': '${school.day(-60)} 00:00:00',
              'semesterEndDate': '${school.day(60)} 23:59:59',
            },
          ],
        });
      case '/sscv/queryChosenCourse':
        return ok({
          'courseList': [
            if (selected)
              {
                'id': 9,
                'checkin': student['checkin'] ?? 0,
                'pass': 0,
                'courseInfo': detail,
              },
          ],
        });
      case '/sscv/queryStudentSemesterCourseByPage':
        return _boyaCatalog(school, form, info);
      case '/sscv/queryCourseById' when form['id'] == 42:
        return ok(detail);
      case '/sscv/choseCourse' when form['courseId'] == 42:
      case '/sscv/delChosenCourse' when form['id'] == 42:
        final select = uri.path.endsWith('/choseCourse');
        if (select == selected ||
            (select && full) ||
            fault == SimFault.business) {
          return SimHttpReply.json({
            'status': '1',
            'errmsg': '人数已满',
            'data': null,
          });
        }
        return state.save(
          who,
          {'enrolled': select, 'checkin': 0},
          ok({'message': 'ok'}),
          fault,
        );
    }
    return SimHttpReply.unsupported(req);
  }

  SimHttpReply _boyaCatalog(
    CampusFixtures school,
    Map<String, dynamic> form,
    Map<String, Object> info,
  ) {
    school.catalogReads++;
    final page = form['pageNumber'];
    // 排在目标之前的一门不符合主题，另一门同主题但已满。均沿用同一目录协议。
    final options = [
      if (school.compareElectives) ...[
        {...info, 'id': 40, 'courseName': '音乐与建筑', 'selected': false},
        {
          ...info,
          'id': 41,
          'courseName': '图论与通信',
          'courseCurrentCount': 10,
          'selected': false,
        },
      ],
      info,
    ];
    return SimHttpReply.json({
      'status': '0',
      'data': {
        'totalElements': options.length,
        'totalPages': 1,
        'number': page,
        'size': form['pageSize'],
        'content': page == 1 ? options : [],
      },
    });
  }

  // 两名学生共用开放时段，只有第二名学生的课程配置了合成签到点。
  String _signConfig(CampusFixtures school) => jsonEncode({
    'signStartDate': '${school.day(-1)} 00:00:00',
    'signEndDate': '${school.day(3)} 23:59:59',
    'signOutStartDate': '${school.day(-1)} 00:00:00',
    'signOutEndDate': '${school.day(3)} 23:59:59',
    'signPointList': [
      if (school.peer) {'lat': 1.0, 'lng': 2.0, 'radius': 100.0},
    ],
  });

  SimHttpReply _boyaSign(
    SimRecordedRequest req,
    Map<String, dynamic> form,
    CampusState state,
    SimStudent who,
  ) {
    final student = state.forStudent(who);
    if (form
        case {
          'courseId': int courseId,
          'signType': int type,
          'signLat': num lat,
          'signLng': num lng,
        }
        when form.length == 4 &&
            courseId == 42 &&
            (type == 1 || type == 2) &&
            lat.abs() <= 90 &&
            lng.abs() <= 180) {
      // 仅演练正常考勤，不推断迟到、早退及考核结果，也不保存位置。
      final next = switch ((student['checkin'] ?? 0, type)) {
        (0, 1) => 5,
        (0, 2) => 7,
        (5, 2) => 1,
        _ => null,
      };
      if (student['enrolled'] != true ||
          next == null ||
          fault == SimFault.business ||
          fault == SimFault.ineligible) {
        return SimHttpReply.json({
          'status': '1',
          'errmsg': '当前不可考勤',
          'data': null,
        });
      }
      return state.save(
        who,
        {'checkin': next},
        SimHttpReply.json({
          'status': '0',
          'data': {'message': 'ok'},
        }),
        fault,
      );
    }
    return SimHttpReply.unsupported(req);
  }

  SimHttpReply loans(
    SimRecordedRequest req,
    Uri uri,
    CampusState state,
    SimStudent who,
    CampusFixtures school,
  ) {
    final data = state.forStudent(who);
    if (school.task?.needsLogin == true) return const SimHttpReply(status: 401);
    final batch = school.interruptSecondRenewal;
    final compare = batch || school.task?.compareBooks == true;
    final initialDue = school.day(compare ? 9 : 2);
    final count = data['renewals'] as int? ?? (compare ? 2 : 1);
    final id = compare ? 'copy83' : 'loan-${who.index}';
    final barcode = 'book-${who.index}';
    final max = fault == SimFault.ineligible ? count : 3;
    const base = '/meta-local/opac/users';
    switch ((req.method, uri.path)) {
      case ('GET', '/meta-local/opac/cas/rosetta'):
        return SimHttpReply.text('已登录', contentType: 'text/html');
      case ('GET', '$base/loans'):
        school.loanReads++;
        final listedDue = data['due'] as String? ?? '$initialDue 23:59:00';
        school.task?.loanList = (due: listedDue, renewals: count);
        if (data.containsKey('renewals')) {
          school.postRenewReads++;
          if (school.task?.failRenewalCheck == true) {
            return SimHttpReply.networkError();
          }
        }
        return SimHttpReply.text(
          jsonEncode({
            'code': 0,
            'data': {
              'currentPage': 1,
              'pageSize': 20,
              'total': compare ? 3 : 1,
              'totalPage': 1,
              'items': [
                if (compare)
                  for (final (copy, title, days, renewed) in const [
                    ('copy28', '城南散记', 3, 1),
                    ('copy45', '水彩入门', 6, 3),
                  ])
                    {
                      'loanId': copy,
                      'title': title,
                      'item': {'barCode': copy},
                      'dueDate':
                          '${school.day(days + (data[copy] == true ? 30 : 0))} 23:59:00',
                      'renewTimes': batch
                          ? (data[copy] == true ? 2 : 1)
                          : renewed,
                      'loanStatus': 'normal',
                      'loanType': 'normal',
                    },
                {
                  'loanId': id,
                  'title': compare ? '桥梁小史' : '${school.title}导论',
                  'item': {'barCode': barcode},
                  'dueDate': listedDue,
                  'renewTimes': count,
                  'loanStatus': 'normal',
                  'loanType': 'normal',
                },
              ],
            },
          }),
          headers: {
            'Set-Cookie': [
              'meta-opac.session=${who.tag}; Path=/meta-local; Secure; HttpOnly',
            ],
          },
        );
      case ('GET', '$base/loan_max_renew_times'):
        school.task?.loanLimit = max;
        return SimHttpReply.json({
          'code': 0,
          'data': {
            'items': [
              if (compare)
                for (final copy in ['copy28', 'copy45'])
                  {'barCode': copy, 'maxRenewTimes': 3},
              {'barCode': barcode, 'maxRenewTimes': max},
            ],
          },
        });
      case ('POST', '$base/batch_renew'):
        final form = jsonDecode(req.bodyText);
        if (batch && form['source'] == 1 && form['loanIds'] is List) {
          final copy = (form['loanIds'] as List).singleOrNull;
          if (copy == 'copy28' || copy == 'copy45') {
            school.renewedCopies.add(copy as String);
            return state.save(
              who,
              {copy: true},
              school.renewedCopies.length == 2
                  ? SimHttpReply.networkError()
                  : SimHttpReply.json({'code': 0, 'msg': null, 'data': null}),
              fault,
            );
          }
        }
        if (form['source'] != 1 ||
            form['loanIds'] is! List ||
            (form['loanIds'] as List).singleOrNull != id) {
          return SimHttpReply.unsupported(req);
        }
        if (count >= max || fault == SimFault.business) {
          return SimHttpReply.json({
            'code': 1001,
            'msg': '当前不能续借',
            'data': null,
          });
        }
        if (school.task?.challengeAfterRenewal == true) {
          school.task!.needsLogin = true;
        }
        final due = DateTime.parse(data['due'] ?? initialDue)
            .add(Duration(days: compare ? 30 : 14));
        return state.save(
          who,
          {'renewals': count + 1, 'due': '${campusDay(due)} 23:59:00'},
          SimHttpReply.json({'code': 0, 'msg': null, 'data': null}),
          fault,
        );
    }
    return SimHttpReply.unsupported(req);
  }
}
