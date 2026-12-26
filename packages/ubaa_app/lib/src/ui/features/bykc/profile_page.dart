import 'dart:async';

import 'package:clock/clock.dart' show clock;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../../store/resource_keys.dart';
import '../../../store/resource_slot.dart';
import '../../../store/resource_store.dart';
import '../../common/resource_page_scaffold.dart';
import '../../common/slot_visibility_scope.dart';
import '../../theme.dart';
import 'display.dart' show BykcInfoLine;
import 'section.dart' show BykcSection;

/// 博雅个人资料页：直接订阅 `BykcProfileKey`。
class BykcProfilePage extends StatefulWidget {
  const BykcProfilePage({
    super.key,
    required this.store,
    required this.cacheEpoch,
    this.writeBusy = false,
    this.onRegisterRefresh,
    this.onSyncSlotChanged,
  });

  final ResourceStore store;
  final int cacheEpoch;
  final bool writeBusy;
  final ValueChanged<Future<void> Function()?>? onRegisterRefresh;
  final ValueChanged<ResourceSlot<dynamic>?>? onSyncSlotChanged;

  @override
  State<BykcProfilePage> createState() => _BykcProfilePageState();
}

class _BykcProfilePageState extends State<BykcProfilePage> {
  late ResourceSlot<ReadResult<BykcUserProfile>> _slot;

  @override
  void initState() {
    super.initState();
    _slot = widget.store.dynamicSlot<ReadResult<BykcUserProfile>>(
      const BykcProfileKey(),
    );
    _slot.addListener(_onChanged);
    widget.onRegisterRefresh?.call(refresh);
    widget.onSyncSlotChanged?.call(_slot);
    unawaited(_ensureLoaded());
  }

  @override
  void didUpdateWidget(covariant BykcProfilePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store) ||
        oldWidget.cacheEpoch != widget.cacheEpoch) {
      final next = widget.store.dynamicSlot<ReadResult<BykcUserProfile>>(
        const BykcProfileKey(),
      );
      if (!identical(_slot, next)) {
        _slot.removeListener(_onChanged);
        _slot = next;
        _slot.addListener(_onChanged);
        widget.onSyncSlotChanged?.call(_slot);
      }
      unawaited(refresh());
    }
    if (oldWidget.onRegisterRefresh != widget.onRegisterRefresh) {
      widget.onRegisterRefresh?.call(refresh);
    }
  }

  @override
  void dispose() {
    _slot.removeListener(_onChanged);
    widget.onRegisterRefresh?.call(null);
    widget.onSyncSlotChanged?.call(null);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _ensureLoaded() {
    if (!_slot.value.hasData || _slot.isStale(clock.now())) {
      return widget.store.refreshDynamicSlot<ReadResult<BykcUserProfile>>(
        const BykcProfileKey(),
        userInitiated: false,
        forceRefresh: false,
      );
    }
    return Future<void>.value();
  }

  Future<void> refresh() =>
      widget.store.refreshDynamicSlot<ReadResult<BykcUserProfile>>(
        const BykcProfileKey(),
        userInitiated: true,
        forceRefresh: true,
      );

  @override
  Widget build(BuildContext context) => SlotVisibilityScope(
    slots: [_slot],
    child: ResourcePageScaffold<BykcUserProfile>(
      state: _slot.value,
      isEmpty: (_) => false,
      emptyTitle: '暂无博雅资料',
      emptyIcon: Icons.person_outline,
      writeBusy: widget.writeBusy,
      onRetry: () => unawaited(refresh()),
      onRefresh: refresh,
      builder: (context, profile, _) => ListView(
        padding: UbaaTheme.pageInsets(context, top: 8),
        children: [
          BykcSection(profile.realName ?? '博雅个人资料', [
            BykcInfoLine('用户 ID', profile.id.toString()),
            BykcInfoLine('姓名', profile.realName),
            BykcInfoLine('学号', profile.studentNo),
            BykcInfoLine('学院', profile.collegeName),
          ]),
        ],
      ),
    ),
  );
}
