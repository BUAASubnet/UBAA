import 'package:test/test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

void main() {
  test('排课缺少星期不能当作目标日期无课', () {
    final result = homeProjectScheduleDay(
      const FeatureResult.success(
        details: [
          FeatureDetail(
            title: '日期未明课程',
            presentation: ScheduleCoursePresentation(courseCode: 'a'),
          ),
        ],
      ),
      calendarWeek(8, '2026-10-26', '2026-11-01'),
      DateTime(2026, 10, 26),
    );
    expect(result.error, isNotNull);
  });

  test('教学周按日期匹配跨周与年界，冲突和越界日期拒绝', () {
    final weeks = [
      calendarWeek(7, '2026-10-19', '2026-10-25'),
      calendarWeek(8, '2026-10-26', '2026-11-01'),
    ];
    expect(homeWeekOn(weeks, DateTime(2026, 10, 26))?.number, 8);
    expect(homeWeekOn([...weeks, weeks.last], DateTime(2026, 10, 26)), isNull);
    expect(homeWeekOn(weeks, DateTime(2026, 11, 2)), isNull);
    expect(homeParseDate('2026-02-30'), isNull);
    expect(
      homeWeekOn([
        calendarWeek(18, '2026-12-28', '2027-01-03'),
      ], DateTime(2027, 1, 1))?.number,
      18,
    );
  });
  test('时间边界与缺失时间不把课程误判为全部结束', () {
    const course = TodayCoursePresentation(time: '09:50-12:15');
    final date = DateTime(2026, 10, 25);
    expect(
      homeCourseStatus(course, date, DateTime(2026, 10, 25, 9, 49)),
      '未开始',
    );
    expect(
      homeCourseStatus(course, date, DateTime(2026, 10, 25, 9, 50)),
      '进行中',
    );
    expect(
      homeCourseStatus(course, date, DateTime(2026, 10, 25, 12, 15)),
      '已结束',
    );
    expect(homeCoursesFinished([], date, DateTime(2026, 10, 25, 20)), isFalse);
    expect(
      homeCoursesFinished(
        const [
          FeatureDetail(
            title: '未定',
            presentation: TodayCoursePresentation(time: '09:50-待定'),
          ),
        ],
        date,
        DateTime(2026, 10, 25, 20),
      ),
      isFalse,
    );
    expect(homeCoursePeriod('24:00-25:00', date), isNull);
    expect(homeCoursePeriod('12:00-09:00', date), isNull);
    expect(homeCampusTime(DateTime.utc(2026, 10, 25, 16)).day, 26);
  });
  test('周课表只投影目标星期，不把周二课程显示到周一', () {
    final result = homeProjectScheduleDay(
      const FeatureResult.success(
        details: [
          FeatureDetail(
            title: '周一课',
            presentation: ScheduleCoursePresentation(
              courseCode: 'a',
              dayOfWeek: 1,
              beginTime: '08:00',
              endTime: '09:35',
            ),
          ),
          FeatureDetail(
            title: '周二课',
            presentation: ScheduleCoursePresentation(
              courseCode: 'b',
              dayOfWeek: 2,
            ),
          ),
        ],
      ),
      calendarWeek(8, '2026-10-26', '2026-11-01'),
      DateTime(2026, 10, 26),
    );
    expect(result.details.single.title, '周一课');
    expect((result.overview! as HomeScheduleOverview).date, '2026-10-26');
  });
  test('formatHomeTodo 副标题拼接课程名与地点并回退默认文案', () {
    final due = AgendaTime(
      rfc3339: '2026-11-05T10:00:00+08:00',
      timezone: 'Asia/Shanghai',
    );
    AgendaEntry todoEntry({String? courseName, String? location}) =>
        AgendaEntry(
          local: AgendaOccurrence(
            itemId: 'item-1',
            recurrenceId: '2026-11-05T10:00:00+08:00',
            content: AgendaContent(
              kind: AgendaKind.task,
              title: '完成实验报告',
              location: location,
              courseName: courseName,
              allDay: false,
              due: due,
            ),
            overridden: false,
          ),
          timing: AgendaTiming(kind: AgendaTimingKind.deadline, due: due),
          sortTime: due,
          soon: false,
          completed: false,
          hidden: false,
        );

    final now = DateTime(2026, 11, 5, 9);
    expect(
      formatHomeTodo(
        todoEntry(courseName: '计算机网络', location: '新主楼 G201'),
        now: now,
      ).subtitle,
      '计算机网络 · 新主楼 G201',
    );
    expect(
      formatHomeTodo(
        todoEntry(courseName: '计算机网络', location: '   '),
        now: now,
      ).subtitle,
      '计算机网络',
    );
    expect(
      formatHomeTodo(
        todoEntry(courseName: '', location: ''),
        now: now,
      ).subtitle,
      '',
    );
    final task = formatHomeTodo(
      todoEntry(courseName: '', location: ''),
      now: now,
    );
    expect(task.local, isTrue);
    expect(task.localKind, AgendaKind.task);
    expect(task.statusLabel, '待办');
    expect(task.timeLabel, '今天 10:00 截止');
    expect(task.withoutSigninAction().localKind, AgendaKind.task);

    final undatedTask = formatHomeTodo(
      AgendaEntry(
        local: AgendaOccurrence(
          itemId: 'item-2',
          recurrenceId: 'undated',
          content: AgendaContent(
            kind: AgendaKind.task,
            title: '无日期待办',
            allDay: false,
          ),
          overridden: false,
        ),
        timing: AgendaTiming(kind: AgendaTimingKind.undated),
        soon: false,
        completed: false,
        hidden: false,
      ),
      now: now,
    );
    expect(undatedTask.localKind, AgendaKind.task);
    expect(undatedTask.timeLabel, '无日期');
    expect(undatedTask.sortTime, DateTime.utc(9999));

    final start = AgendaTime(
      rfc3339: '2026-11-05T14:00:00+08:00',
      timezone: 'Asia/Shanghai',
    );
    final end = AgendaTime(
      rfc3339: '2026-11-05T15:00:00+08:00',
      timezone: 'Asia/Shanghai',
    );
    final eventTodo = formatHomeTodo(
      AgendaEntry(
        local: AgendaOccurrence(
          itemId: 'item-3',
          recurrenceId: start.rfc3339,
          content: AgendaContent(
            kind: AgendaKind.event,
            title: '小组讨论',
            start: start,
            end: end,
            allDay: false,
          ),
          overridden: false,
        ),
        timing: AgendaTiming(
          kind: AgendaTimingKind.period,
          start: start,
          end: end,
        ),
        sortTime: start,
        soon: true,
        completed: false,
        hidden: false,
      ),
      now: now,
    );
    expect(eventTodo.localKind, AgendaKind.event);
    expect(eventTodo.statusLabel, '');
    expect(eventTodo.timeLabel, '今天 14:00–15:00');
  });
}

WeekPresentation calendarWeek(int number, String start, String end) =>
    WeekPresentation(
      requestTerm: 'term',
      responseTerm: 'term',
      number: number,
      current: number == 7,
      startDate: start,
      endDate: end,
    );
