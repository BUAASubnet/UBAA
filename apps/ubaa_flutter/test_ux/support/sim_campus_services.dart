import 'dart:convert';

import 'sim_campus_http.dart';
import 'sim_campus_state.dart';

extension ActivitiesRoutes on CampusResources {
  SimHttpReply lesson(
    SimRecordedRequest req,
    Uri uri,
    SimStudent who,
    CampusFixtures school,
  ) {
    if (req.method != 'GET') return SimHttpReply.unsupported(req);
    final q = uri.queryParameters;
    switch ((uri.port, uri.path)) {
      case (8346, '/') when q['type'] == 'jumpMyCenter':
        return SimHttpReply.text(
          '',
          finalUrl: 'https://iclass.buaa.edu.cn:8346/?loginName=${who.tag}',
        );
      case (8347, '/app/user/login.action') when q['phone'] == who.tag:
        return SimHttpReply.json({
          'STATUS': 0,
          'result': {'id': who.id, 'sessionId': 'lesson-${who.tag}'},
        });
      case (8347, '/app/course/get_stu_course_sched.action')
          when q['id'] == who.id &&
              req.header('sessionid') == 'lesson-${who.tag}':
        if (q['dateStr'] != school.day(0).replaceAll('-', '')) {
          return SimHttpReply.unsupported(req);
        }
        return SimHttpReply.json({
          'STATUS': 0,
          'result': [
            {
              'id': 'sim-course-${who.index}',
              'courseName': '组合数学',
              'classBeginTime': '14:00',
              'classEndTime': '15:35',
              'signStatus': 0,
            },
          ],
        });
    }
    return SimHttpReply.unsupported(req);
  }

  SimHttpReply sport(
    SimRecordedRequest req,
    Uri uri,
    CampusState state,
    SimStudent who,
  ) {
    const base = '/api/Front/Clockin';
    final records = state.forStudent(who)['runs'] as List? ?? [];
    SimHttpReply ok(Object value) =>
        SimHttpReply.json({'code': 1, 'result': value});
    if (req.method == 'GET' &&
        uri.path == '$base/User/campusAppLogin' &&
        uri.queryParameters['code'] == who.tag) {
      return ok({'uid': 7 + who.index, 'token': who.tag});
    }
    if (req.method != 'POST') return SimHttpReply.unsupported(req);
    switch (uri.path) {
      case '$base/Classify/getList':
        return ok({
          'list': [
            {'classify_id': 1, 'name': '阳光体育'},
          ],
        });
      case '$base/Item/getList':
        return ok({
          'list': [
            {'item_id': 2, 'name': '跑步', 'sort': 1},
          ],
        });
      case '$base/Clockin/getCount':
        return ok({'term_count': records.length, 'week_count': records.length});
      case '$base/Term/get':
        return ok({'term_id': 7, 'name': '合成学期'});
      case '$base/Clockin/getList':
        final page = int.tryParse(uri.queryParameters['page'] ?? '');
        final limit = int.tryParse(uri.queryParameters['limit'] ?? '');
        if (page == null || limit == null || page < 1 || limit < 1) {
          return SimHttpReply.unsupported(req);
        }
        return ok({
          'list': records.skip((page - 1) * limit).take(limit).toList(),
          'total': records.length,
        });
      case '/api/Front/Upload/File/post':
        if (!req.bodyText.contains('name="file"; filename=')) {
          return SimHttpReply.unsupported(req);
        }
        return ok({'file_name': 'uploaded.jpg'});
      case '$base/Clockin/clockin':
        final form = Uri.splitQueryString(req.bodyText);
        if (form['item_id'] != '2' ||
            form['classify_id'] != '1' ||
            form['images'] != '["uploaded.jpg"]') {
          return SimHttpReply.unsupported(req);
        }
        if (fault == SimFault.business || fault == SimFault.ineligible) {
          return SimHttpReply.json({'code': 0});
        }
        final id = 8 + records.length;
        final row = {
          'record_id': id,
          'item_id': 2,
          'item_name': '跑步',
          'place': form['place'],
          'start_time': form['start_time'],
          'end_time': form['end_time'],
          'isopen': int.tryParse(form['isopen'] ?? ''),
        };
        return state.save(
          who,
          {
            'runs': [row, ...records],
          },
          ok({'record_id': id}),
          fault,
        );
    }
    return SimHttpReply.unsupported(req);
  }

