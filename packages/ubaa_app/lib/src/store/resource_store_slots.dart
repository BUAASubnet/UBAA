import 'package:ubaa_domain/ubaa_domain.dart';

import 'resource_keys.dart';
import 'resource_slot.dart';

/// 资源仓库的常驻槽位及其强类型访问入口。
mixin CoreResourceSlots {
  ResourceSlot<dynamic> coreSlot(CoreSlotId id);

  // 常驻核心槽位强类型访问器
  ResourceSlot<FeatureResult> get scheduleToday =>
      _core<FeatureResult>(CoreSlotId.scheduleToday);
  ResourceSlot<FeatureResult> get scheduleWeek =>
      _core<FeatureResult>(CoreSlotId.scheduleWeek);
  ResourceSlot<FeatureResult> get scheduleWeeks =>
      _core<FeatureResult>(CoreSlotId.scheduleWeeks);
  ResourceSlot<FeatureResult> get scheduleTerms =>
      _core<FeatureResult>(CoreSlotId.scheduleTerms);
  ResourceSlot<List<HomeTodo>> get homeTodos =>
      _core<List<HomeTodo>>(CoreSlotId.homeTodos);
  ResourceSlot<FeatureResult> get spocAssignments =>
      _core<FeatureResult>(CoreSlotId.spocAssignments);
  ResourceSlot<FeatureResult> get judgeSummaries =>
      _core<FeatureResult>(CoreSlotId.judgeSummaries);
  ResourceSlot<CourseHubSnapshot> get courseHub =>
      _core<CourseHubSnapshot>(CoreSlotId.courseHub);
  ResourceSlot<UserSummary> get campusProfile =>
      _core<UserSummary>(CoreSlotId.campusProfile);
  ResourceSlot<CampusMetrics> get campusMetrics =>
      _core<CampusMetrics>(CoreSlotId.campusMetrics);
  ResourceSlot<FeatureResult> get evaluation =>
      _core<FeatureResult>(CoreSlotId.evaluation);
  ResourceSlot<FeatureResult> get ygdk => _core<FeatureResult>(CoreSlotId.ygdk);
  ResourceSlot<FeatureResult> get bykcChosen =>
      _core<FeatureResult>(CoreSlotId.bykcChosen);
  ResourceSlot<FeatureResult> get cgyyOrders =>
      _core<FeatureResult>(CoreSlotId.cgyyOrders);
  ResourceSlot<FeatureResult> get signinToday =>
      _core<FeatureResult>(CoreSlotId.signinToday);
  ResourceSlot<FeatureResult> get exams =>
      _core<FeatureResult>(CoreSlotId.exams);
  ResourceSlot<FeatureResult> get grades =>
      _core<FeatureResult>(CoreSlotId.grades);
  ResourceSlot<List<SpocCourse>> get spocCourses =>
      _core<List<SpocCourse>>(CoreSlotId.spocCourses);
  ResourceSlot<FeatureResult> get examTerms =>
      _core<FeatureResult>(CoreSlotId.examTerms);
  ResourceSlot<PortalIdentity> get portalIdentity =>
      _core<PortalIdentity>(CoreSlotId.portalIdentity);
  ResourceSlot<NetworkUsage> get networkUsage =>
      _core<NetworkUsage>(CoreSlotId.networkUsage);
  ResourceSlot<List<CourseHubWeek>> get importedSchedule =>
      _core<List<CourseHubWeek>>(CoreSlotId.importedSchedule);

  ResourceSlot<T> _core<T>(CoreSlotId id) => coreSlot(id) as ResourceSlot<T>;
}

Future<void> loadTypedResource(
  ResourceSlot<dynamic> slot,
  Future<void> Function<T>() load,
) async {
  if (slot is ResourceSlot<FeatureResult>) {
    await load<FeatureResult>();
  } else if (slot is ResourceSlot<UserSummary>) {
    await load<UserSummary>();
  } else if (slot is ResourceSlot<PortalIdentity>) {
    await load<PortalIdentity>();
  } else if (slot is ResourceSlot<CampusMetrics>) {
    await load<CampusMetrics>();
  } else if (slot is ResourceSlot<NetworkUsage>) {
    await load<NetworkUsage>();
  } else if (slot is ResourceSlot<List<SpocCourse>>) {
    await load<List<SpocCourse>>();
  } else if (slot is ResourceSlot<List<CourseHubWeek>>) {
    await load<List<CourseHubWeek>>();
  } else if (slot is ResourceSlot<BhpanPage>) {
    await load<BhpanPage>();
  } else if (slot is ResourceSlot<List<LibraryLoan>>) {
    await load<List<LibraryLoan>>();
  }
}
