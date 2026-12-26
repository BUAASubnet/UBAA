import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../feature_adapter.dart';

final class BoyaTrace {
  final boyaReads = <FeatureQuery>[];
  final selections = <int, bool>{};
  final preparedBoya = <(WriteOperation, int, int?)>[];
  bool emptyNext = false;
  int get commitCalls => preparedBoya.length;
}

FakeBridgeAdapter createBoyaAdapter({
  String state = 'normal',
  BoyaTrace? trace,
  Future<void> Function(int page)? beforeRefresh,
}) {
  final log = trace ?? BoyaTrace();
  Future<ActionResult> select(int courseId, bool selected) async {
    final operation = selected
        ? WriteOperation.bykcSelectCourse
        : WriteOperation.bykcDeselectCourse;
    log.preparedBoya.add((operation, courseId, null));
    log.selections[courseId] = selected;
    return ActionResult(operation: operation, success: true, message: '合成选退成功');
  }

  bool takeEmpty() {
    final empty = log.emptyNext || state == 'empty';
    log.emptyNext = false;
    return empty;
  }

  return featureAdapter(
    read: (_, _) =>
        const FeatureResult.empty(resolvedRoute: ConnectionMode.direct),
    readBykcChosen: () async {
      log.boyaReads.add(
        const FeatureQuery(view: FeatureQueryView.bykcChosenCourses),
      );
      return boyaChosenData(
        state,
        empty: takeEmpty(),
        selections: log.selections,
      );
    },
    readBykc: (key) async {
      switch (key) {
        case BykcCoursesKey(:final page, :final size):
          if (log.commitCalls > 0) {
            await beforeRefresh?.call(page);
          }
          log.boyaReads.add(
            FeatureQuery(
              view: FeatureQueryView.summary,
              page: page,
              size: size,
            ),
          );
          return boyaCatalogData(
            page: page,
            size: size,
            state: state,
            empty: takeEmpty(),
            selections: log.selections,
          );
        case BykcCourseDetailKey(:final courseId):
          log.boyaReads.add(
            FeatureQuery(
              view: FeatureQueryView.bykcDetail,
              courseId: '$courseId',
            ),
          );
          return boyaCourseDetailData(
            courseId,
            state: state,
            selections: log.selections,
          );
        case BykcChosenDetailKey(:final courseId):
          log.boyaReads.add(
            FeatureQuery(
              view: FeatureQueryView.bykcChosenCourses,
              courseId: '$courseId',
            ),
          );
          return boyaChosenDetailData(
            courseId,
            state: state,
            empty: takeEmpty(),
            selections: log.selections,
          );
        case BykcStatisticsKey():
          log.boyaReads.add(
            const FeatureQuery(view: FeatureQueryView.bykcStatistics),
          );
          return boyaStatisticsData(state, empty: takeEmpty());
        case BykcProfileKey():
          log.boyaReads.add(
            const FeatureQuery(view: FeatureQueryView.bykcProfile),
          );
          return boyaProfileData(state);
      }
    },
    configure: (client) {
      client.onBykcSelect = (id) => select(id, true);
      client.onBykcDeselect = (id) => select(id, false);
      client.onBykcSign = ({required courseId, required kind, lat, lng}) async {
        if (lat != null || lng != null) throw StateError('此合成目标不要求外部定位');
        log.preparedBoya.add((
          WriteOperation.bykcSignCourse,
          courseId,
          kind.index,
        ));
        throw StateError('合成上课只允许准备和取消');
      };
    },
  );
}

String _suffix(String state) =>
    state == 'long' ? ' 与跨学科创新实践及大学生活专题研讨的较长名称' * 3 : '';

