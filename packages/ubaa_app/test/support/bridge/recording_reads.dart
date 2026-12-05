import 'package:ubaa_bindings/ubaa_bindings.dart';

import 'academic_client.dart';
import 'bykc_client.dart' show fixtureBykcCatalogRead;
import 'fixture_route.dart';

final class FixtureReadResponses {
  FixtureReadResponses(this.emptyReads, this.ygdkOverviewFixture);

  final bool emptyReads;
  final BridgeYgdkOverview? ygdkOverviewFixture;

  dynamic read(Invocation invocation) => switch (invocation.memberName) {
    #bykcChosenCourses => _bykcChosenCourses(),
    #bykcCourseFullDetail ||
    #bykcCourseCatalog => _bykcCourseCatalog(invocation),
    #bykcCourseDetail => _bykcCourseDetail(),
    #bykcCourses => _bykcCourses(invocation),
    #bykcProfile => _bykcProfile(),
    #bykcStatistics => _bykcStatistics(),
    #cgyyDayInfo || #hangzhouCgyyDayInfo => _cgyyDayInfo(invocation),
    #cgyyLockCode => _cgyyLockCode(),
    #cgyyOrderDetail => _cgyyOrderDetail(invocation),
    #cgyyOrders || #hangzhouCgyyOrders => _cgyyOrders(invocation),
    #cgyyPurposeTypes => _cgyyPurposeTypes(),
    #cgyySites || #hangzhouCgyySites => _cgyySites(),
    #classroomSearch => _classroomSearch(),
    #evaluationAll => _evaluationAll(),
    #evaluationAllOnRoute => _evaluationAllOnRoute(invocation),
    #examArrangement => _examArrangement(),
    #gradesOverview => _gradesOverview(),
    #grades => _grades(invocation),
    #judgeAssignment => _judgeAssignment(invocation),
    #judgeAssignmentDetails => _judgeAssignmentDetails(invocation),
    #judgeAssignments => _judgeAssignments(),
    #libbookAreaSchedule => _libbookAreaSchedule(invocation),
    #libbookAreaDetail => _libbookAreaDetail(invocation),
    #libbookAreas => _libbookAreas(),
    #libbookBookings => _libbookBookings(invocation),
    #libbookLibraries => _libbookLibraries(),
    #libbookSeats => _libbookSeats(),
    #examTerms || #scheduleTerms => _scheduleTerms(),
    #scheduleToday => _scheduleToday(),
    #scheduleWeek => _scheduleWeek(),
    #scheduleWeeks => _scheduleWeeks(),
    #signinToday => _signinToday(),
    #spocAssignment => _spocAssignment(invocation),
    #spocAssignments => _spocAssignments(),
    #ygdkOverview => _ygdkOverview(),
    #ygdkOverviewOnRoute => _ygdkOverviewOnRoute(invocation),
    #ygdkRecords => _ygdkRecords(invocation),
    #ygdkRecordsOnRoute => _ygdkRecordsOnRoute(invocation),
    _ => throw UnsupportedError(
      'unexpected read call: ${invocation.memberName}',
    ),
  };

  Future<BridgeRoutedBykcChosenCourses> _bykcChosenCourses() {
    return Future<BridgeRoutedBykcChosenCourses>.value(
      BridgeRoutedBykcChosenCourses(
        data: emptyReads
            ? const <BridgeBykcChosenCourse>[]
            : const <BridgeBykcChosenCourse>[
                BridgeBykcChosenCourse(
                  id: 9001,
                  courseId: 9527,
                  courseName: '已选课程',
                  checkin: 0,
                  signEligibility: BridgeActionEligibility.allowed,
                  signOutEligibility: BridgeActionEligibility.denied,
                  deselectEligibility: BridgeActionEligibility.allowed,
                  signConfig: BridgeBykcSignConfig(
                    signPoints: <BridgeBykcSignPoint>[
                      BridgeBykcSignPoint(
                        lat: 39.9901,
                        lng: 116.3001,
                        radius: 100,
                      ),
                    ],
                  ),
                ),
              ],
        route: fixtureWebVpnRoute,
      ),
    );
  }

  dynamic _bykcCourseCatalog(Invocation invocation) {
    return fixtureBykcCatalogRead(invocation, emptyReads: emptyReads);
  }

