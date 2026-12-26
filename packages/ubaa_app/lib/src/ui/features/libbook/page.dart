import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../../store/resource_slot.dart';
import '../../../store/resource_store.dart';
import '../../shared/app_bar_slot.dart' show UiAppBarSlot;
import '../../theme.dart';
import '../../write_callbacks.dart';
import 'bookings_view.dart';
import 'reservation_view.dart';

enum LibbookTab { reservation, bookings }

/// 图书馆预约类型化页面：在“预约座位”与“我的预约”两个子视图间切换。
class LibbookPage extends StatefulWidget {
  const LibbookPage({
    super.key,
    required this.store,
    required this.cacheEpoch,
    this.initialTab = LibbookTab.reservation,
    this.onReserve,
    this.onCancel,
    this.writeBusy = false,
    this.now,
    this.onRegisterRefresh,
    this.onSyncSlotChanged,
  });

  final ResourceStore store;
  final int cacheEpoch;
  final LibbookTab initialTab;
  final LibbookReserveStarter? onReserve;
  final LibbookCancelStarter? onCancel;
  final bool writeBusy;
  final DateTime Function()? now;
  final ValueChanged<Future<void> Function()?>? onRegisterRefresh;
  final ValueChanged<ResourceSlot<dynamic>?>? onSyncSlotChanged;

  @override
  State<LibbookPage> createState() => _LibbookPageState();
}

class _LibbookPageState extends State<LibbookPage> {
  late LibbookTab _tab = widget.initialTab;

  @override
  void dispose() {
    widget.onRegisterRefresh?.call(null);
    widget.onSyncSlotChanged?.call(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final owner = _tab;
    void registerRefresh(Future<void> Function()? refresh) {
      if (_tab == owner) widget.onRegisterRefresh?.call(refresh);
    }

    void registerSlot(ResourceSlot<dynamic>? slot) {
      if (_tab == owner) widget.onSyncSlotChanged?.call(slot);
    }

    if (_tab == LibbookTab.bookings) {
      UiAppBarSlot.publish(context, FeatureId.libbook, null);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: UbaaTheme.pageInsets(context, top: 8, bottom: 4),
          child: SegmentedButton<LibbookTab>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment<LibbookTab>(
                value: LibbookTab.reservation,
                label: Text('预约座位'),
              ),
              ButtonSegment<LibbookTab>(
                value: LibbookTab.bookings,
                label: Text('我的预约'),
              ),
            ],
            selected: {_tab},
            onSelectionChanged: (selection) {
              final next = selection.single;
              if (next != _tab) setState(() => _tab = next);
            },
          ),
        ),
        Expanded(
          child: _tab == LibbookTab.reservation
              ? LibbookReservationView(
                  store: widget.store,
                  cacheEpoch: widget.cacheEpoch,
                  onReserve: widget.onReserve,
                  writeBusy: widget.writeBusy,
                  now: widget.now,
                  onRegisterRefresh: registerRefresh,
                  onSyncSlotChanged: registerSlot,
                )
              : LibbookBookingsView(
                  store: widget.store,
                  cacheEpoch: widget.cacheEpoch,
                  onCancel: widget.onCancel,
                  writeBusy: widget.writeBusy,
                  onRegisterRefresh: registerRefresh,
                  onSyncSlotChanged: registerSlot,
                ),
        ),
      ],
    );
  }
}
