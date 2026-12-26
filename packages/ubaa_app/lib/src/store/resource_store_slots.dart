import 'package:ubaa_app/domain.dart';

import 'resource_keys.dart';
import 'resource_slot.dart';

/// 资源仓库的常驻槽位及其强类型访问入口。
mixin CoreResourceSlots {
  ResourceSlot<dynamic> coreSlot(CoreSlotId id);

  // 常驻核心槽位强类型访问器
  ResourceSlot<ReadResult<BridgeTodaySchedule>> get scheduleToday =>
      _core<ReadResult<BridgeTodaySchedule>>(CoreSlotId.scheduleToday);
  ResourceSlot<ReadResult<WeeklySchedule>> get scheduleWeek =>
      _core<ReadResult<WeeklySchedule>>(CoreSlotId.scheduleWeek);
  ResourceSlot<ReadResult<List<Week>>> get scheduleWeeks =>
      _core<ReadResult<List<Week>>>(CoreSlotId.scheduleWeeks);
  ResourceSlot<ReadResult<List<Term>>> get scheduleTerms =>
      _core<ReadResult<List<Term>>>(CoreSlotId.scheduleTerms);
  ResourceSlot<List<HomeTodo>> get homeTodos =>
      _core<List<HomeTodo>>(CoreSlotId.homeTodos);
  ResourceSlot<ReadResult<SpocAssignments>> get spocAssignments =>
      _core<ReadResult<SpocAssignments>>(CoreSlotId.spocAssignments);
  ResourceSlot<ReadResult<List<JudgeAssignmentSummary>>> get judgeSummaries =>
      _core<ReadResult<List<JudgeAssignmentSummary>>>(
        CoreSlotId.judgeSummaries,
      );
  ResourceSlot<CourseHubSnapshot> get courseHub =>
      _core<CourseHubSnapshot>(CoreSlotId.courseHub);
  ResourceSlot<UserSummary> get campusProfile =>
      _core<UserSummary>(CoreSlotId.campusProfile);
  ResourceSlot<CampusMetrics> get campusMetrics =>
      _core<CampusMetrics>(CoreSlotId.campusMetrics);
  ResourceSlot<ReadResult<EvaluationCoursesResponse>> get evaluation =>
      _core<ReadResult<EvaluationCoursesResponse>>(CoreSlotId.evaluation);
  ResourceSlot<ReadResult<YgdkOverview>> get ygdk =>
      _core<ReadResult<YgdkOverview>>(CoreSlotId.ygdk);
  ResourceSlot<ReadResult<List<BykcChosenCourse>>> get bykcChosen =>
      _core<ReadResult<List<BykcChosenCourse>>>(CoreSlotId.bykcChosen);
  ResourceSlot<ReadResult<CgyyOrdersPage>> get cgyyOrders =>
      _core<ReadResult<CgyyOrdersPage>>(CoreSlotId.cgyyOrders);
  ResourceSlot<ReadResult<List<SigninClass>>> get signinToday =>
      _core<ReadResult<List<SigninClass>>>(CoreSlotId.signinToday);
  ResourceSlot<ReadResult<ExamArrangement>> get exams =>
      _core<ReadResult<ExamArrangement>>(CoreSlotId.exams);
  ResourceSlot<ReadResult<GradeData>> get grades =>
      _core<ReadResult<GradeData>>(CoreSlotId.grades);
  ResourceSlot<List<SpocCourse>> get spocCourses =>
      _core<List<SpocCourse>>(CoreSlotId.spocCourses);
  ResourceSlot<ReadResult<List<Term>>> get examTerms =>
      _core<ReadResult<List<Term>>>(CoreSlotId.examTerms);
  ResourceSlot<PortalProfile> get portalIdentity =>
      _core<PortalProfile>(CoreSlotId.portalIdentity);
  ResourceSlot<NetworkUsage> get networkUsage =>
      _core<NetworkUsage>(CoreSlotId.networkUsage);
  ResourceSlot<List<BridgeCourseHubWeek>> get importedSchedule =>
      _core<List<BridgeCourseHubWeek>>(CoreSlotId.importedSchedule);

  ResourceSlot<T> _core<T>(CoreSlotId id) => coreSlot(id) as ResourceSlot<T>;
}
