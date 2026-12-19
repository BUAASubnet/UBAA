import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../../store/resource_keys.dart';
import '../../support/mapping.dart'
    show
        bridgeActionEligibility,
        bridgeCompactFields,
        bridgeCountResult,
        bridgeField,
        bridgePagination;
part 'cached_models.dart';

BykcCourseRecord _catalogRecord(BridgeBykcCourseCatalogItem entry) {
  final item = entry.course;
  return BykcCourseRecord(
    id: item.id,
    title: item.courseName,
    category:
        _subCategoryLabel(entry.subCategory) ?? _categoryLabel(entry.category),
    location: item.coursePosition,
    start: item.courseStartDate,
    end: item.courseEndDate,
    campus: List.unmodifiable(entry.audienceCampuses),
    status: item.status.name,
    capacity: item.courseMaxCount,
    selected: item.courseCurrentCount,
    selectable: item.selectEligibility == BridgeActionEligibility.allowed,
    alreadySelected: item.selected,
  );
}

FeatureResult bridgeProjectBykcCatalog(
  BridgeBykcCourseCatalogPage data,
  ConnectionMode route,
  BykcCoursesKey key,
) {
  final details = data.content
      .map((entry) {
        final item = entry.course;
        return FeatureDetail(
          title: item.courseName,
          subtitle: item.courseTeacher,
          presentation: bridgeBykcCoursePresentation(item, catalog: entry),
          readNavigation: item.id <= 0
              ? null
              : FeatureReadNavigation(
                  feature: FeatureId.bykc,
                  query: FeatureQuery(
                    view: FeatureQueryView.bykcDetail,
                    courseId: '${item.id}',
                  ),
                ),
          actions: <FeatureAction>[
            BykcSelectAction(
              courseId: item.id,
              eligibility: bridgeActionEligibility(item.selectEligibility),
            ),
            BykcDeselectAction(
              courseId: item.id,
              eligibility: bridgeActionEligibility(item.deselectEligibility),
            ),
          ],
          fields: bridgeCompactFields(<FeatureField?>[
            bridgeField('课程 ID', item.id.toString()),
            bridgeField('地点', item.coursePosition),
            bridgeField('状态', item.status.name),
            item.courseCurrentCount == null
                ? null
                : bridgeField('已选人数', '${item.courseCurrentCount}'),
            item.courseMaxCount == null
                ? null
                : bridgeField('容量', '${item.courseMaxCount}'),
            bridgeField('选课截止', item.courseSelectEndDate),
            bridgeField('退选截止', item.courseCancelEndDate),
          ]),
        );
      })
      .toList(growable: false);
  return bridgeCountResult(
    data.content.length,
    '门博雅课程',
    overview: BykcOverview(courses: data.content.map(_catalogRecord)),
    details: details,
    pagination: bridgePagination(
      page: key.page,
      size: key.size,
      total: data.totalElements,
      totalPages: data.totalPages,
    ),
    resolvedRoute: route,
  );
}

FeatureResult bridgeProjectBykcDetail(
  BridgeBykcCourse data,
  ConnectionMode route, {
  BridgeBykcCourseCatalogItem? catalog,
  BykcCourseSupplement? supplement,
}) {
  final item = data;
  return FeatureResult.success(
    summary: '博雅课程详情',
    details: <FeatureDetail>[
      FeatureDetail(
        title: item.courseName,
        subtitle: item.courseTeacher,
        presentation: bridgeBykcCoursePresentation(
          item,
          isDetail: true,
          catalog: catalog,
          supplement: supplement,
        ),
        readNavigation: item.selected == true
            ? const FeatureReadNavigation(
                feature: FeatureId.bykc,
                query: FeatureQuery(view: FeatureQueryView.bykcChosenCourses),
              )
            : null,
        actions: <FeatureAction>[
          BykcSelectAction(
            courseId: item.id,
            eligibility: bridgeActionEligibility(item.selectEligibility),
          ),
          BykcDeselectAction(
            courseId: item.id,
            eligibility: bridgeActionEligibility(item.deselectEligibility),
          ),
        ],
        fields: bridgeCompactFields(<FeatureField?>[
          bridgeField('课程 ID', item.id.toString()),
          bridgeField('地点', item.coursePosition),
          bridgeField('状态', item.status.name),
          item.courseCurrentCount == null
              ? null
              : bridgeField('已选人数', '${item.courseCurrentCount}'),
          item.courseMaxCount == null
              ? null
              : bridgeField('容量', '${item.courseMaxCount}'),
          bridgeField('开始', item.courseStartDate),
          bridgeField('结束', item.courseEndDate),
          bridgeField('选课开始', item.courseSelectStartDate),
          bridgeField('选课截止', item.courseSelectEndDate),
          bridgeField('退选截止', item.courseCancelEndDate),
          bridgeField(
            '已选',
            item.selected == null
                ? null
                : item.selected!
                ? '是'
                : '否',
          ),
        ]),
      ),
    ],
    resolvedRoute: route,
  );
}

