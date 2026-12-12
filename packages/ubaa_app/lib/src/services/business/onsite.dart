part of '../assistant_business.dart';

extension on BusinessJob {
  bool _sportTarget(FeatureDetail row) {
    final item = row.presentation;
    return item is YgdkItemPresentation &&
        row.action<YgdkSubmitAction>()?.itemId == item.itemId &&
        (criteria.matches({
          TargetField.name: item.name,
          TargetField.number: item.itemId.toString(),
        }));
  }

  Future<String> sport() async {
    final form = ui.sport;
    if (form == null) return '当前设备无法选择打卡照片，未提交。';
    final data = await read(CoreSlotId.ygdk);
    final eligible = data.details
        .where(
          (row) =>
              row.action<YgdkSubmitAction>()?.hasCanonicalTarget == true &&
              _sportTarget(row),
        )
        .toList();
    if (eligible.isEmpty) return '暂无允许打卡的项目，未提交。';
    if (!await current()) return businessCancelled;
    onPhase?.call(AiPhase.interaction);
    final input = await form(eligible);
    if (input == null) return cancelInput();
    if (!await current()) return businessCancelled;
    final selected = eligible.where(
      (row) => identical(row.action<YgdkSubmitAction>(), input.action),
    );
    if (selected.length != 1 ||
        !inTime(
          day: homeDateKey(homeCampusTime(clock.now())),
          start: input.startTime,
          end: input.endTime,
        ))
      return businessChanged;
    final row = selected.single;
    final fresh = await read(CoreSlotId.ygdk);
    final same = fresh.details.where((r) {
      final a = r.action<YgdkSubmitAction>();
      return a != null &&
          a.hasCanonicalTarget &&
          a.classifyId == input.action.classifyId &&
          a.itemId == input.action.itemId &&
          _sportTarget(r) &&
          r.title == row.title;
    });
    if (same.length != 1 || fresh.resolvedRoute != data.resolvedRoute)
      return businessChanged;
    return commit(
      () => submit(() => writes.ygdkSubmit(input)),
      verify: () =>
          records(YgdkRecordsKey(classifyId: input.action.classifyId)),
    );
  }

  Future<String> signin() async {
    final scan = ui.scan;
    if (scan == null) return '当前设备不能扫码签到，未提交。';
    final data = await read(CoreSlotId.signinToday);
    final now = homeCampusTime(clock.now());
    final date = homeDateKey(now);
    bool eligible(FeatureDetail row) {
      final p = row.presentation;
      return p is SigninPresentation &&
          p.courseId.isNotEmpty &&
          (reference == null ||
              reference!.key ==
                  (p.courseId, p.actionTarget, data.resolvedRoute)) &&
          (criteria.matches({
            TargetField.name: row.title,
            TargetField.number: p.courseId,
          })) &&
          inTime(day: date, start: p.classBeginTime, end: p.classEndTime) &&
          signinPhase(p, homeCampusTime(clock.now())) == SigninPhase.open;
    }

    final target = await pick(
      '扫码签到',
      data.details.where(eligible).toList(),
      _signinLabel,
    );
    final course = target.presentation! as SigninPresentation;
    if (!fullAccess && !await confirm('扫码签到', _signinLabel(target)))
      return businessCancelled;
    if (!await current()) return businessCancelled;
    Future<bool> recheck() async {
      final fresh = await read(CoreSlotId.signinToday);
      final matches = fresh.details.where(
        (r) =>
            r.presentation is SigninPresentation &&
            (r.presentation! as SigninPresentation).courseId == course.courseId,
      );
      return await current() &&
          fresh.resolvedRoute == data.resolvedRoute &&
          homeDateKey(homeCampusTime(clock.now())) == date &&
          matches.length == 1 &&
          eligible(matches.single) &&
          _signinLabel(matches.single) == _signinLabel(target) &&
          (matches.single.presentation! as SigninPresentation).actionTarget ==
              course.actionTarget;
    }

    return commit(() async {
      onPhase?.call(AiPhase.interaction);
      final result = await scan(course.actionTarget!.trim(), recheck);
      return result == null ? '已取消或课程状态变化，未提交。' : receipt(Future.value(result));
    });
  }
}

String _signinLabel(FeatureDetail row) {
  final p = row.presentation! as SigninPresentation;
  return businessLabel([
    row.title,
    row.subtitle,
    p.classBeginTime,
    p.classEndTime,
  ]);
}
