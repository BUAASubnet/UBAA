import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'assistant/study_checks.dart';
import 'support/rust_sim_lib.dart';
import 'support/sim_campus_server.dart';

class _Campus extends CampusFixtures {
  _Campus(this.now, {super.peer}) : super(readFixtureText);
  final DateTime now;
  @override
  DateTime get today => now;

  String response(String path) => utf8.decode(
    reply(
      SimRecordedRequest(
        route: 'direct',
        kind: 'read',
        method: path.endsWith('Detail.do') ? 'POST' : 'GET',
        url: path.startsWith('https:')
            ? path
            : 'https://byxt.buaa.edu.cn/jwapp/sys/homeapp/api/home/student/$path',
        headers: const {},
        bodyBytes: const [],
      ),
    )!.bodyBytes,
  );
}

void main() {
  test('周日晚考前最后一小时可用，错过后不把考试或下周当作空档', () {
    final last = DateTime.utc(2026, 12, 13, 20);
    bool available(DateTime now) =>
        List.generate(61, (i) => last.add(Duration(minutes: i))).any(
          (start) => freeSlot(now, (
            start: start,
            end: start.add(const Duration(hours: 1)),
          ), []),
        );
    expect(available(last), isTrue);
    expect(available(last.add(const Duration(minutes: 1))), isFalse);
  });
  for (var weekday = 1; weekday <= 7; weekday++) {
    test('星期$weekday 下午：本周每天有课表对应的考试、考前空档和更晚的作业截止时间', () {
      final now = DateTime.utc(2026, 12, 6 + weekday, 16, 15);
      for (final peer in [false, true]) {
        final c = _Campus(now, peer: peer);
        final courses =
            jsonDecode(
                  c.response('getMyScheduleDetail.do'),
                )['datas']['arrangedList']
                as List;
        final exams = jsonDecode(c.response('exams.do'))['datas'] as List;
        final deadlines = [
          for (final i in [2, 1, 3])
            DateTime.parse(c.assignment(i)['zyjzsj']!)
                .add(const Duration(hours: 8)),
        ];
        final judge = c.response(
          'https://judge.buaa.edu.cn/assignment/index.jsp?assignID=101',
        );
        final due = DateTime.parse(
          '${RegExp(r'至 (\d{4}-\d\d-\d\d \d\d:\d\d)').firstMatch(judge)![1]}Z',
        );
        final monday = DateTime.utc(2026, 12, 14);
        expect(
          due.isBefore(deadlines.first) &&
              deadlines.first.isBefore(deadlines[1]) &&
              deadlines[1].isBefore(monday) &&
              !deadlines.last.isBefore(monday),
          isTrue,
        );
        for (final row in courses) {
          final offset = ((row['dayOfWeek'] as int) - weekday) % 7;
          final start = DateTime.parse('${c.day(offset)}T${row['beginTime']}Z');
          final end = DateTime.parse('${c.day(offset)}T${row['endTime']}Z');
          expect(
            freeSlot(
              DateTime.utc(now.year, now.month, now.day),
              (start: start, end: end),
              [],
              thisWeek: false,
            ),
            isFalse,
          );
        }
        final names = <String>{};
        for (var i = 0; i <= 7 - weekday; i++) {
          final day = DateTime.utc(2026, 12, 6 + weekday + i);
          final exam = exams.singleWhere((row) => row['examDate'] == c.day(i));
          expect(names.add(exam['courseName'] as String), isTrue);
          expect(
            courses.any(
              (row) =>
                  row['courseCode'] == exam['courseNo'] &&
                  row['courseName'] == exam['courseName'],
            ),
            isTrue,
          );
          final start = DateTime.parse('${c.day(i)}T${exam['startTime']}Z');
          final end = DateTime.parse('${c.day(i)}T${exam['endTime']}Z');
          expect(start.isBefore(end) && end.isBefore(due), isTrue);
          expect(freeSlot(now, (start: start, end: end), []), isFalse);
          final from = day.add(
            Duration(
              hours: i == 0
                  ? 17
                  : i == 1
                  ? 12
                  : 9,
            ),
          );
          final to = from.add(const Duration(hours: 1));
          expect(
            !to.isAfter(start) && freeSlot(now, (start: from, end: to), []),
            isTrue,
          );
        }
      }
    });
  }
}
