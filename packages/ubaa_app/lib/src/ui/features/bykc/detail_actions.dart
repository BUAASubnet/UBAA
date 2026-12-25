part of 'detail_list.dart';

extension BykcDetailActions on _BykcDetailListState {
  String _bykcWriteLabel(WriteOperation operation, int courseId) {
    final label = operation == WriteOperation.bykcSelectCourse ? '选课' : '退选';
    return widget.pendingCourseId == courseId ? '$label中…' : label;
  }

  Widget _bykcWriteIcon(WriteOperation operation, int courseId) =>
      widget.pendingCourseId == courseId
      ? const LoadingGlyph(dimension: 18)
      : Icon(
          operation == WriteOperation.bykcSelectCourse
              ? Icons.add_circle_outline
              : Icons.remove_circle_outline,
        );

  Widget? _bykcListAction(
    FeatureDetail detail,
    int courseId, {
    required bool selected,
    bool full = false,
  }) {
    if (widget.onWrite == null) return null;
    final select = detail.action<BykcSelectAction>();
    final deselect = detail.action<BykcDeselectAction>();
    final operation = selected
        ? WriteOperation.bykcDeselectCourse
        : WriteOperation.bykcSelectCourse;
    final target = selected ? deselect?.courseId : select?.courseId;
    final eligibility = selected ? deselect?.eligibility : select?.eligibility;
    // 缓存只有展示信息，预留相同的禁用按钮；回调必须由在线动作授权。
    final allowed =
        widget.writesEnabled &&
        courseId > 0 &&
        target == courseId &&
        eligibility == ActionEligibility.allowed &&
        (selected || !full);
    // 已满时直接说明原因，不只留一个灰掉的“选课”。
    if (!selected && full && widget.pendingCourseId != courseId) {
      return OutlinedButton.icon(
        onPressed: null,
        icon: const Icon(Icons.block),
        label: const Text('已满'),
      );
    }
    final onPressed = allowed
        ? () => widget.onWrite!(operation, target!)
        : null;
    // 可选的课用浅色实底按钮，与“已满”、不可选的灰色描边按钮一眼可分；退选保持描边。
    return selected
        ? OutlinedButton.icon(
            onPressed: onPressed,
            icon: _bykcWriteIcon(operation, courseId),
            label: Text(_bykcWriteLabel(operation, courseId)),
          )
        : FilledButton.tonalIcon(
            onPressed: onPressed,
            icon: _bykcWriteIcon(operation, courseId),
            label: Text(_bykcWriteLabel(operation, courseId)),
          );
  }

  /// 已选卡片：处在签到或签退时间内时直接给出对应按钮，否则保留退选。
  Widget? _bykcChosenCardAction(FeatureDetail detail, int courseId) {
    // 开放资格决定显示哪个按钮，签到点是否完整只影响能否点击。
    final signs = _bykcSignActions(detail).where(
      (action) =>
          courseId > 0 &&
          action.courseId == courseId &&
          action.eligibility == ActionEligibility.allowed,
    );
    if (signs.isEmpty) return _bykcListAction(detail, courseId, selected: true);
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final action in signs) _bykcSignButton(action, compact: true),
      ],
    );
  }

  Widget _bykcSignButton(BykcSignAction action, {bool compact = false}) {
    final sign = widget.onSign;
    final enabled = widget.writesEnabled && action.canSubmit && sign != null;
    final onPressed = enabled ? () => sign(action) : null;
    final entering = action.kind == BykcSignKind.signIn;
    final icon = Icon(entering ? Icons.login : Icons.logout);
    final label = entering ? '上课' : '下课';
    if (!compact) {
      return OutlinedButton.icon(
        onPressed: onPressed,
        icon: icon,
        label: Text('博雅$label'),
      );
    }
    final button = FilledButton.tonalIcon(
      onPressed: onPressed,
      icon: icon,
      label: Text(label),
    );
    // 禁用按钮不参与手势竞争，需在按钮范围内拦住外层卡片的详情导航。
    if (!enabled) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: () {},
        child: button,
      );
    }
    return button;
  }

  List<Widget> _bykcCourseWriteFields(
    BuildContext context,
    int? courseId,
    BykcSelectAction? bykcSelectAction,
    BykcDeselectAction? bykcDeselectAction,
    bool canBykcSelect,
    bool canBykcDeselect,
  ) => <Widget>[
    if (widget.onWrite != null &&
        (bykcSelectAction != null ||
            bykcDeselectAction != null ||
            courseId != null)) ...<Widget>[
      const SizedBox(height: 12),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: <Widget>[
          OutlinedButton.icon(
            onPressed: !widget.writesEnabled
                ? null
                : canBykcSelect
                ? () => widget.onWrite!(
                    WriteOperation.bykcSelectCourse,
                    bykcSelectAction!.courseId,
                  )
                : null,
            icon: _bykcWriteIcon(
              WriteOperation.bykcSelectCourse,
              bykcSelectAction?.courseId ?? 0,
            ),
            label: Text(
              _bykcWriteLabel(
                WriteOperation.bykcSelectCourse,
                bykcSelectAction?.courseId ?? 0,
              ),
            ),
          ),
          if (bykcDeselectAction != null || courseId != null)
            OutlinedButton.icon(
              onPressed: !widget.writesEnabled
                  ? null
                  : canBykcDeselect
                  ? () => widget.onWrite!(
                      bykcDeselectAction!.operation,
                      bykcDeselectAction.courseId,
                    )
                  : null,
              icon: _bykcWriteIcon(
                WriteOperation.bykcDeselectCourse,
                bykcDeselectAction?.courseId ?? 0,
              ),
              label: Text(
                _bykcWriteLabel(
                  WriteOperation.bykcDeselectCourse,
                  bykcDeselectAction?.courseId ?? 0,
                ),
              ),
            ),
        ],
      ),
      if (!canBykcSelect || !canBykcDeselect)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            '部分操作当前不可用',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
    ],
  ];

  List<Widget> _bykcSignWriteFields(
    BuildContext context,
    FeatureDetail detail,
  ) {
    final actions = _bykcSignActions(detail);
    if (actions.isEmpty) return const [];
    return [
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [for (final action in actions) _bykcSignButton(action)],
      ),
      if (actions.any((action) => !action.canSubmit))
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            '部分上课操作当前不可用',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
    ];
  }

  List<BykcSignAction> _bykcSignActions(FeatureDetail detail) => [
    for (final kind in BykcSignKind.values)
      if (_bykcSignAction(detail, kind) case final action?) action,
  ];

  int? _courseId(FeatureDetail detail) {
    if (detail.presentation case final BykcCoursePresentation course) {
      return course.id;
    }
    return detail.action<BykcSelectAction>()?.courseId ??
        detail.action<BykcDeselectAction>()?.courseId ??
        detail.action<BykcSignAction>()?.courseId;
  }

  BykcSignAction? _bykcSignAction(FeatureDetail detail, BykcSignKind kind) {
    for (final action in detail.actions) {
      if (action is BykcSignAction && action.kind == kind) return action;
    }
    return null;
  }
}
