part of 'job.dart';

extension BusinessSelection on BusinessJob {
  /// 指定对象时必须检查剩余页，不能把当前页唯一当成全局唯一。
  Future<List<BusinessChoice>> candidates(LoadChoices load) async {
    final result = <BusinessChoice>[];
    page = 1;
    do {
      more = false;
      final batch = await load();
      if (!await current()) throw const AiException(businessCancelled);
      result.addAll(
        batch.where(
          (c) =>
              (reference == null ||
                  libraryPath != null ||
                  c.key == reference!.key) &&
              criteria.matches(c.facts, delegated: allowChoice),
        ),
      );
      if (more) page++;
    } while (more);
    if (allowChoice && result.isNotEmpty && result.first.course != null) {
      result.sort(_compareCourses);
    }
    if (allowChoice &&
        result.isNotEmpty &&
        result.first.facts.containsKey(TargetField.seat)) {
      return rankSeats(
        result,
        (c) => {
          TargetField.seat: c.facts[TargetField.seat],
          TargetField.name: c.facts[TargetField.name],
        },
      );
    }
    return result;
  }

  /// 先按用户明确的偏好顺序，再按开课时间。没有时间偏好时优先更早能参加的课。
  int _compareCourses(BusinessChoice a, BusinessChoice b) {
    for (final term in preferred) {
      bool contains(BusinessChoice item) =>
          item.facts.values.whereType<String>().any((v) => v.contains(term));
      final left = contains(a), right = contains(b);
      if (left != right) return left ? -1 : 1;
    }
    final first = a.course!, second = b.course!;
    final order = first.start.compareTo(second.start);
    if (order != 0) return latest ? -order : order;
    return first.id.compareTo(second.id);
  }

  Future<String> choose(
    String operation,
    LoadChoices load, {
    String? consequence,
  }) async {
    String submissionLabel(BusinessChoice choice) =>
        consequence == null ? choice.label : '${choice.label}\n$consequence';
    final choices = await candidates(load);
    if (!await current()) return businessCancelled;
    if (choices.isEmpty) return '没有符合本次条件的「$operation」目标，请核对完整名称、编号和限制，未提交。';
    if (reference != null && libraryPath == null && choices.length != 1)
      return businessChanged;
    final unique = choices.length == 1 && !allowChoice;
    final selected = await pick(
      operation,
      choices,
      (c) => fullAccess ? submissionLabel(c) : c.label,
      submit: fullAccess,
    );
    if (choices.where((c) => c.label == selected.label).length != 1)
      return '无法区分同名目标，未提交。';
    if (selected.reason) onPhase?.call(AiPhase.interaction);
    final reason = selected.reason ? await ui.reason?.call() : null;
    if (selected.reason && (reason == null || reason.trim().isEmpty)) {
      return cancelInput();
    }
    if (!await current()) return businessCancelled;
    if (!fullAccess && !await confirm(operation, submissionLabel(selected)))
      return businessCancelled;
    if (!await current()) return businessCancelled;
    if (selected.locate) onPhase?.call(AiPhase.interaction);
    final location = selected.locate ? await ui.location?.call() : null;
    if (selected.locate && location == null) return '本次需要前台定位，未取得位置，未提交。';
    if (!await current()) return businessCancelled;
    if (reference != null && !await reference!.recheck(current))
      return businessChanged;
    final chosenPage = selected.course?.page;
    if (chosenPage != null) page = chosenPage;
    final fresh = chosenPage != null ? await load() : await candidates(load);
    if (unique && fresh.length != 1) return businessChanged;
    final matched = fresh.where((c) => c.key == selected.key);
    if (matched.length != 1 ||
        !(criteria.matches(matched.single.facts, delegated: allowChoice)) ||
        matched.single.label != selected.label ||
        matched.single.reason != selected.reason ||
        matched.single.locate != selected.locate)
      return businessChanged;
    return commit(
      () => matched.single.send(location, reason),
      verify: matched.single.verify,
    );
  }
}