FeatureResult bridgeProjectBykcProfile(
  BridgeBykcUserProfile data,
  ConnectionMode route,
) {
  final item = data;
  return FeatureResult.success(
    summary: '博雅个人资料',
    details: <FeatureDetail>[
      FeatureDetail(
        title: item.realName ?? '博雅个人资料',
        presentation: BykcProfilePresentation(
          id: item.id,
          realName: item.realName,
          studentNo: item.studentNo,
          collegeName: item.collegeName,
        ),
        fields: bridgeCompactFields(<FeatureField?>[
          bridgeField('用户 ID', item.id.toString()),
          bridgeField('姓名', item.realName),
          bridgeField('学号', item.studentNo),
          bridgeField('学院', item.collegeName),
        ]),
      ),
    ],
    resolvedRoute: route,
  );
}

FeatureResult bridgeProjectBykcChosen(
  List<BridgeBykcChosenCourse> data,
  ConnectionMode route, {
  BykcCoursePresentation? fullDetail,
}) => _chosenResult(
  [
    for (final item in data)
      _chosenDetail(
        _bykcChosenPresentation(
          item,
          fullDetail: fullDetail?.id == item.courseId ? fullDetail : null,
        ),
        online: item,
      ),
  ],
  route,
  [
    for (final item in data)
      BykcCourseRecord(
        id: item.courseId,
        recordId: item.id,
        title: item.courseName,
        category:
            _subCategoryLabel(item.subCategory) ??
            _categoryLabel(item.category),
        location: item.coursePosition,
        start: item.courseStartDate,
        end: item.courseEndDate,
        checkin: item.checkin,
      ),
  ],
);

FeatureResult _chosenResult(
  List<FeatureDetail> details,
  ConnectionMode route,
  List<BykcCourseRecord> courses,
) => bridgeCountResult(
  details.length,
  '门已选博雅课程',
  overview: BykcOverview(courses: courses),
  details: details,
  resolvedRoute: route,
);

FeatureDetail _chosenDetail(
  BykcChosenPresentation item, {
  BridgeBykcChosenCourse? online,
}) {
  final requiresCoordinates = item.hasSignPoints != true;
  final signIn = BykcSignAction(
    courseId: item.courseId,
    kind: BykcSignKind.signIn,
    eligibility: online == null
        ? ActionEligibility.unknown
        : bridgeActionEligibility(online.signEligibility),
    requiresCoordinates: requiresCoordinates,
  );
  final signOut = BykcSignAction(
    courseId: item.courseId,
    kind: BykcSignKind.signOut,
    eligibility: online == null
        ? ActionEligibility.unknown
        : bridgeActionEligibility(online.signOutEligibility),
    requiresCoordinates: requiresCoordinates,
  );
  return FeatureDetail(
    title: item.courseName,
    subtitle: item.courseTeacher,
    presentation: item,
    actions: <FeatureAction>[
      BykcDeselectAction(
        courseId: item.courseId,
        eligibility: online == null
            ? ActionEligibility.unknown
            : bridgeActionEligibility(online.deselectEligibility),
      ),
      signIn,
      signOut,
    ],
    fields: bridgeCompactFields(<FeatureField?>[
      bridgeField('课程 ID', item.courseId.toString()),
      bridgeField('地点', item.coursePosition),
      bridgeField('开始', item.courseStartDate),
      bridgeField('结束', item.courseEndDate),
      bridgeField('上课状态', item.checkin?.toString()),
      bridgeField('成绩', item.score?.toString()),
      bridgeField(
        '通过',
        item.pass == null
            ? null
            : item.pass! > 0
            ? '是'
            : '否',
      ),
      if (online != null) bridgeField('可上课', _bykcSignLabel(signIn)),
      if (online != null) bridgeField('可下课', _bykcSignLabel(signOut)),
      bridgeField('上课开放时间', _timeWindow(item.signStartDate, item.signEndDate)),
      bridgeField(
        '下课开放时间',
        _timeWindow(item.signOutStartDate, item.signOutEndDate),
      ),
      if (online != null)
        bridgeField(
          '位置要求',
          _locationRequirement(item.signPointCount, requiresCoordinates),
        ),
      bridgeField('上课类型', item.courseSignType?.toString()),
    ]),
  );
}

