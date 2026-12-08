import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../support/mapping.dart'
    show bridgeCompactFields, bridgeCountResult, bridgeField, bridgePagination;
part 'cached_models.dart';

/// 博雅选课列表每页条数。学校接口生成列表时每门课约需 0.3 秒，
/// 小页先显示首屏，后续页由列表按需在线读取。
const bridgeBykcCatalogPageSize = 8;

FeatureResult bridgeProjectBykcCourses(
  BridgeBykcCoursePage data,
  ConnectionMode route, {
  required int requestedPage,
  required int requestedSize,
  Map<int, BridgeBykcCourseCatalogItem> catalog = const {},
}) {
  final details = data.content
      .map(
        (item) => FeatureDetail(
          title: item.courseName,
          subtitle: item.courseTeacher,
          presentation: bridgeBykcCoursePresentation(
            item,
            catalog: catalog[item.id],
          ),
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
              eligibility: _toBykcActionEligibility(item.selectEligibility),
            ),
            BykcDeselectAction(
              courseId: item.id,
              eligibility: _toBykcActionEligibility(item.deselectEligibility),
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
        ),
      )
      .toList(growable: false);
  return bridgeCountResult(
    data.content.length,
    '门博雅课程',
    details: details,
    pagination: bridgePagination(
      page: requestedPage,
      size: requestedSize,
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
            eligibility: _toBykcActionEligibility(item.selectEligibility),
          ),
          BykcDeselectAction(
            courseId: item.id,
            eligibility: _toBykcActionEligibility(item.deselectEligibility),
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
  bool persisted = false,
  Map<(int, int), bool> cachedSignPoints = const {},
  BykcCoursePresentation? fullDetail,
}) {
  final details = data
      .map((item) {
        final signEligibility = _toBykcActionEligibility(item.signEligibility);
        final signOutEligibility = _toBykcActionEligibility(
          item.signOutEligibility,
        );
        final requiresCoordinates = _requiresBykcCoordinates(item.signConfig);
        return FeatureDetail(
          title: item.courseName,
          subtitle: item.courseTeacher,
          presentation: _bykcChosenPresentation(
            item,
            persisted: persisted,
            hasSignPoints: cachedSignPoints[(item.id, item.courseId)],
            fullDetail: fullDetail?.id == item.courseId ? fullDetail : null,
          ),
          actions: <FeatureAction>[
            BykcDeselectAction(
              courseId: item.courseId,
              eligibility: _toBykcActionEligibility(item.deselectEligibility),
            ),
            BykcSignAction(
              courseId: item.courseId,
              kind: BykcSignKind.signIn,
              eligibility: signEligibility,
              requiresCoordinates: requiresCoordinates,
            ),
            BykcSignAction(
              courseId: item.courseId,
              kind: BykcSignKind.signOut,
              eligibility: signOutEligibility,
              requiresCoordinates: requiresCoordinates,
            ),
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
            if (!persisted)
              bridgeField('可上课', _bykcEligibilityLabel(signEligibility)),
            if (!persisted)
              bridgeField('可下课', _bykcEligibilityLabel(signOutEligibility)),
            bridgeField(
              '上课开放时间',
              _timeWindow(
                item.signConfig?.signStartDate,
                item.signConfig?.signEndDate,
              ),
            ),
            bridgeField(
              '下课开放时间',
              _timeWindow(
                item.signConfig?.signOutStartDate,
                item.signConfig?.signOutEndDate,
              ),
            ),
            if (!persisted)
              bridgeField('位置要求', _locationRequirement(item.signConfig)),
            bridgeField('上课类型', item.courseSignType?.toString()),
          ]),
        );
      })
      .toList(growable: false);
  return bridgeCountResult(
    details.length,
    '门已选博雅课程',
    details: details,
    resolvedRoute: route,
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

ActionEligibility _toBykcActionEligibility(
  BridgeActionEligibility eligibility,
) => switch (eligibility) {
  BridgeActionEligibility.allowed => ActionEligibility.allowed,
  BridgeActionEligibility.denied => ActionEligibility.denied,
  BridgeActionEligibility.unknown => ActionEligibility.unknown,
};

String _bykcEligibilityLabel(ActionEligibility eligibility) =>
    switch (eligibility) {
      ActionEligibility.allowed => '是',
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

String? _locationRequirement(BridgeBykcSignConfig? config) {
  if (config == null) return '位置配置未知（需获取当前位置）';
  if (config.signPoints.isEmpty) return '需获取当前位置（未返回可用上课范围）';
  if (_requiresBykcCoordinates(config)) return '需获取当前位置（上课范围不完整）';
  return '指定位置（${config.signPoints.length} 处）';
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

BykcChosenPresentation _bykcChosenPresentation(
  BridgeBykcChosenCourse item, {
  BykcCoursePresentation? fullDetail,
  bool persisted = false,
  bool? hasSignPoints,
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
  category: switch (item.category) {
    BridgeBykcCourseCategory.boya => '博雅课程',
    BridgeBykcCourseCategory.unknown => '未知分类',
    null => null,
  },
  subCategory: switch (item.subCategory) {
    BridgeBykcCourseSubCategory.moral => '德育',
    BridgeBykcCourseSubCategory.aesthetic => '美育',
    BridgeBykcCourseSubCategory.labor => '劳动教育',
    BridgeBykcCourseSubCategory.safetyHealth => '安全健康',
    BridgeBykcCourseSubCategory.other => '其他方面',
    BridgeBykcCourseSubCategory.unknown => '未知类型',
    null => null,
  },
  checkin: item.checkin,
  pass: item.pass,
  score: item.score,
  signStartDate: item.signConfig?.signStartDate,
  signEndDate: item.signConfig?.signEndDate,
  signOutStartDate: item.signConfig?.signOutStartDate,
  signOutEndDate: item.signConfig?.signOutEndDate,
  hasSignPoints: persisted
      ? hasSignPoints
      : item.signConfig?.signPoints.isNotEmpty,
  signPointCount: persisted ? null : item.signConfig?.signPoints.length,
  courseSignType: item.courseSignType,
  fullDetail: fullDetail,
);

FeatureResult bridgeProjectBykcCatalog(
  BridgeBykcCourseCatalogPage data,
  ConnectionMode route, {
  required int requestedPage,
  required int requestedSize,
}) => bridgeProjectBykcCourses(
  BridgeBykcCoursePage(
    complete: data.complete,
    content: data.content.map((item) => item.course).toList(growable: false),
    totalElements: data.totalElements,
    totalPages: data.totalPages,
    size: data.size,
    number: data.number,
  ),
  route,
  requestedPage: requestedPage,
  requestedSize: requestedSize,
  catalog: {for (final item in data.content) item.course.id: item},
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
