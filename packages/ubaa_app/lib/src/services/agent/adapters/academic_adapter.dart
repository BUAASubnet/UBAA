part of 'domain_host.dart';

const _academicOps = {
  BridgeAcademicAction.boyaSelect: (_Op.bykcSelect, '选修博雅课程'),
  BridgeAcademicAction.boyaDrop: (_Op.bykcDeselect, '退出博雅课程'),
  BridgeAcademicAction.boyaSignin: (_Op.bykcSignIn, '提交上课签到'),
  BridgeAcademicAction.boyaSignout: (_Op.bykcSignOut, '提交下课签退'),
  BridgeAcademicAction.submitEvaluation: (_Op.evaluation, '提交本门课程评教'),
};

_State _status(AiPhase phase) => switch (phase) {
  AiPhase.applied => _State.verified,
  AiPhase.failed || AiPhase.skipped || AiPhase.cancelled => _State.rejected,
  AiPhase.started ||
  AiPhase.completed ||
  AiPhase.confirmation ||
  AiPhase.interaction ||
  AiPhase.suggestion ||
  AiPhase.declined ||
  AiPhase.authorized ||
  AiPhase.submitting ||
  AiPhase.partial ||
  AiPhase.unknown ||
  AiPhase.saved ||
  AiPhase.forgotten ||
  AiPhase.recalled ||
  AiPhase.handoff => _State.unknown,
};

extension AgentAcademicAdapter on AgentDomainHost {
  Future<AgentActionForm> _academic(
    BridgeAcademicRequest request,
    _Valid valid,
  ) async {
    final (operation, label) = _academicOps[request.action] ?? _changed();
    final target = request.target ?? _changed();
    final key = target.key;
    final route = ConnectionMode.values.byName(target.route);
    final Object identity = operation == _Op.evaluation
        ? (target.selection ?? _changed(), route)
        : (int.parse(target.courseId), route, target.recordId);
    final job = _job(valid);
    Future<BusinessChoice> find() async {
      job.page = 1;
      do {
        final rows = operation == _Op.evaluation
            ? await job.evaluation()
            : await job.courses(operation);
        final matches = rows.where((row) => row.key == identity);
        if (matches.isNotEmpty) return matches.singleOrNull ?? _changed();
        job.page++;
      } while (operation == _Op.bykcSelect && job.more);
      _changed();
    }

    final choice = await find();
    if (operation == _Op.evaluation) {
      final course = choice.facts[AiBusinessField.number];
      if (course == null || course.isEmpty) _changed();
      if (course != target.courseId) _changed();
    }
    return AgentActionForm(key, route.name, choice.label, label, () async {
      final fresh = await find();
      if (fresh.label != choice.label ||
          fresh.facts[AiBusinessField.number] !=
              choice.facts[AiBusinessField.number] ||
          !await valid()) {
        return _State.rejected;
      }
      await job.commit(() => fresh.send(null), verify: fresh.verify);
      if (job.outcome != AiPhase.applied) return _status(job.outcome);
      return _checkCourse(request.action!, target, job);
    });
  }