FeatureResult bridgeProjectBykcStatistics(
  BridgeBykcStatistics data,
  ConnectionMode route,
) {
  final details = data.categories
      .map(
        (item) => FeatureDetail(
          title: item.categoryName ?? item.subCategoryName ?? '分类',
          presentation: BykcCategoryPresentation(
            categoryName: item.categoryName,
            subCategoryName: item.subCategoryName,
            requiredCount: item.requiredCount,
            passedCount: item.passedCount,
            qualified: item.qualified,
          ),
          subtitle: item.subCategoryName,
          fields: bridgeCompactFields(<FeatureField?>[
            bridgeField('要求数量', item.requiredCount?.toString()),
            bridgeField('通过数量', item.passedCount?.toString()),
            bridgeField(
              '达标',
              item.qualified == null
                  ? null
                  : item.qualified!
                  ? '是'
                  : '否',
            ),
          ]),
        ),
      )
      .toList(growable: false);
  return FeatureResult.success(
    summary: '博雅修读统计',
    overview: BykcOverview(
      progress: [
        for (final item in data.categories)
          (
            category: item.subCategoryName ?? item.categoryName ?? '分类',
            completed: item.passedCount,
            required: item.requiredCount,
          ),
      ],
    ),
    details: [
      FeatureDetail(
        title: '总体净有效次数',
        presentation: BykcStatisticsPresentation(
          totalValidCount: data.totalValidCount,
        ),
      ),
      ...details,
    ],
    resolvedRoute: route,
  );
}

String _bykcSignLabel(BykcSignAction action) => switch (action.eligibility) {
  ActionEligibility.allowed => action.canSubmit ? '是' : '否',
  ActionEligibility.denied => '否',
  ActionEligibility.unknown => '未知',
};

String? _timeWindow(String? start, String? end) {
  final normalizedStart = start?.trim();
  final normalizedEnd = end?.trim();
  if (normalizedStart == null || normalizedStart.isEmpty) return null;
  if (normalizedEnd == null || normalizedEnd.isEmpty) return normalizedStart;
  return '$normalizedStart–$normalizedEnd';
}

String _locationRequirement(int? count, bool requiresCoordinates) {
  if (count == null || count == 0) return '未提供签到点，无法办理上课或下课';
  if (requiresCoordinates) return '签到点配置不完整，无法办理上课或下课';
  return '指定位置（$count 处）';
}

bool _requiresBykcCoordinates(BridgeBykcSignConfig? config) {
  if (config == null || config.signPoints.isEmpty) return true;
  return config.signPoints.any(
    (point) =>
        !point.lat.isFinite ||
        !point.lng.isFinite ||
        !point.radius.isFinite ||
        point.lat < -90 ||
        point.lat > 90 ||
        point.lng < -180 ||
        point.lng > 180 ||
        point.radius <= 0,
  );
}

BykcCoursePresentation bridgeBykcCoursePresentation(
  BridgeBykcCourse item, {
  bool isDetail = false,
  BridgeBykcCourseCatalogItem? catalog,
  BykcCourseSupplement? supplement,
}) => BykcCoursePresentation(
  id: item.id,
  courseName: item.courseName,
  courseTeacher: item.courseTeacher,
  coursePosition: item.coursePosition,
  courseStartDate: item.courseStartDate,
  courseEndDate: item.courseEndDate,
  courseSelectStartDate: item.courseSelectStartDate,
  courseSelectEndDate: item.courseSelectEndDate,
  courseCancelEndDate: item.courseCancelEndDate,
  courseCurrentCount: item.courseCurrentCount,
  courseMaxCount: item.courseMaxCount,
  status: switch (item.status) {
    BridgeBykcCourseStatus.preview => BykcCourseStatus.preview,
    BridgeBykcCourseStatus.available => BykcCourseStatus.available,
    BridgeBykcCourseStatus.full => BykcCourseStatus.full,
    BridgeBykcCourseStatus.selected => BykcCourseStatus.selected,
    BridgeBykcCourseStatus.ended => BykcCourseStatus.ended,
    BridgeBykcCourseStatus.expired => BykcCourseStatus.expired,
  },
  selected: item.selected,
  isDetail: isDetail,
  category: switch (catalog?.category) {
    BridgeBykcCourseCategory.boya => BykcCourseCategory.boya,
    BridgeBykcCourseCategory.unknown => BykcCourseCategory.unknown,
    null => null,
  },
  subCategory: switch (catalog?.subCategory) {
    BridgeBykcCourseSubCategory.moral => BykcCourseSubCategory.moral,
    BridgeBykcCourseSubCategory.aesthetic => BykcCourseSubCategory.aesthetic,
    BridgeBykcCourseSubCategory.labor => BykcCourseSubCategory.labor,
    BridgeBykcCourseSubCategory.safetyHealth =>
      BykcCourseSubCategory.safetyHealth,
    BridgeBykcCourseSubCategory.other => BykcCourseSubCategory.other,
    BridgeBykcCourseSubCategory.unknown => BykcCourseSubCategory.unknown,
    null => null,
  },
  audienceCampuses: List.unmodifiable(
    catalog?.audienceCampuses ?? const <String>[],
  ),
  hasSignPoints: catalog?.hasSignPoints ?? false,
  supplement: supplement,
);

