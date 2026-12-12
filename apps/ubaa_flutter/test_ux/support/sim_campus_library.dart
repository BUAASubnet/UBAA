import 'dart:convert';

import 'sim_campus_http.dart';
import 'sim_campus_state.dart';

extension SeatsRoutes on CampusResources {
  SimHttpReply librarySeat(
    SimRecordedRequest req,
    Uri uri,
    CampusState state,
    SimStudent who,
    CampusFixtures school,
  ) {
    if (req.method == 'GET' &&
        uri.path == '/v4/login/cas' &&
        uri.queryParameters['ticket'] == 'ST-${who.tag}') {
      return SimHttpReply.text(
        '',
        finalUrl:
            'https://booking.lib.buaa.edu.cn/h5/index.html#/cas/?cas=${who.tag}',
      );
    }
    if (req.method != 'POST') return SimHttpReply.unsupported(req);
    final form = jsonDecode(req.bodyText);
    if (uri.path == '/v4/login/user' && form['cas'] == who.tag) {
      return SimHttpReply.json({
        'code': 0,
        'data': {
          'member': {'token': who.tag},
        },
      });
    }
    if (req.header('authorization') != 'bearer${who.tag}') {
      return const SimHttpReply(status: 401);
    }
    final rows = [
      for (final r in state.forStudent(who)['seats'] as List? ?? [])
        Map<String, dynamic>.from(r),
    ];
    final days = [for (var i = 0; i < 3; i++) school.day(i)];
    bool free(String date) =>
        !rows.any((row) => row['status'] == 1 && row['day'] == date) &&
        fault != SimFault.ineligible;
    SimHttpReply ok(Object body) =>
        SimHttpReply.json({'code': 1, 'data': body});
    switch (uri.path) {
      case '/v4/space/pcTopFor' when form['day'] != null:
        return ok({
          'list': [
            {
              'id': 'p1',
              'name': '示例图书馆',
              'freeNum': free(form['day']) ? 1 : 0,
              'totalNum': 1,
              'storeys': [
                {
                  'id': 'f1',
                  'name': '一层',
                  'freeNum': free(form['day']) ? 1 : 0,
                  'totalNum': 1,
                },
              ],
            },
          ],
        });
      case '/v4/space/pick' when form['premisesIds'] == 'p1':
        return ok({
          'area': [
            {
              'id': 'a1',
              'name': '安静自习区',
              'freeNum': free(form['date']) ? 1 : 0,
              'totalNum': 1,
            },
          ],
        });
      case '/v4/Space/map' when form['id'] == 'a1':
        return ok({
          'area': {'id': 'a1', 'name': '安静自习区'},
          'date': {
            'list': [
              for (final day in days)
                {
                  'day': day,
                  'book_start': '00:00',
                  'book_end': '23:59',
                  'book_close': '23:59',
                  'times': [
                    {'id': 'm1', 'start': '14:00', 'end': '15:00'},
                  ],
                },
            ],
          },
        });
      case '/v4/Space/seat'
          when form['id'] == 'a1' &&
              days.contains(form['day']) &&
              form['start_time'] == '14:00' &&
              form['end_time'] == '15:00':
        return ok({
          'list': [
            if (free(form['day']))
              {'id': 's1', 'name': '窗边座位', 'no': '001', 'status': 1},
          ],
        });
      case '/v4/member/seat':
        final page = form['page'] as int, limit = form['limit'] as int;
        if (page < 1 || limit < 1) return SimHttpReply.unsupported(req);
        return ok({
          'data': rows.skip((page - 1) * limit).take(limit).toList(),
          'total': rows.length,
          'current_page': page,
          'per_page': limit,
        });
      case '/v4/space/confirm'
          when form['seat_id'] == 's1' &&
              form['segment'] == 'm1' &&
              days.contains(form['day']):
        final date = form['day'];
        if (!free(date) || fault == SimFault.business) {
          return SimHttpReply.json({'code': 0});
        }
        final sequence =
            (state.forStudent(who)['seatSequence'] as int? ?? 0) + 1;
        final id = 'booking-${who.index}-$sequence';
        rows.insert(0, {
          'id': id,
          'name': '安静自习区',
          'day': date,
          'no': '001',
          'beginTime': '14:00',
          'endTime': '15:00',
          'status': 1,
        });
        return state.save(
          who,
          {'seats': rows, 'seatSequence': sequence},
          SimHttpReply.json({
            'code': 1,
            'message': '操作成功',
            'data': {
              'bookInfo': {'id': id},
            },
          }),
          fault,
        );
      case '/v4/space/cancel':
        final row = rows
            .where((r) => r['id'] == form['id'] && r['status'] == 1)
            .singleOrNull;
        if (row == null ||
            fault == SimFault.business ||
            fault == SimFault.ineligible) {
          return SimHttpReply.json({'code': 0, 'message': '取消失败'});
        }
        rows.remove(row);
        return state.save(
          who,
          {'seats': rows},
          SimHttpReply.json({'code': 1, 'message': '取消成功'}),
          fault,
        );
    }
    return SimHttpReply.unsupported(req);
  }
}