  Future<AgentActionForm> _scan(
    BridgeAcademicRequest request,
    _Valid valid,
  ) async {
    final scan = ui.scan ?? _changed();
    final job = _job(valid);
    final data = await job.read(CoreSlotId.signinToday);
    DateTime now() => homeCampusTime(store.currentTimestamp());
    final today = homeDateKey(now());
    bool eligible(FeatureDetail row) {
      final course = row.presentation;
      return course is SigninPresentation &&
          course.courseId.isNotEmpty &&
          course.actionTarget?.trim().isNotEmpty == true &&
          signinPhase(course, now()) == SigninPhase.open;
    }

    final options = data.details.where(eligible).toList();
    String title(FeatureDetail row) {
      final course = row.presentation! as SigninPresentation;
      return '${row.title} · ${course.classBeginTime} 至 ${course.classEndTime}';
    }

    final selected = await job.pick('扫码签到', options, title);
    final course = selected.presentation! as SigninPresentation;
    final key = 'signin:$today:${course.courseId}:${course.classBeginTime}';
    Future<bool> recheck() async {
      final fresh = await job.read(CoreSlotId.signinToday);
      return fresh.resolvedRoute == data.resolvedRoute &&
          today == homeDateKey(now()) &&
          fresh.details.where(eligible).where((row) {
                final item = row.presentation! as SigninPresentation;
                return item.courseId == course.courseId &&
                    item.actionTarget == course.actionTarget &&
                    title(row) == title(selected);
              }).length ==
              1 &&
          await valid();
    }

    final baseline = BridgeAcademicRequest(
      action: request.action,
      target: BridgeAcademicTarget(
        key: key,
        route: data.resolvedRoute!.name,
        title: selected.title,
        courseId: course.courseId,
      ),
    );
    return AgentActionForm(
      key,
      data.resolvedRoute!.name,
      title(selected),
      '使用相机扫描课堂二维码并提交签到',
      () async {
        if (!await recheck()) return _State.rejected;
        final result = await scan(course.actionTarget!.trim(), recheck);
        if (result == null) return _State.rejected;
        await job.receipt(Future.value(result));
        if (job.outcome != AiPhase.applied) return _status(job.outcome);
        return _check(baseline, valid);
      },
    )..signin = baseline;
  }

  Future<_State> _check(BridgeAcademicRequest request, _Valid valid) async {
    final job = _job(valid);
    if (request.action == BridgeAcademicAction.classroomQrSignin) {
      final data = await job.read(CoreSlotId.signinToday);
      final today = homeDateKey(homeCampusTime(store.currentTimestamp()));
      for (final row in data.details) {
        if (row.presentation case SigninPresentation course
            when request.target!.route == data.resolvedRoute?.name &&
                request.target!.key ==
                    'signin:$today:${course.courseId}:${course.classBeginTime}' &&
                [SigninPhase.completed, SigninPhase.completedOpen].contains(
                  signinPhase(course, homeCampusTime(store.currentTimestamp())),
                )) {
          return _State.verified;
        }
      }
      return _State.unknown;
    }
    return _checkCourse(request.action!, request.target!, job);
  }

  Future<_State> _checkCourse(
    BridgeAcademicAction action,
    BridgeAcademicTarget target,
    BusinessJob job,
  ) async {
    final route = target.route;
    if (action == BridgeAcademicAction.submitEvaluation) {
      final data = await job.read(CoreSlotId.evaluation);
      if (data.resolvedRoute?.name != route) return _State.unknown;
      final rows = data.details.where((row) {
        final item = row.presentation;
        return row.title == target.title &&
            item is EvaluationCoursePresentation &&
            item.courseId == target.courseId;
      });
      if (rows.singleOrNull?.presentation case EvaluationCoursePresentation(
        isEvaluated: true,
      )) {
        return _State.verified;
      }
    }
    if (action != BridgeAcademicAction.submitEvaluation) {
      final id = int.parse(target.courseId);
      final record = target.recordId;
      final data = await job.read(CoreSlotId.bykcChosen);
      if (data.resolvedRoute?.name != route) return _State.unknown;
      final rows = data.details
          .map((row) => row.presentation)
          .whereType<BykcChosenPresentation>()
          .where((row) => row.courseId == id);
      final chosen = rows.singleOrNull;
      if (chosen != null && chosen.recordId == record) {
        if (action == BridgeAcademicAction.boyaSignin &&
            const {1, 5, 6, 9, 10, 11}.contains(chosen.checkin)) {
          return _State.verified;
        }
        if (action == BridgeAcademicAction.boyaSignout &&
            const {1, 7, 8, 9, 10, 11}.contains(chosen.checkin)) {
          return _State.verified;
        }
      }
      if (action == BridgeAcademicAction.boyaSelect && rows.length == 1 ||
          action == BridgeAcademicAction.boyaDrop &&
              rows.isEmpty &&
              data.completeBusinessList) {
        return _State.verified;
      }
    }
    return _State.unknown;
  }
}