BykcCourseSupplement bridgeBykcSupplement(BridgeBykcCourseFullDetail detail) =>
    BykcCourseSupplement(
      courseContact: detail.courseContact,
      courseContactMobile: detail.courseContactMobile,
      organizerCollegeName: detail.organizerCollegeName,
      descriptionPlainText: detail.descriptionPlainText,
      audienceColleges: List.unmodifiable(detail.audienceColleges),
      audienceTerms: List.unmodifiable(detail.audienceTerms),
      audienceGroups: List.unmodifiable(detail.audienceGroups),
      signConfig: detail.signConfig == null
          ? null
          : BykcSignDisplayConfig(
              signStartDate: detail.signConfig!.signStartDate,
              signEndDate: detail.signConfig!.signEndDate,
              signOutStartDate: detail.signConfig!.signOutStartDate,
              signOutEndDate: detail.signConfig!.signOutEndDate,
              signPointCount: detail.signConfig!.signPointCount,
            ),
      attendance: detail.attendance == null
          ? null
          : BykcAttendanceDisplay(
              recordId: detail.attendance!.recordId,
              courseId: detail.attendance!.courseId,
              checkin: detail.attendance!.checkin,
              pass: detail.attendance!.pass,
            ),
    );

String? _categoryLabel(BridgeBykcCourseCategory? value) => switch (value) {
  BridgeBykcCourseCategory.boya => '博雅课程',
  BridgeBykcCourseCategory.unknown => '未知分类',
  null => null,
};

String? _subCategoryLabel(BridgeBykcCourseSubCategory? value) =>
    switch (value) {
      BridgeBykcCourseSubCategory.moral => '德育',
      BridgeBykcCourseSubCategory.aesthetic => '美育',
      BridgeBykcCourseSubCategory.labor => '劳动教育',
      BridgeBykcCourseSubCategory.safetyHealth => '安全健康',
      BridgeBykcCourseSubCategory.other => '其他方面',
      BridgeBykcCourseSubCategory.unknown => '未知类型',
      null => null,
    };

BykcChosenPresentation _bykcChosenPresentation(
  BridgeBykcChosenCourse item, {
  BykcCoursePresentation? fullDetail,
}) => BykcChosenPresentation(
  recordId: item.id,
  courseId: item.courseId,
  courseName: item.courseName,
  courseTeacher: item.courseTeacher,
  coursePosition: item.coursePosition,
  courseStartDate: item.courseStartDate,
  courseEndDate: item.courseEndDate,
  courseCancelEndDate: item.courseCancelEndDate,
  selectDate: item.selectDate,
  category: _categoryLabel(item.category),
  subCategory: _subCategoryLabel(item.subCategory),
  checkin: item.checkin,
  pass: item.pass,
  score: item.score,
  signStartDate: item.signConfig?.signStartDate,
  signEndDate: item.signConfig?.signEndDate,
  signOutStartDate: item.signConfig?.signOutStartDate,
  signOutEndDate: item.signConfig?.signOutEndDate,
  hasSignPoints: item.signConfig == null
      ? null
      : !_requiresBykcCoordinates(item.signConfig),
  signPointCount: item.signConfig?.signPoints.length,
  courseSignType: item.courseSignType,
  fullDetail: fullDetail,
);

FeatureResult bridgeProjectBykcFullDetail(
  BridgeBykcCourseFullDetail data,
  ConnectionMode route,
) => bridgeProjectBykcDetail(
  data.course.course,
  route,
  catalog: data.course,
  supplement: bridgeBykcSupplement(data),
);