ReadResult<BykcCourseCatalogPage> boyaCatalogData({
  required int page,
  required int size,
  required String state,
  bool empty = false,
  Map<int, bool> selections = const {},
}) {
  final effectivePage = page <= 0 ? 1 : page;
  final effectiveSize = size.clamp(1, 100);
  if (empty) {
    return ReadResult<BykcCourseCatalogPage>(
      resolvedRoute: ConnectionMode.direct,
      data: BykcCourseCatalogPage(
        complete: true,
        content: const <BykcCourseCatalogItem>[],
        totalElements: 0,
        totalPages: 0,
        size: effectiveSize,
        number: effectivePage,
      ),
      pagination: PageInfo(
        page: effectivePage,
        size: effectiveSize,
        total: 0,
        totalPages: 0,
        hasMore: false,
      ),
    );
  }
  final suffix = _suffix(state);
  final count = state == 'many' ? 42 : 7;
  final totalPages = (count / effectiveSize).ceil();
  return ReadResult<BykcCourseCatalogPage>(
    resolvedRoute: ConnectionMode.direct,
    data: BykcCourseCatalogPage(
      complete: true,
      content: [
        for (
          var i = (effectivePage - 1) * effectiveSize;
          i < count && i < effectivePage * effectiveSize;
          i++
        )
          _catalogItem(i, suffix, selection: selections[101 + i]),
      ],
      totalElements: count,
      totalPages: totalPages,
      size: effectiveSize,
      number: effectivePage,
    ),
    pagination: PageInfo(
      page: effectivePage,
      size: effectiveSize,
      total: count,
      totalPages: totalPages,
      hasMore: effectivePage * effectiveSize < count,
    ),
  );
}

ReadResult<BykcCourseFullDetail> boyaCourseDetailData(
  int id, {
  required String state,
  Map<int, bool> selections = const {},
}) {
  if (id < 101 || id > 142) {
    throw const BackendException(UbaaErrorCode.invalidInput);
  }
  return ReadResult<BykcCourseFullDetail>(
    resolvedRoute: ConnectionMode.direct,
    data: _fullDetail(id - 101, _suffix(state), selection: selections[id]),
  );
}

ReadResult<List<BykcChosenCourse>> boyaChosenData(
  String state, {
  bool empty = false,
  Map<int, bool> selections = const {},
}) {
  if (empty) {
    return const ReadResult<List<BykcChosenCourse>>(
      resolvedRoute: ConnectionMode.direct,
      data: <BykcChosenCourse>[],
    );
  }
  final suffix = _suffix(state);
  return ReadResult<List<BykcChosenCourse>>(
    resolvedRoute: ConnectionMode.direct,
    data: [
      for (var i = 0; i < (state == 'many' ? 42 : 3); i++)
        if (selections[101 + i] != false) _chosenCourse(i, suffix),
    ],
  );
}

ReadResult<(BykcChosenCourse?, BykcCourseFullDetail?)> boyaChosenDetailData(
  int courseId, {
  required String state,
  bool empty = false,
  Map<int, bool> selections = const {},
}) {
  final chosenList = boyaChosenData(
    state,
    empty: empty,
    selections: selections,
  ).data;
  final matches = chosenList.where((item) => item.courseId == courseId);
  if (matches.length != 1) {
    return const ReadResult<(BykcChosenCourse?, BykcCourseFullDetail?)>(
      resolvedRoute: ConnectionMode.direct,
      data: (null, null),
    );
  }
  return ReadResult<(BykcChosenCourse?, BykcCourseFullDetail?)>(
    resolvedRoute: ConnectionMode.direct,
    data: (
      matches.single,
      _fullDetail(
        courseId - 101,
        _suffix(state),
        selection: selections[courseId],
      ),
    ),
  );
}

ReadResult<BykcStatistics> boyaStatisticsData(
  String state, {
  bool empty = false,
}) {
  final suffix = _suffix(state);
  return ReadResult<BykcStatistics>(
    resolvedRoute: ConnectionMode.direct,
    data: BykcStatistics(
      totalValidCount: empty ? null : 0,
      categories: empty
          ? const <BykcStatistic>[]
          : [
              for (var i = 0; i < (state == 'many' ? 42 : 5); i++)
                BykcStatistic(
                  categoryName: '博雅课程$suffix',
                  subCategoryName: '分类 ${i + 1}$suffix',
                  requiredCount: i == 4 ? null : 1,
                  passedCount: i == 4 ? null : 9,
                  qualified: i == 4 ? null : i.isOdd,
                ),
            ],
    ),
  );
}

ReadResult<BykcUserProfile> boyaProfileData(String state) {
  final suffix = _suffix(state);
  return ReadResult<BykcUserProfile>(
    resolvedRoute: ConnectionMode.direct,
    data: BykcUserProfile(
      id: 1,
      realName: '合成博雅同学$suffix',
      studentNo: 'synthetic-student',
      collegeName: '合成学院$suffix',
    ),
  );
}

