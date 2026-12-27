import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

ResourceStore fixtureStore([FakeBridgeSessionClient? client]) {
  final store = ResourceStore(client: client ?? FakeBridgeSessionClient());
  addTearDown(store.dispose);
  return store;
}

ReadResult<GradeData> fixtureGrades(Iterable<String> titles) => ReadResult(
  data: GradeData(
    termCode: '20261',
    grades: [
      for (final title in titles)
        Grade(courseName: title, score: '85', credit: 2),
    ],
  ),
);

const fixtureExams = ReadResult<ExamArrangement>(
  data: ExamArrangement(
    arranged: [
      Exam(
        courseName: '保留课程 1',
        examDate: '2099-12-23',
        startTime: '09:00',
        examPlace: '主楼',
      ),
    ],
    notArranged: [Exam(courseName: '待安排课程')],
  ),
);

const catalogKey = BykcCoursesKey(page: 1, size: 20, all: true);

ReadResult<BykcCourseCatalogPage> fixtureCatalog(
  String name, {
  int page = 1,
  int total = 1,
}) => ReadResult(
  resolvedRoute: ConnectionMode.direct,
  pagination: PageInfo(page: page, size: 20, total: total, totalPages: total),
  data: BykcCourseCatalogPage(
    complete: true,
    content: [
      BykcCourseCatalogItem(
        course: BykcCourse(
          id: 41 + page,
          courseName: name,
          status: BykcCourseStatus.available,
          selected: false,
          selectEligibility: ActionEligibility.allowed,
          deselectEligibility: ActionEligibility.denied,
        ),
        audienceCampuses: [],
        hasSignPoints: true,
      ),
    ],
    totalElements: total,
    totalPages: total,
    size: 20,
    number: page,
  ),
);

ReadResult<WeeklySchedule> fixtureWeek(String name) => ReadResult(
  data: WeeklySchedule(
    arrangedList: [
      CourseClass(
        courseCode: 'CS',
        courseName: name,
        placeName: '主楼 101',
        dayOfWeek: 1,
        beginSection: 1,
        endSection: 2,
        beginTime: '08:00',
        endTime: '09:35',
      ),
    ],
    code: '20261',
    name: '第 7 周',
    sectionTimes: [],
  ),
);

void seedSchedule(
  ResourceStore store,
  ReadResult<WeeklySchedule> schedule, {
  bool stale = false,
}) {
  final now = DateTime.now();
  store.scheduleTerms.seed(
    const ReadResult(
      data: [
        Term(itemCode: '20261', itemName: '秋季学期', selected: true, itemIndex: 1),
      ],
    ),
    updatedAt: now,
  );
  store.scheduleWeeks.seed(
    ReadResult(
      data: [
        Week(
          term: '20261',
          name: schedule.data.name,
          serialNumber: 7,
          curWeek: true,
          startDate: '2026-10-12',
          endDate: '2026-10-18',
        ),
      ],
    ),
    updatedAt: now,
  );
  store.scheduleWeek.seed(schedule, updatedAt: now, stale: stale);
}

ReadResult<CgyyOrdersPage> fixtureOrders(String title) => ReadResult(
  resolvedRoute: ConnectionMode.direct,
  pagination: const PageInfo(page: 1, size: 20, total: 1, totalPages: 1),
  data: CgyyOrdersPage(
    complete: true,
    content: [
      CgyyOrder(
        id: 11,
        venueName: title,
        orderStatus: 1,
        checkStatus: 1,
        cancelEligibility: ActionEligibility.allowed,
        cancelTarget: const CgyyCancelOrderTarget(orderId: 11),
      ),
    ],
    totalElements: 1,
    totalPages: 1,
    size: 20,
    number: 0,
  ),
);