  Future<BridgeRoutedBykcCourse> _bykcCourseDetail() {
    return Future<BridgeRoutedBykcCourse>.value(
      const BridgeRoutedBykcCourse(
        data: BridgeBykcCourse(
          id: 42,
          courseName: '课程详情',
          status: BridgeBykcCourseStatus.available,
          selectEligibility: BridgeActionEligibility.denied,
          deselectEligibility: BridgeActionEligibility.allowed,
        ),
        route: fixtureWebVpnRoute,
      ),
    );
  }

  dynamic _bykcCourses(Invocation invocation) {
    final named = invocation.namedArguments;
    final page = named[#page] as int;
    final size = named[#size] as int;
    return Future<BridgeRoutedBykcCourses>.value(
      BridgeRoutedBykcCourses(
        data: BridgeBykcCoursePage(
          content: emptyReads
              ? const <BridgeBykcCourse>[]
              : const <BridgeBykcCourse>[
                  BridgeBykcCourse(
                    id: 101,
                    courseName: '课程分页',
                    status: BridgeBykcCourseStatus.available,
                    selectEligibility: BridgeActionEligibility.allowed,
                    deselectEligibility: BridgeActionEligibility.denied,
                  ),
                ],
          totalElements: emptyReads ? 0 : 201,
          totalPages: emptyReads ? 0 : 3,
          size: size,
          number: page,
        ),
        route: fixtureWebVpnRoute,
      ),
    );
  }

  Future<BridgeRoutedBykcProfile> _bykcProfile() {
    return Future<BridgeRoutedBykcProfile>.value(
      const BridgeRoutedBykcProfile(
        data: BridgeBykcUserProfile(
          id: 1,
          employeeId: 'employee-secret',
          realName: '测试用户',
          studentNo: 'student-placeholder',
          collegeName: '测试学院',
        ),
        route: fixtureWebVpnRoute,
      ),
    );
  }

  Future<BridgeRoutedBykcStatistics> _bykcStatistics() {
    return Future<BridgeRoutedBykcStatistics>.value(
      BridgeRoutedBykcStatistics(
        data: BridgeBykcStatistics(
          categories: emptyReads
              ? const <BridgeBykcStatistic>[]
              : const <BridgeBykcStatistic>[
                  BridgeBykcStatistic(
                    categoryName: '美育分类',
                    requiredCount: 2,
                    passedCount: 1,
                    qualified: false,
                  ),
                ],
        ),
        route: fixtureWebVpnRoute,
      ),
    );
  }

  Future<BridgeRoutedCgyyDayInfo> _cgyyDayInfo(Invocation invocation) {
    final named = invocation.namedArguments;
    return Future<BridgeRoutedCgyyDayInfo>.value(
      BridgeRoutedCgyyDayInfo(
        data: BridgeCgyyDayInfo(
          venueSiteId: named[#siteId] as int,
          reservationDate: named[#date] as String,
          availableDates: const <String>[],
          timeSlots: emptyReads
              ? const <BridgeCgyyTimeSlot>[]
              : const <BridgeCgyyTimeSlot>[
                  BridgeCgyyTimeSlot(
                    id: 9,
                    beginTime: '08:00',
                    endTime: '10:00',
                    label: '上午时段',
                  ),
                ],
          spaces: emptyReads
              ? const <BridgeCgyySpaceAvailability>[]
              : const <BridgeCgyySpaceAvailability>[
                  BridgeCgyySpaceAvailability(
                    spaceId: 8,
                    spaceName: '讨论室',
                    venueSiteId: 7,
                    venueSpaceGroupId: 10,
                    slots: <BridgeCgyySlotStatus>[
                      BridgeCgyySlotStatus(
                        timeId: 9,
                        reservationStatus: 1,
                        reservationEligibility: BridgeActionEligibility.allowed,
                        reservationTarget: BridgeCgyyReservationTarget(
                          venueSiteId: 7,
                          reservationDate: '2026-09-04',
                          spaceId: 8,
                          timeId: 9,
                          venueSpaceGroupId: 10,
                          timeOrdinal: 0,
                        ),
                      ),
                    ],
                  ),
                ],
        ),
        route: fixtureWebVpnRoute,
      ),
    );
  }

  Future<BridgeRoutedCgyyLockCode> _cgyyLockCode() {
    return Future<BridgeRoutedCgyyLockCode>.value(
      const BridgeRoutedCgyyLockCode(
        data: BridgeCgyyLockCode(available: false),
        route: fixtureWebVpnRoute,
      ),
    );
  }

  Future<BridgeRoutedCgyyOrder> _cgyyOrderDetail(Invocation invocation) {
    final named = invocation.namedArguments;
    return Future<BridgeRoutedCgyyOrder>.value(
      BridgeRoutedCgyyOrder(
        data: BridgeCgyyOrder(
          id: named[#id] as int,
          orderStatus: 2,
          checkStatus: 2,
          cancelEligibility: BridgeActionEligibility.denied,
          cancelledTarget: BridgeCgyyCancelOrderTarget(
            orderId: named[#id] as int,
          ),
        ),
        route: fixtureWebVpnRoute,
      ),
    );
  }

  dynamic _cgyyOrders(Invocation invocation) {
    final named = invocation.namedArguments;
    final page = named[#page] as int;
    final size = named[#size] as int;
    return Future<BridgeRoutedCgyyOrders>.value(
      BridgeRoutedCgyyOrders(
        data: BridgeCgyyOrdersPage(
          content: emptyReads
              ? const <BridgeCgyyOrder>[]
              : const <BridgeCgyyOrder>[
                  BridgeCgyyOrder(
                    id: 101,
                    theme: '订单分页',
                    orderStatus: 1,
                    checkStatus: 2,
                    cancelEligibility: BridgeActionEligibility.allowed,
                    cancelTarget: BridgeCgyyCancelOrderTarget(orderId: 101),
                  ),
                ],
          totalElements: emptyReads ? 0 : 201,
          totalPages: emptyReads ? 0 : 3,
          size: size,
          number: page,
        ),
        route: fixtureWebVpnRoute,
      ),
    );
  }

  Future<BridgeRoutedCgyyPurposeTypes> _cgyyPurposeTypes() {
    return Future<BridgeRoutedCgyyPurposeTypes>.value(
      BridgeRoutedCgyyPurposeTypes(
        data: BridgeCgyyPurposeTypes(
          items: emptyReads
              ? const <BridgeCgyyPurposeType>[]
              : const <BridgeCgyyPurposeType>[
                  BridgeCgyyPurposeType(key: 2, name: '课程讨论用途'),
                ],
          source: BridgeCgyyPurposeSource.staticFallback,
        ),
        route: fixtureWebVpnRoute,
      ),
    );
  }

  Future<BridgeRoutedCgyySites> _cgyySites() {
    return Future<BridgeRoutedCgyySites>.value(
      BridgeRoutedCgyySites(
        data: emptyReads
            ? const <BridgeCgyyVenueSite>[]
            : const <BridgeCgyyVenueSite>[
                BridgeCgyyVenueSite(
                  id: 7,
                  siteName: '场馆站点',
                  venueName: '场馆',
                  campusName: '校区',
                  siteTelephone: 'telephone-secret',
                ),
              ],
        route: fixtureWebVpnRoute,
      ),
    );
  }

  Future<BridgeRoutedClassroomQuery> _classroomSearch() {
    return Future<BridgeRoutedClassroomQuery>.value(
      BridgeRoutedClassroomQuery(
        data: BridgeClassroomQuery(
          code: 0,
          message: 'ok',
          floors: emptyReads
              ? const <BridgeClassroomFloor>[]
              : const <BridgeClassroomFloor>[
                  BridgeClassroomFloor(
                    name: '主楼',
                    rooms: <BridgeClassroomInfo>[
                      BridgeClassroomInfo(
                        id: 'room-101',
                        floorId: 'F1',
                        name: '教室 101',
                        availableSections: '1,2',
                      ),
                    ],
                  ),
                ],
        ),
        route: fixtureWebVpnRoute,
      ),
    );
  }

  Future<BridgeRoutedEvaluation> _evaluationAll() {
    return Future<BridgeRoutedEvaluation>.value(
      BridgeRoutedEvaluation(
        data: _evaluationCoursesData(emptyReads),
        route: fixtureWebVpnRoute,
      ),
    );
  }

  dynamic _evaluationAllOnRoute(Invocation invocation) {
    final named = invocation.namedArguments;
    final route = named[#route] as BridgeConnectionMode;
    return Future<BridgeCallerPinnedEvaluation>.value(
      BridgeCallerPinnedEvaluation(
        data: _evaluationCoursesData(emptyReads),
        pinnedRoute: route,
      ),
    );
  }

  Future<BridgeRoutedExamArrangement> _examArrangement() {
    return Future<BridgeRoutedExamArrangement>.value(
      BridgeRoutedExamArrangement(
        data: BridgeExamArrangement(
          arranged: emptyReads
              ? const <BridgeExam>[]
              : const <BridgeExam>[
                  BridgeExam(
                    courseName: '考试课程',
                    examTimeDescription: '第十八周',
                    examPlace: '主楼 101',
                  ),
                ],
          notArranged: const <BridgeExam>[],
        ),
        route: fixtureWebVpnRoute,
      ),
    );
  }

  dynamic _gradesOverview() {
    return Future.value(fixtureUndergraduateOverview(fixtureWebVpnRoute));
  }

  Future<BridgeRoutedGrades> _grades(Invocation invocation) {
    final named = invocation.namedArguments;
    return Future<BridgeRoutedGrades>.value(
      BridgeRoutedGrades(
        data: BridgeGradeData(
          termCode: named[#term] as String,
          grades: emptyReads
              ? const <BridgeGrade>[]
              : const <BridgeGrade>[
                  BridgeGrade(
                    courseName: '成绩课程',
                    courseCode: 'GRADE1',
                    score: '95',
                    gradePoint: '4.0',
                  ),
                ],
        ),
        route: fixtureWebVpnRoute,
      ),
    );
  }

  Future<BridgeRoutedJudgeAssignmentDetail> _judgeAssignment(
    Invocation invocation,
  ) {
    final named = invocation.namedArguments;
    return Future<BridgeRoutedJudgeAssignmentDetail>.value(
      BridgeRoutedJudgeAssignmentDetail(
        data: _judgeDetail(
          named[#courseId] as String,
          named[#assignmentId] as String,
        ),
        route: fixtureWebVpnRoute,
      ),
    );
  }

  Future<BridgeRoutedJudgeAssignmentDetails> _judgeAssignmentDetails(
    Invocation invocation,
  ) {
    final named = invocation.namedArguments;
    return Future<BridgeRoutedJudgeAssignmentDetails>.value(
      BridgeRoutedJudgeAssignmentDetails(
        data: emptyReads
            ? const <BridgeJudgeAssignmentDetail>[]
            : (named[#keys] as List<BridgeJudgeAssignmentKey>)
                  .map(
                    (key) => _judgeDetail(
                      key.courseId,
                      key.assignmentId,
                      title: '批量作业 ${key.assignmentId}',
                    ),
                  )
                  .toList(growable: false),
        route: fixtureWebVpnRoute,
      ),
    );
  }

  Future<BridgeRoutedJudgeSummaries> _judgeAssignments() {
    return Future<BridgeRoutedJudgeSummaries>.value(
      BridgeRoutedJudgeSummaries(
        data: emptyReads
            ? const <BridgeJudgeAssignmentSummary>[]
            : const <BridgeJudgeAssignmentSummary>[
                BridgeJudgeAssignmentSummary(
                  courseId: 'course-list-1',
                  courseName: '课程',
                  assignmentId: 'assignment-list-1',
                  title: '作业列表项',
                  totalProblems: 1,
                  submittedCount: 0,
                  submissionStatus: BridgeJudgeSubmissionStatus.unsubmitted,
                  submissionStatusText: '未提交',
                ),
              ],
        route: fixtureWebVpnRoute,
      ),
    );
  }

  Future<BridgeRoutedLibBookAreaSchedule> _libbookAreaSchedule(
    Invocation invocation,
  ) {
    final named = invocation.namedArguments;
    return Future<BridgeRoutedLibBookAreaSchedule>.value(
      BridgeRoutedLibBookAreaSchedule(
        data: BridgeLibBookAreaSchedule(
          id: named[#areaId] as String,
          name: '分区详情',
          days: emptyReads
              ? const []
              : const [
                  BridgeLibBookDaySchedule(
                    bookStart: '00:00',
                    bookEnd: '23:59',
                    bookClose: '23:59',
                    day: '2026-09-04',
                    timeSlots: [
                      BridgeLibBookTimeSlot(
                        id: 'slot-read-1',
                        start: '08:00',
                        end: '10:00',
                        label: '上午',
                      ),
                    ],
                  ),
                ],
        ),
        route: fixtureWebVpnRoute,
      ),
    );
  }

  Future<BridgeRoutedLibBookAreaDetail> _libbookAreaDetail(
    Invocation invocation,
  ) {
    final named = invocation.namedArguments;
    return Future<BridgeRoutedLibBookAreaDetail>.value(
      BridgeRoutedLibBookAreaDetail(
        data: BridgeLibBookAreaDetail(
          id: named[#areaId] as String,
          name: '分区详情',
          availableDates: emptyReads
              ? const <String>[]
              : const <String>['2026-09-04'],
          timeSlots: emptyReads
              ? const <BridgeLibBookTimeSlot>[]
              : const <BridgeLibBookTimeSlot>[
                  BridgeLibBookTimeSlot(
                    id: 'slot-read-1',
                    start: '08:00',
                    end: '10:00',
                    label: '上午',
                  ),
                ],
        ),
        route: fixtureWebVpnRoute,
      ),
    );
  }

  Future<BridgeRoutedLibBookAreas> _libbookAreas() {
    return Future<BridgeRoutedLibBookAreas>.value(
      BridgeRoutedLibBookAreas(
        data: emptyReads
            ? const <BridgeLibBookArea>[]
            : const <BridgeLibBookArea>[
                BridgeLibBookArea(
                  id: 'area-read-1',
                  name: '图书馆分区',
                  areaName: '一层',
                  premisesId: 'premises-1',
                  storeyId: 'storey-1',
                  freeNum: 3,
                  totalNum: 10,
                ),
              ],
        route: fixtureWebVpnRoute,
      ),
    );
  }

  dynamic _libbookBookings(Invocation invocation) {
    final named = invocation.namedArguments;
    final page = named[#page] as int;
    final limit = named[#limit] as int;
    return Future<BridgeRoutedLibBookBookings>.value(
      BridgeRoutedLibBookBookings(
        data: BridgeLibBookBookingsPage(
          bookings: emptyReads
              ? const <BridgeLibBookBooking>[]
              : const <BridgeLibBookBooking>[
                  BridgeLibBookBooking(
                    id: 'booking-read-1',
                    nameMerge: '预约记录',
                    areaName: '一层',
                    seatNo: 'A-01',
                    day: '2026-09-04',
                    beginTime: '08:00',
                    endTime: '10:00',
                    status: 1,
                    statusName: '展示文案声称已结束',
                    cancelEligibility: BridgeActionEligibility.allowed,
                    cancelTarget: 'booking-read-1',
                  ),
                ],
          page: page,
          limit: limit,
          total: emptyReads ? 0 : 9,
        ),
        route: fixtureWebVpnRoute,
      ),
    );
  }

  Future<BridgeRoutedLibBookLibraries> _libbookLibraries() {
    return Future<BridgeRoutedLibBookLibraries>.value(
      BridgeRoutedLibBookLibraries(
        data: emptyReads
            ? const <BridgeLibBookLibrary>[]
            : const <BridgeLibBookLibrary>[
                BridgeLibBookLibrary(
                  id: 'library-read-1',
                  name: '测试图书馆',
                  freeNum: 5,
                  totalNum: 20,
                  storeys: <BridgeLibBookStorey>[],
                ),
              ],
        route: fixtureWebVpnRoute,
      ),
    );
  }

  Future<BridgeRoutedLibBookSeats> _libbookSeats() {
    return Future<BridgeRoutedLibBookSeats>.value(
      BridgeRoutedLibBookSeats(
        data: emptyReads
            ? const <BridgeLibBookSeat>[]
            : const <BridgeLibBookSeat>[
                BridgeLibBookSeat(
                  id: 'seat-read-1',
                  name: '座位 A-01',
                  no: 'A-01',
                  status: 1,
                  statusName: '可用',
                  reserveEligibility: BridgeActionEligibility.allowed,
                  reserveTarget: 'seat-read-1',
                ),
              ],
        route: fixtureWebVpnRoute,
      ),
    );
  }

  Future<BridgeRoutedTerms> _scheduleTerms() {
    return Future<BridgeRoutedTerms>.value(
      BridgeRoutedTerms(
        data: emptyReads
            ? const <BridgeTerm>[]
            : const <BridgeTerm>[
                BridgeTerm(
                  itemCode: '2026-fall',
                  itemName: '秋季学期',
                  selected: true,
                  itemIndex: 1,
                ),
              ],
        route: fixtureWebVpnRoute,
      ),
    );
  }

  Future<BridgeRoutedTodayClasses> _scheduleToday() {
    return Future<BridgeRoutedTodayClasses>.value(
      BridgeRoutedTodayClasses(
        data: emptyReads
            ? const <BridgeTodayClass>[]
            : const <BridgeTodayClass>[
                BridgeTodayClass(
                  bizName: '今日课程',
                  place: '主楼 101',
                  time: '08:00',
                ),
              ],
        route: fixtureWebVpnRoute,
      ),
    );
  }

  Future<BridgeRoutedWeeklySchedule> _scheduleWeek() {
    return Future<BridgeRoutedWeeklySchedule>.value(
      BridgeRoutedWeeklySchedule(
        data: BridgeWeeklySchedule(
          sectionTimes: [],
          arrangedList: emptyReads
              ? const <BridgeCourseClass>[]
              : const <BridgeCourseClass>[
                  BridgeCourseClass(
                    courseCode: 'WEEK1',
                    courseName: '周课表课程',
                    placeName: '主楼 102',
                  ),
                ],
          code: 'week',
          name: '周课表',
        ),
        route: fixtureWebVpnRoute,
      ),
    );
  }

  Future<BridgeRoutedWeeks> _scheduleWeeks() {
    return Future<BridgeRoutedWeeks>.value(
      BridgeRoutedWeeks(
        data: emptyReads
            ? const <BridgeWeek>[]
            : const <BridgeWeek>[
                BridgeWeek(
                  startDate: '2026-09-01',
                  endDate: '2026-09-07',
                  term: '2026-fall',
                  curWeek: true,
                  serialNumber: 4,
                  name: '第 4 周',
                ),
              ],
        route: fixtureWebVpnRoute,
      ),
    );
  }

  Future<BridgeRoutedSigninClasses> _signinToday() {
    return Future<BridgeRoutedSigninClasses>.value(
      BridgeRoutedSigninClasses(
        data: emptyReads
            ? const <BridgeSigninClass>[]
            : const <BridgeSigninClass>[
                BridgeSigninClass(
                  courseId: 'signin-read-1',
                  courseName: '上课课程',
                  classBeginTime: '08:00',
                  classEndTime: '10:00',
                  signStatus: 0,
                  signinEligibility: BridgeActionEligibility.allowed,
                  signinTarget: 'signin-read-1',
                ),
              ],
        route: fixtureWebVpnRoute,
      ),
    );
  }

  Future<BridgeRoutedSpocAssignmentDetail> _spocAssignment(
    Invocation invocation,
  ) {
    final named = invocation.namedArguments;
    return Future<BridgeRoutedSpocAssignmentDetail>.value(
      BridgeRoutedSpocAssignmentDetail(
        data: BridgeSpocAssignmentDetail(
          submitModes: const [],
          allowedExtensions: const [],
          isGroupAssignment: false,
          assignmentId: named[#assignmentId] as String,
          courseId: 'course-1',
          courseName: '课程',
          title: '作业详情',
          submissionStatus: BridgeSpocSubmissionStatus.unsubmitted,
          submissionStatusText: '未提交',
        ),
        route: fixtureWebVpnRoute,
      ),
    );
  }

  Future<BridgeRoutedSpocAssignments> _spocAssignments() {
    return Future<BridgeRoutedSpocAssignments>.value(
      BridgeRoutedSpocAssignments(
        data: BridgeSpocAssignments(
          termCode: '2026-fall',
          assignments: emptyReads
              ? const <BridgeSpocAssignmentSummary>[]
              : const <BridgeSpocAssignmentSummary>[
                  BridgeSpocAssignmentSummary(
                    assignmentId: 'spoc-list-1',
                    courseId: 'course-spoc-1',
                    courseName: 'SPOC 课程',
                    title: 'SPOC 列表作业',
                    submissionStatus: BridgeSpocSubmissionStatus.unsubmitted,
                    submissionStatusText: '未提交',
                  ),
                ],
        ),
        route: fixtureWebVpnRoute,
      ),
    );
  }

  Future<BridgeRoutedYgdkOverview> _ygdkOverview() {
    return Future<BridgeRoutedYgdkOverview>.value(
      BridgeRoutedYgdkOverview(
        data: ygdkOverviewFixture ?? _ygdkOverviewData(emptyReads),
        route: fixtureWebVpnRoute,
      ),
    );
  }

  dynamic _ygdkOverviewOnRoute(Invocation invocation) {
    final named = invocation.namedArguments;
    final route = named[#route] as BridgeConnectionMode;
    return Future<BridgeCallerPinnedYgdkOverview>.value(
      BridgeCallerPinnedYgdkOverview(
        data: ygdkOverviewFixture ?? _ygdkOverviewData(emptyReads),
        pinnedRoute: route,
      ),
    );
  }

  dynamic _ygdkRecords(Invocation invocation) {
    final named = invocation.namedArguments;
    final page = named[#page] as int;
    final size = named[#size] as int;
    return Future<BridgeRoutedYgdkRecords>.value(
      BridgeRoutedYgdkRecords(
        data: _ygdkRecordsData(emptyReads, page: page, size: size),
        route: fixtureWebVpnRoute,
      ),
    );
  }

  dynamic _ygdkRecordsOnRoute(Invocation invocation) {
    final named = invocation.namedArguments;
    final route = named[#route] as BridgeConnectionMode;
    final page = named[#page] as int;
    final size = named[#size] as int;
    return Future<BridgeCallerPinnedYgdkRecords>.value(
      BridgeCallerPinnedYgdkRecords(
        data: _ygdkRecordsData(emptyReads, page: page, size: size),
        pinnedRoute: route,
      ),
    );
  }
}

BridgeYgdkOverview _ygdkOverviewData(bool emptyReads) => BridgeYgdkOverview(
  summary: const BridgeYgdkTermSummary(termCount: 0),
  classifyId: 31,
  classifyName: '分类',
  defaultItemId: 0,
  defaultItemName: '项目',
  items: emptyReads
      ? const <BridgeYgdkItem>[]
      : const <BridgeYgdkItem>[
          BridgeYgdkItem(
            itemId: 7,
            name: '跑步项目',
            kind: 1,
            submitEligibility: BridgeActionEligibility.allowed,
            submitTarget: BridgeYgdkSubmitTarget(classifyId: 31, itemId: 7),
          ),
        ],
);

BridgeEvaluationCoursesResponse _evaluationCoursesData(bool emptyReads) =>
    BridgeEvaluationCoursesResponse(
      courses: emptyReads
          ? const <BridgeEvaluationCourse>[]
          : const <BridgeEvaluationCourse>[
              BridgeEvaluationCourse(
                id: 'task-read-1_questionnaire-read-1_READ1_teacher-read-1',
                kcmc: '评教课程',
                bpmc: '测试教师',
                isEvaluated: false,
                submitEligibility: BridgeActionEligibility.allowed,
                submitTarget: BridgeEvaluationSubmitTarget(
                  rwid: 'task-read-1',
                  wjid: 'questionnaire-read-1',
                  kcdm: 'READ1',
                  bpdm: 'teacher-read-1',
                ),
              ),
            ],
      progress: BridgeEvaluationProgress(
        totalCourses: emptyReads ? 0 : 1,
        evaluatedCourses: 0,
        pendingCourses: emptyReads ? 0 : 1,
      ),
    );

BridgeYgdkRecordsPage _ygdkRecordsData(
  bool emptyReads, {
  required int page,
  required int size,
}) => BridgeYgdkRecordsPage(
  content: emptyReads
      ? const <BridgeYgdkRecord>[]
      : const <BridgeYgdkRecord>[
          BridgeYgdkRecord(
            recordId: 101,
            itemId: 7,
            itemName: '打卡记录',
            place: '校园',
            imageCount: 2,
            isOpen: false,
          ),
        ],
  total: emptyReads ? 0 : 9,
  page: page,
  size: size,
  hasMore: !emptyReads,
);

BridgeJudgeAssignmentDetail _judgeDetail(
  String courseId,
  String assignmentId, {
  String title = '作业详情',
}) => BridgeJudgeAssignmentDetail(
  courseId: courseId,
  courseName: '课程',
  assignmentId: assignmentId,
  title: title,
  totalProblems: 0,
  submittedCount: 0,
  submissionStatus: BridgeJudgeSubmissionStatus.unsubmitted,
  submissionStatusText: '未提交',
  problems: const <BridgeJudgeProblem>[],
);