  SimHttpReply evaluation(
    SimRecordedRequest req,
    Uri uri,
    CampusState state,
    SimStudent who,
    CampusFixtures school,
  ) {
    const base = '/pjxt/evaluationMethodSix';
    final q = uri.queryParameters;
    final courses = {
      'FIX-1': school.title,
      if (school.twoEvaluations) 'FIX-2': '图论',
    };
    String key(String code) => code == 'FIX-1' ? 'evaluated' : 'evaluated2';
    bool done(String code) => state.forStudent(who)[key(code)] == true;
    SimHttpReply ok(Object value) =>
        SimHttpReply.json({'code': 200, 'result': value});
    switch ((req.method, uri.path)) {
      case ('GET', '/pjxt/cas'):
        return SimHttpReply.text('');
      case (
        'GET',
        '/pjxt/personnelEvaluation/listObtainPersonnelEvaluationTasks',
      ):
        return ok({
          'list': [
            {'rwid': 'task-1', 'rwmc': '课程评教'},
          ],
        });
      case ('GET', '$base/getQuestionnaireListToTask')
          when q['rwid'] == 'task-1':
        return ok([
          {'wjid': 'form-1', 'wjmc': '教学问卷', 'msid': 'mode-1'},
        ]);
      case ('GET', '$base/getRequiredReviewsData') when q['wjid'] == 'form-1':
        return ok([
          for (final entry in courses.entries)
            {
              'kcdm': entry.key,
              'bpdm': 'teacher-1',
              'kcmc': entry.value,
              'bpmc': '教师',
              'ypjcs': done(entry.key) ? 1 : 0,
              'xypjcs': 1,
              'sxz': 'student-kind',
              'pjrdm': who.tag,
              'pjrmc': who.name,
              'rwh': entry.key == 'FIX-1' ? 'row-1' : 'row-2',
              'xn': '2025',
              'xq': '1',
              'xnxq': '2025-2026-1',
              'yxsfktjst': '0',
            },
        ]);
      case ('POST', '$base/reviseQuestionnairePattern'):
        if (jsonDecode(req.bodyText)['wjid'] != 'form-1') {
          return SimHttpReply.unsupported(req);
        }
        return SimHttpReply.json({'code': 200});
      case ('GET', '$base/getQuestionnaireTopic')
          when courses.containsKey(q['kcdm']) &&
              q['wjid'] == 'form-1' &&
              q['pjrdm'] == who.tag:
        return ok([
          {
            'pjmap': {'source': 'fixture'},
            'pjxtWjWjbReturnEntity': {
              'wjzblist': [
                {
                  'tklist': [
                    {
                      'tmlx': '1',
                      'tmid': 'question-1',
                      'tmxxlist': [
                        {'tmxxid': 'option-a'},
                        {'tmxxid': 'option-b'},
                      ],
                    },
                    {
                      'tmlx': '6',
                      'tmid': 'subjective-1',
                      'tmxxlist': [
                        {'tmxxid': 'subjective-option'},
                      ],
                    },
                  ],
                },
              ],
            },
            'pjxtPjjgPjjgckb': [
              {
                'wjssrwid': 'assignment-1',
                'bprdm': q['bpdm'],
                'bprmc': q['bpmc'],
                'kcdm': q['kcdm'],
                'kcmc': q['kcmc'],
                'pjfs': '1',
                'pjid': 'evaluation-1',
                'pjlx': '2',
                'pjrdm': q['pjrdm'],
                'pjrjsdm': 'student-role-1',
                'pjrxm': q['pjrmc'],
                'xnxq': q['xnxq'],
                'sfxxpj': '1',
              },
            ],
          },
        ]);
      case ('POST', '$base/submitSaveEvaluation'):
        final row = (jsonDecode(req.bodyText)['pjjglist'] as List).singleOrNull;
        final code = row?['kcdm'];
        if (code is! String ||
            !courses.containsKey(code) ||
            row?['pjrdm'] != who.tag ||
            row?['wjid'] != 'form-1') {
          return SimHttpReply.unsupported(req);
        }
        school.evaluations.add(code);
        if (done(code) ||
            fault == SimFault.business ||
            fault == SimFault.ineligible) {
          return SimHttpReply.json({'code': 500});
        }
        return state.save(
          who,
          {key(code): true},
          SimHttpReply.json({'code': 200}),
          fault,
        );
    }
    return SimHttpReply.unsupported(req);
  }
}
