import 'package:ubaa_app/src/ui/theme.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/write_callbacks.dart';
import '../../shared/loading.dart' show LoadingPlaceholder;
import '../../common/error_card.dart' show FriendlyErrorCard;
import 'area_map.dart' show LibraryMapControl;
import '../../shared/app_bar_slot.dart' show UiAppBarPicker, UiAppBarSlot;
import '../../shared/place_memory.dart' show UiPlaceKeys, UiPlaceMemory;
import 'reservation_content.dart' show uiCanReserveSeat;
import '../../shared/when.dart' show uiShortDateTime;
import '../../common/state_panel.dart';
import '../../common/chip_strip.dart';
part 'schedule.dart';
part 'choices.dart';
part 'content.dart';
part 'refresh.dart';

/// 单页保留楼馆→楼层→分区顺序，并从原始日程选择日期与时段。
class LibbookReservationFlow extends StatefulWidget {
  const LibbookReservationFlow({
    required this.snapshot,
    required this.query,
    required this.cacheEpoch,
    required this.fallback,
    required this.onQuery,
    this.onReserve,
    this.now,
    super.key,
  });
  final FeatureSnapshot snapshot;
  final FeatureQuery query;
  final int cacheEpoch;
  final Widget fallback;
  final Future<void> Function(FeatureQuery)? onQuery;
  final LibbookReserveStarter? onReserve;
  final DateTime Function()? now;
  @override
  State<LibbookReservationFlow> createState() => LibbookReservationFlowState();
}

class LibbookReservationFlowState extends State<LibbookReservationFlow> {
  static const _storageKey = 'libbook_reservation_flow';

  List<LibbookLibraryRecord> _libraries = [];
  List<FeatureDetail> _areas = [];
  LibbookAreaScheduleRecord? _areaSchedule;
  String? _libraryId;
  String? _storeyId;
  String? _areaId;
  String? _day;
  String? _reservationDay;
  String? _slotId;
  bool _hideSeats = false;
  String? _selectedSeat;
  FeatureSnapshot? _consumed;
  int? _afterRevision;
  bool _pending = false;
  Object? _refreshToken;
  Future<void> refresh() => _refreshAll();
  int _generation = 0;
  Timer? _windowTimer;
  BuildContext? _seatSheetContext;
  String? _lastBookingNotice;

  void _restoreFromStorage() {
    final saved = PageStorage.maybeOf(
      context,
    )?.readState(context, identifier: _storageKey);
    if (saved is! _LibbookFlowMemory || saved.cacheEpoch != widget.cacheEpoch) {
      return;
    }
    final query = widget.query;
    final incomingDay = query.date == null ? null : _date(query.date!);
    if (const {
          FeatureQueryView.summary,
          FeatureQueryView.libbookAreas,
        }.contains(query.view) &&
        saved.day != null &&
        incomingDay != null &&
        saved.day != incomingDay) {
      return;
    }
    _libraries = List<LibbookLibraryRecord>.of(saved.libraries);
    _areas = List<FeatureDetail>.of(saved.areas);
    _libraryId = saved.libraryId;
    _storeyId = saved.storeyId;
    _areaId = saved.areaId;
    _day = saved.day;
    if (query.areaId == null || saved.areaSchedule?.id == query.areaId) {
      _areaSchedule = saved.areaSchedule;
      _reservationDay = saved.reservationDay;
      _slotId = saved.slotId;
    }
  }

  void _saveToStorage() {
    final bucket = PageStorage.maybeOf(context);
    if (bucket == null) return;
    bucket.writeState(
      context,
      _LibbookFlowMemory(
        cacheEpoch: widget.cacheEpoch,
        libraries: List<LibbookLibraryRecord>.unmodifiable(_libraries),
        areas: List<FeatureDetail>.unmodifiable(_areas),
        areaSchedule: _areaSchedule,
        libraryId: _libraryId,
        storeyId: _storeyId,
        areaId: _areaId,
        day: _day,
        reservationDay: _reservationDay,
        slotId: _slotId,
      ),
      identifier: _storageKey,
    );
  }

