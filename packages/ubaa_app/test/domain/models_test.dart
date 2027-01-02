import 'package:test/test.dart';
import 'package:ubaa_app/domain.dart';

void main() {
  test('教室节次令牌保留非空顺序且不可变', () {
    const room = ClassroomInfo(
      id: 'R',
      floorId: 'F',
      name: '三层',
      availableSections: '3, 13,, x',
    );
    expect(room.sectionTokens, ['3', '13', 'x']);
    expect(() => room.sectionTokens.clear(), throwsUnsupportedError);
  });

  test('服务端分页元数据按 1-based 页码计算总页数', () {
    const pagination = PageInfo(page: 2, size: 20, total: 41);
    expect(pagination.effectiveTotalPages, 3);
    const explicit = PageInfo(
      page: 1,
      size: 20,
      total: 41,
      totalPages: 5,
      hasMore: true,
    );
    expect(explicit.effectiveTotalPages, 5);
    expect(explicit.hasMore, isTrue);
  });

  test('博雅上课和下课保留时间资格，仅允许有效课程和完整签到点办理', () {
    for (final kind in BykcSignKind.values) {
      BykcSignAction action({
        int id = 42,
        ActionEligibility eligibility = ActionEligibility.allowed,
        bool needsCoordinates = false,
      }) => BykcSignAction(
        courseId: id,
        kind: kind,
        eligibility: eligibility,
        requiresCoordinates: needsCoordinates,
      );

      final missing = action(needsCoordinates: true);
      expect(missing.eligibility, ActionEligibility.allowed);
      expect(missing.canSubmit, isFalse);
      expect(action().canSubmit, isTrue);
      expect(action(id: 0).canSubmit, isFalse);
      expect(action(id: -1).canSubmit, isFalse);
      expect(action(eligibility: ActionEligibility.denied).canSubmit, isFalse);
      expect(action(eligibility: ActionEligibility.unknown).canSubmit, isFalse);
    }
  });

  test('场馆取消 action 只保留 Core 核对的 typed 目标与三态资格', () {
    const action = CgyyCancelAction(
      orderId: 17,
      state: CgyyOrderState.pending,
      targetOrderId: 17,
      eligibility: ActionEligibility.allowed,
    );
    const denied = CgyyCancelAction(
      orderId: 17,
      state: CgyyOrderState.cancelled,
      targetOrderId: null,
      eligibility: ActionEligibility.denied,
    );
    const cancelled = CgyyCancelAction(
      orderId: 17,
      state: CgyyOrderState.cancelled,
      targetOrderId: null,
      cancelledTargetOrderId: 17,
      eligibility: ActionEligibility.denied,
    );

    expect(action.operation, WriteOperation.cgyyCancelOrder);
    expect(action.hasCanonicalTarget, isTrue);
    expect(denied.hasCanonicalTarget, isFalse);
    expect(cancelled.confirmsCancellationOf(17), isTrue);
    expect(cancelled.confirmsCancellationOf(18), isFalse);
    expect(denied.confirmsCancellationOf(17), isFalse);
    expect(
      const CgyyCancelAction(
        orderId: 17,
        state: CgyyOrderState.pending,
        targetOrderId: 18,
        eligibility: ActionEligibility.allowed,
      ).hasCanonicalTarget,
      isFalse,
    );
    expect(
      const CgyyCancelAction(
        orderId: 0,
        state: CgyyOrderState.pending,
        targetOrderId: 0,
        eligibility: ActionEligibility.allowed,
      ).hasCanonicalTarget,
      isFalse,
    );
  });

  test('阳光打卡 action 只有在资格允许且分类与项目目标完整时可用', () {
    const allowed = YgdkSubmitAction(
      classifyId: 31,
      itemId: 7,
      eligibility: ActionEligibility.allowed,
    );
    const unknown = YgdkSubmitAction(
      classifyId: 31,
      itemId: 7,
      eligibility: ActionEligibility.unknown,
    );
    const incomplete = YgdkSubmitAction(
      classifyId: 0,
      itemId: 7,
      eligibility: ActionEligibility.allowed,
    );

    expect(allowed.operation, WriteOperation.ygdkSubmit);
    expect(allowed.hasCanonicalTarget, isTrue);
    expect(unknown.hasCanonicalTarget, isFalse);
    expect(incomplete.hasCanonicalTarget, isFalse);
  });

  test('评教 action 只允许 Core 给出的完整 typed 目标且 selection key 覆盖教师', () {
    const target = EvaluationSubmitTarget(
      rwid: 'task|safe',
      wjid: 'questionnaire:safe',
      kcdm: 'course-safe',
      bpdm: 'teacher-safe',
    );
    const sameTarget = EvaluationSubmitTarget(
      rwid: 'task|safe',
      wjid: 'questionnaire:safe',
      kcdm: 'course-safe',
      bpdm: 'teacher-safe',
    );
    const otherTeacher = EvaluationSubmitTarget(
      rwid: 'task|safe',
      wjid: 'questionnaire:safe',
      kcdm: 'course-safe',
      bpdm: 'teacher-other',
    );
    const shiftedSeparator = EvaluationSubmitTarget(
      rwid: 'task',
      wjid: 'safe|questionnaire:safe',
      kcdm: 'course-safe',
      bpdm: 'teacher-safe',
    );
    const emptyTeacher = EvaluationSubmitTarget(
      rwid: 'task|safe',
      wjid: 'questionnaire:safe',
      kcdm: 'course-safe',
      bpdm: '',
    );
    const missingTeacher = EvaluationSubmitTarget(
      rwid: 'task|safe',
      wjid: 'questionnaire:safe',
      kcdm: 'course-safe',
    );

    expect(target.selectionKey, sameTarget.selectionKey);
    expect(target.selectionKey, isNot(otherTeacher.selectionKey));
    expect(target.selectionKey, isNot(shiftedSeparator.selectionKey));
    expect(emptyTeacher.selectionKey, missingTeacher.selectionKey);
    expect(target.hasRequiredIdentity, isTrue);
    expect(
      const EvaluationSubmitTarget(
        rwid: ' ',
        wjid: 'questionnaire-safe',
        kcdm: 'course-safe',
      ).hasRequiredIdentity,
      isFalse,
    );

    const allowed = EvaluationSubmitAction(
      eligibility: ActionEligibility.allowed,
      target: target,
    );
    const denied = EvaluationSubmitAction(
      eligibility: ActionEligibility.denied,
      target: target,
    );
    const unknown = EvaluationSubmitAction(
      eligibility: ActionEligibility.unknown,
      target: target,
    );
    const missing = EvaluationSubmitAction(
      eligibility: ActionEligibility.allowed,
      target: null,
    );

    expect(allowed.operation, WriteOperation.evaluationSubmitCourses);
    expect(allowed.hasCanonicalTarget, isTrue);
    expect(denied.hasCanonicalTarget, isFalse);
    expect(unknown.hasCanonicalTarget, isFalse);
    expect(missing.hasCanonicalTarget, isFalse);
  });

  test('博雅课程保留选课资格，写入被禁用时不授予资格', () {
    const course = BykcCourse(
      id: 42,
      courseName: '课程',
      status: BykcCourseStatus.available,
      selectEligibility: ActionEligibility.denied,
      deselectEligibility: ActionEligibility.unknown,
    );
    final action = course.selectAction(writesEnabled: true);
    expect(action.courseId, 42);
    expect(action.eligibility, ActionEligibility.denied);
    expect(
      course.selectAction(writesEnabled: false).eligibility,
      ActionEligibility.unknown,
    );
  });
}