BykcChosenCourse _chosenCourse(int i, String suffix) => BykcChosenCourse(
  id: 9001 + i,
  courseId: 101 + i,
  courseName: '合成已选课 ${i + 1}$suffix',
  courseTeacher: '合成教师$suffix',
  coursePosition: '合成教学楼$suffix',
  courseStartDate: '2026-09-09 08:00:00',
  courseEndDate: '2026-09-09 10:00:00',
  courseCancelEndDate: '2026-09-08 18:00:00',
  selectDate: '2026-09-01 08:00:00',
  category: BykcCourseCategory.boya,
  subCategory: BykcCourseSubCategory.aesthetic,
  checkin: i == 0
      ? 5
      : i == 1
      ? 1
      : null,
  pass: i == 1 ? 1 : null,
  score: i == 0
      ? 0
      : i == 1
      ? 95
      : null,
  signEligibility: i == 0
      ? ActionEligibility.allowed
      : ActionEligibility.denied,
  signOutEligibility: i == 0
      ? ActionEligibility.allowed
      : ActionEligibility.unknown,
  deselectEligibility: i == 0
      ? ActionEligibility.allowed
      : i == 1
      ? ActionEligibility.denied
      : ActionEligibility.unknown,
  signConfig: BykcSignConfig(
    signStartDate: '2026-09-09 07:50:00',
    signEndDate: '2026-09-09 08:10:00',
    signOutStartDate: '2026-09-09 09:50:00',
    signOutEndDate: '2026-09-09 10:10:00',
    signPoints: i == 2
        ? const <BykcSignPoint>[]
        : const <BykcSignPoint>[
            BykcSignPoint(lat: 40.0, lng: 116.3, radius: 50),
          ],
  ),
  courseSignType: 3,
);

BykcCourseCatalogItem _catalogItem(
  int index,
  String suffix, {
  bool? selection,
}) {
  final id = 101 + index;
  final status = selection == true
      ? BykcCourseStatus.selected
      : selection == false
      ? BykcCourseStatus.available
      : const [
          BykcCourseStatus.available,
          BykcCourseStatus.full,
          BykcCourseStatus.selected,
          BykcCourseStatus.preview,
          BykcCourseStatus.available,
          BykcCourseStatus.ended,
          BykcCourseStatus.expired,
        ][index % 7];
  return BykcCourseCatalogItem(
    course: BykcCourse(
      id: id,
      courseName: '合成课程 ${index + 1}$suffix',
      status: status,
      courseTeacher: '合成教师$suffix',
      coursePosition: '合成教室$suffix',
      courseStartDate: '2026-09-09 08:00:00',
      courseEndDate: '2026-09-09 10:00:00',
      courseSelectStartDate: '2026-09-01 08:00:00',
      courseSelectEndDate: '2026-09-08 18:00:00',
      courseCancelEndDate: '2026-09-08 18:00:00',
      selected: index % 7 == 4 ? null : status == BykcCourseStatus.selected,
      courseCurrentCount: index % 7 == 4
          ? null
          : status == BykcCourseStatus.full
          ? 3
          : 1,
      courseMaxCount: 3,
      selectEligibility: status == BykcCourseStatus.selected
          ? ActionEligibility.denied
          : index % 7 == 0
          ? ActionEligibility.allowed
          : index % 7 == 4
          ? ActionEligibility.unknown
          : ActionEligibility.denied,
      deselectEligibility: status == BykcCourseStatus.selected
          ? ActionEligibility.allowed
          : ActionEligibility.denied,
    ),
    category: BykcCourseCategory.boya,
    subCategory: BykcCourseSubCategory.aesthetic,
    audienceCampuses: const ['沙河校区'],
    hasSignPoints: true,
  );
}

BykcCourseFullDetail _fullDetail(int index, String suffix, {bool? selection}) =>
    BykcCourseFullDetail(
      course: _catalogItem(index, suffix, selection: selection),
      courseContact: '合成课程联系人',
      courseContactMobile: '000-TEST-02',
      organizerCollegeName: '合成开课单位',
      descriptionPlainText: '合成课程简介',
      audienceColleges: const ['合成学院'],
      audienceTerms: const ['合成年级'],
      audienceGroups: const ['合成人群'],
      signConfig: const BykcSignConfig(
        signStartDate: '2026-09-09T07:50:00',
        signEndDate: '2026-09-09T08:10:00',
        signOutStartDate: '2026-09-09T09:50:00',
        signOutEndDate: '2026-09-09T10:10:00',
        signPoints: [BykcSignPoint(lat: 40.0, lng: 116.3, radius: 50)],
      ),
    );
