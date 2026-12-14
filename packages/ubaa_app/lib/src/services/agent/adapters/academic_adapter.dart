part of 'catalog_adapter.dart';

const _academicOps = {
  _Action.boyaSelect: (_Op.bykcSelect, '选修博雅课程'),
  _Action.boyaDrop: (_Op.bykcDeselect, '退出博雅课程'),
  _Action.boyaSignin: (_Op.bykcSignIn, '提交上课签到'),
  _Action.boyaSignout: (_Op.bykcSignOut, '提交下课签退'),
  _Action.submitEvaluation: (_Op.evaluation, '提交本门课程评教'),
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

extension AgentAcademicAdapter on AgentCatalogAdapter {
  Future<AgentActionForm> _academic(
    BridgeCatalogRequest request,
    _Valid valid,
  ) async {
    final (operation, label) = _academicOps[request.action] ?? _changed();
    final key = request.target ?? _changed();
    final target = _targets[key] ?? _changed();
    final identity = target.operations[operation] ?? _changed();
    final route = switch (identity) {
      (_, final ConnectionMode route, _) ||
      (_, final ConnectionMode route) => route,
      _ => _changed(),
    };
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
      _evaluationIds[key] = course;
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
      return _checkCourse(request.action!, key, route.name, job);
    });
  }

  Future<AgentActionForm> _scan(
    BridgeCatalogRequest request,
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
        return _check(
          BridgeCatalogRequest(
            action: request.action,
            target: key,
            route: data.resolvedRoute!.name,
          ),
          valid,
        );
      },
    );
  }

  Future<_State> _check(BridgeCatalogRequest request, _Valid valid) async {
    final job = _job(valid);
    if (request.action == _Action.exerciseCheckin) {
      return _checkExercise(request, job);
    }
    if (request.action == _Action.classroomQrSignin) {
      final data = await job.read(CoreSlotId.signinToday);
      final today = homeDateKey(homeCampusTime(store.currentTimestamp()));
      for (final row in data.details) {
        if (row.presentation case SigninPresentation course
            when request.route == data.resolvedRoute?.name &&
                request.target ==
                    'signin:$today:${course.courseId}:${course.classBeginTime}' &&
                [SigninPhase.completed, SigninPhase.completedOpen].contains(
                  signinPhase(course, homeCampusTime(store.currentTimestamp())),
                )) {
          return _State.verified;
        }
      }
    }
    if (request.destination != null) {
      return _checkMove(request);
    }
    if (request.action == _Action.printCancel ||
        request.action == _Action.deleteScan ||
        request.action == _Action.cancelShare) {
      return _checkRemoval(request);
    }
    return _checkCourse(request.action!, request.target!, request.route!, job);
  }

  Future<_State> _checkCourse(
    _Action action,
    String key,
    String route,
    BusinessJob job,
  ) async {
    final target = _targets[key];
    if (target == null) return _State.unknown;
    if (action == _Action.submitEvaluation) {
      final data = await job.read(CoreSlotId.evaluation);
      if (data.resolvedRoute?.name != route) return _State.unknown;
      final rows = data.details.where((row) {
        final item = row.presentation;
        return row.title == target.row.title &&
            item is EvaluationCoursePresentation &&
            item.courseId == _evaluationIds[key];
      });
      if (rows.singleOrNull?.presentation case EvaluationCoursePresentation(
        isEvaluated: true,
      )) {
        return _State.verified;
      }
    }
    if (target.operations[_academicOps[action]?.$1] case (
      final int id,
      _,
      final record,
    )) {
      final data = await job.read(CoreSlotId.bykcChosen);
      if (data.resolvedRoute?.name != route) return _State.unknown;
      final rows = data.details
          .map((row) => row.presentation)
          .whereType<BykcChosenPresentation>()
          .where((row) => row.courseId == id);
      final chosen = rows.singleOrNull;
      if (chosen != null && chosen.recordId == record) {
        if (action == _Action.boyaSignin &&
            const {1, 5, 6, 9, 10, 11}.contains(chosen.checkin)) {
          return _State.verified;
        }
        if (action == _Action.boyaSignout &&
            const {1, 7, 8, 9, 10, 11}.contains(chosen.checkin)) {
          return _State.verified;
        }
      }
      if (action == _Action.boyaSelect && rows.length == 1 ||
          action == _Action.boyaDrop &&
              rows.isEmpty &&
              data.completeBusinessList) {
        return _State.verified;
      }
    }
    return _State.unknown;
  }
}