  @override
  void initState() {
    super.initState();
    _restoreFromStorage();
    _consume();
    _lastBookingNotice = _bookingNotice;
    _windowTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || !TickerMode.valuesOf(context).enabled) return;
      final notice = _bookingNotice;
      if (notice == _lastBookingNotice) return;
      _lastBookingNotice = notice;
      if (notice != null) {
        final sheetContext = _seatSheetContext;
        if (sheetContext != null) Navigator.of(sheetContext).pop();
      }
      setState(() {});
      if (notice == null && _selectedDay != null && _selectedSlot != null) {
        unawaited(
          _read(
            FeatureQuery(
              view: FeatureQueryView.libbookAreaDetail,
              areaId: _areaId,
              date: _parsedDay(_reservationDay ?? ''),
            ),
          ),
        );
      }
    });
  }

  @override
  void dispose() {
    _windowTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (TickerMode.valuesOf(context).enabled) _consume();
  }

  @override
  void didUpdateWidget(covariant LibbookReservationFlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cacheEpoch != widget.cacheEpoch) {
      _clear();
      _afterRevision = oldWidget.snapshot.readContext?.requestRevision ?? -1;
    }
    final query = widget.query;
    final incomingDay = query.date == null ? null : _date(query.date!);
    if (_refreshToken == null &&
        {
          FeatureQueryView.summary,
          FeatureQueryView.libbookAreas,
        }.contains(query.view) &&
        _day != null &&
        incomingDay != null &&
        _day != incomingDay)
      _clear();
    if (!query.hasSameParameters(oldWidget.query)) _selectedSeat = null;
    _consume();
  }

  void _change(VoidCallback update) {
    setState(update);
  }

  void _clear() {
    _refreshToken = null;
    _generation++;
    _libraries = [];
    _areas = [];
    _areaSchedule = null;
    _reservationDay = _slotId = null;
    _hideSeats = true;
    _libraryId = _storeyId = _areaId = _day = _selectedSeat = null;
    _consumed = null;
    _pending = false;
    _saveToStorage();
  }

  void _consume() {
    final snapshot = widget.snapshot;
    if (identical(_consumed, snapshot) ||
        !const {
              FeatureLoadStatus.success,
              FeatureLoadStatus.stale,
              FeatureLoadStatus.empty,
            }.contains(snapshot.status) &&
            !(snapshot.status == FeatureLoadStatus.loading &&
                snapshot.evidence?.origin == DataOrigin.persisted))
      return;
    if (_afterRevision != null &&
        (snapshot.readContext?.requestRevision ?? -1) <= _afterRevision!)
      return;
    final contextQuery = snapshot.readContext?.query;
    if (contextQuery != null && !contextQuery.hasSameParameters(widget.query))
      return;
    _afterRevision = null;
    _consumed = snapshot;
    final details = snapshot.details;
    if (widget.query.view == FeatureQueryView.libbookAreaDetail) {
      _consumeAreaSchedule(details);
    } else if (widget.query.view == FeatureQueryView.libbookSeats) {
      _hideSeats =
          _areaSchedule != null && !_matchesScheduleQuery(widget.query);
    }
    if (snapshot.status == FeatureLoadStatus.empty ||
        (widget.query.view == FeatureQueryView.libbookSeats &&
            !details.any(
              (d) =>
                  d.space is LibbookSeatRecord &&
                  (d.space! as LibbookSeatRecord).status == 1 &&
                  (d.space! as LibbookSeatRecord).id == _selectedSeat,
            ))) {
      _selectedSeat = null;
    }
    if (details.isNotEmpty &&
        details.every((d) => d.space is LibbookLibraryRecord)) {
      _libraries = details
          .map((d) => d.space! as LibbookLibraryRecord)
          .toList();
      _day = _libraries.first.queryDate;
      final candidates = _libraries.where(
        (library) =>
            library.id.trim().isNotEmpty &&
            _libraries.where((other) => other.id == library.id).length == 1,
      );
      if (candidates.isNotEmpty) {
        final wanted =
            _libraryId ??
            UiPlaceMemory.read(context, UiPlaceKeys.libbookLibrary);
        final previous = candidates.where((library) => library.id == wanted);
        final next = previous.isEmpty ? candidates.first : previous.single;
        _schedule(() => _chooseLibrary(next));
      }
    } else if (widget.query.view == FeatureQueryView.libbookAreas) {
      _areas = details;
      _libraryId = widget.query.premisesId;
      _storeyId = widget.query.storeyId;
      if (widget.query.date case final date?) _day = _date(date);
      final candidates = details.where((d) {
        final p = d.space;
        return p is LibbookAreaRecord && _validArea(p);
      });
      if (candidates.isNotEmpty) {
        final wanted =
            _areaId ?? UiPlaceMemory.read(context, UiPlaceKeys.libbookArea);
        final previous = candidates.where(
          (d) => (d.space! as LibbookAreaRecord).id == wanted,
        );
        final p =
            (previous.isEmpty ? candidates.first : previous.single).space!
                as LibbookAreaRecord;
        _schedule(() => _chooseArea(p));
      }
    } else if (widget.query.view == FeatureQueryView.libbookAreaDetail ||
        widget.query.view == FeatureQueryView.libbookSeats) {
      _areaId = widget.query.areaId;
    }
    _saveToStorage();
  }

  void _schedule(Future<void> Function() action) {
    if (_refreshToken != null) return;
    final snapshot = widget.snapshot;
    // 缓存只供展示，在线刷新完成前或失败后不能用旧日期继续查询。
    if (snapshot.status == FeatureLoadStatus.loading || snapshot.error != null)
      return;
    final generation = _generation;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          generation != _generation ||
          !identical(snapshot, widget.snapshot))
        return;
      if (!TickerMode.valuesOf(context).enabled) {
        // 隐藏页面不扩展读取链；再次可见时按届时快照处理。
        _consumed = null;
        return;
      }
      action();
    });
  }

  Future<void> _read(FeatureQuery query) async {
    if (widget.onQuery == null) return;
    final generation = ++_generation;
    _change(() {
      _pending = true;
      _selectedSeat = null;
      _hideSeats = true;
    });
    try {
      await widget.onQuery!(query);
    } finally {
      if (mounted && generation == _generation) _change(() => _pending = false);
    }
  }

  Future<void> _chooseLibrary(LibbookLibraryRecord library) async {
    if (!mounted) return;
    final date = _parsedDay(library.queryDate);
    if (date == null) return;
    final floors = library.storeys.where(
      (floor) =>
          floor.id.trim().isNotEmpty &&
          library.storeys.where((other) => other.id == floor.id).length == 1,
    );
    final wantedFloor = library.id == _libraryId
        ? _storeyId
        : UiPlaceMemory.read(context, UiPlaceKeys.libbookStorey);
    final previous = floors.where((floor) => floor.id == wantedFloor);
    final floor = floors.isEmpty
        ? null
        : previous.isEmpty
        ? floors.first.id
        : previous.single.id;
    _libraryId = library.id;
    _storeyId = floor;
    _areaId = null;
    UiPlaceMemory.write(context, UiPlaceKeys.libbookLibrary, library.id);
    _clearAreaSelection();
    _areas = [];
    _day = library.queryDate;
    _saveToStorage();
    return _read(
      FeatureQuery(
        view: FeatureQueryView.libbookAreas,
        premisesId: library.id,
        storeyId: floor,
        date: date,
      ),
    );
  }

  Future<void> _chooseFloor(LibbookStoreyPresentation floor) async {
    if (!mounted) return;
    final date = _parsedDay(_day ?? '');
    if (date == null || _libraryId == null) return;
    _storeyId = floor.id;
    _areaId = null;
    UiPlaceMemory.write(context, UiPlaceKeys.libbookStorey, floor.id);
    _clearAreaSelection();
    _areas = [];
    _saveToStorage();
    return _read(
      FeatureQuery(
        view: FeatureQueryView.libbookAreas,
        premisesId: _libraryId,
        storeyId: floor.id,
        date: date,
      ),
    );
  }

  Future<void> _chooseArea(LibbookAreaRecord area) async {
    if (!mounted) return;
    final date = _parsedDay(area.queryDate);
    if (date == null || !_validArea(area)) return;
    _areaId = area.id;
    UiPlaceMemory.write(context, UiPlaceKeys.libbookArea, area.id);
    _clearAreaSelection();
    _saveToStorage();
    return _read(
      FeatureQuery(
        view: FeatureQueryView.libbookAreaDetail,
        areaId: area.id,
        date: date,
      ),
    );
  }

  void _toggleSeat(String id) =>
      _change(() => _selectedSeat = _selectedSeat == id ? null : id);

  DateTime? _parsedDay(String value) {
    final date = DateTime.tryParse(value);
    return date != null && _date(date) == value ? date : null;
  }

  String _date(DateTime date) =>
      '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

  bool get _busy =>
      _refreshToken != null ||
      _pending ||
      widget.snapshot.status == FeatureLoadStatus.loading;

  @override
  Widget build(BuildContext context) {
    final details = widget.snapshot.details;
    final typed =
        details.isNotEmpty &&
        details.every((detail) => detail.space is LibbookCatalogRecord);
    if (!typed && _libraries.isEmpty && _areas.isEmpty) return widget.fallback;
    // 混合或未知结构仍沿通用白名单展示，不丢条目或误授操作。
    if (details.isNotEmpty && !typed) return widget.fallback;
    final mapAreas = <String, String>{
      for (final detail in details)
        if (detail.space case LibbookAreaDetailRecord p) p.id: p.name,
      for (final detail in details)
        if (detail.space case LibbookAreaScheduleRecord p) p.id: p.name,
      for (final detail in details)
        if (detail.space case LibbookSeatRecord p) p.areaId: '座位分布',
    };
    if (_bookingNotice case final notice?) {
      UiAppBarSlot.publish(context, FeatureId.libbook, null);
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.access_time, size: 40),
              const SizedBox(height: 16),
              Text('不在预约时间', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              Text(notice, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              TextButton(
                onPressed: _busy
                    ? null
                    : () => _read(
                        FeatureQuery(
                          view: FeatureQueryView.libbookAreaDetail,
                          areaId: _areaId,
                          date: _parsedDay(_reservationDay ?? ''),
                        ),
                      ),
                child: const Text('刷新'),
              ),
            ],
          ),
        ),
      );
    }
    publishLibraryPicker(context);
    final showSeats =
        !_hideSeats &&
        (widget.query.view == FeatureQueryView.libbookSeats ||
            details.any((d) => d.space is LibbookSeatRecord));
    final insets = UbaaTheme.pageInsets(context, top: 8, bottom: 16);
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            insets.left,
            insets.top,
            insets.right,
            showSeats ? 0 : insets.bottom,
          ),
          sliver: SliverList.list(
            children: _headerSliverItems(context, details, mapAreas),
          ),
        ),
        if (showSeats) ..._seatSlivers(context, details, insets),
      ],
    );
  }

  List<Widget> _headerSliverItems(
    BuildContext context,
    List<FeatureDetail> details,
    Map<String, String> mapAreas,
  ) => [
    buildInlineChips(context),
    if (_areaSchedule case final area? when !_busy)
      _scheduleDetail(context, area),
    if (mapAreas.length == 1)
      LibraryMapControl(
        areaId: mapAreas.keys.single,
        areaName: mapAreas.values.single,
      ),
    if (_busy && details.isEmpty && widget.snapshot.updatedAt == null)
      const LoadingPlaceholder(compact: true),
    if (widget.snapshot.error case final error? when !_busy)
      FriendlyErrorCard(error: error, onRetry: () => _read(widget.query)),
    if (details.isEmpty &&
        widget.query.view != FeatureQueryView.libbookSeats &&
        (widget.snapshot.status == FeatureLoadStatus.empty ||
            (_busy && widget.snapshot.updatedAt != null)))
      const UiStatePanel(
        compact: true,
        icon: Icons.inbox_outlined,
        title: '暂无可显示的结果',
      ),
  ];
}

final class _LibbookFlowMemory {
  const _LibbookFlowMemory({
    required this.cacheEpoch,
    required this.libraries,
    required this.areas,
    required this.areaSchedule,
    required this.libraryId,
    required this.storeyId,
    required this.areaId,
    required this.day,
    required this.reservationDay,
    required this.slotId,
  });

  final int cacheEpoch;
  final List<LibbookLibraryRecord> libraries;
  final List<FeatureDetail> areas;
  final LibbookAreaScheduleRecord? areaSchedule;
  final String? libraryId;
  final String? storeyId;
  final String? areaId;
  final String? day;
  final String? reservationDay;
  final String? slotId;
}
