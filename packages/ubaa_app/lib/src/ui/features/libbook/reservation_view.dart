import 'dart:async';

import 'package:clock/clock.dart' show clock;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../../store/resource_keys.dart';
import '../../../store/resource_slot.dart';
import '../../../store/resource_store.dart';
import '../../common/chip_strip.dart';
import '../../common/error_card.dart' show FriendlyErrorCard;
import '../../common/slot_visibility_scope.dart';
import '../../common/state_panel.dart';
import '../../shared/app_bar_slot.dart' show UiAppBarPicker, UiAppBarSlot;
import '../../shared/loading.dart' show LoadingPlaceholder;
import '../../shared/place_memory.dart' show UiPlaceKeys, UiPlaceMemory;
import '../../shared/refresh.dart' show PullToRefresh;
import '../../shared/when.dart' show uiShortDateTime;
import '../../theme.dart';
import '../../write_callbacks.dart';
import 'area_map.dart' show LibraryMapControl;
import 'reservation_content.dart' show uiCanReserveSeat;

/// 图书馆座位预约流程：直连四个动态槽位（楼馆 → 分区 → 日程 → 座位），保留北京时间窗口与记忆。
class LibbookReservationView extends StatefulWidget {
  const LibbookReservationView({
    super.key,
    required this.store,
    required this.cacheEpoch,
    this.onReserve,
    this.writeBusy = false,
    this.now,
    this.onRegisterRefresh,
    this.onSyncSlotChanged,
  });

  final ResourceStore store;
  final int cacheEpoch;
  final LibbookReserveStarter? onReserve;
  final bool writeBusy;
  final DateTime Function()? now;
  final ValueChanged<Future<void> Function()?>? onRegisterRefresh;
  final ValueChanged<ResourceSlot<dynamic>?>? onSyncSlotChanged;

  @override
  State<LibbookReservationView> createState() => LibbookReservationViewState();
}

class LibbookReservationViewState extends State<LibbookReservationView> {
  static const _storageKey = 'libbook_reservation_view';

  List<LibBookLibrary> _libraries = const [];
  List<LibBookArea> _areas = const [];
  LibBookAreaSchedule? _areaSchedule;
  String? _libraryId;
  String? _storeyId;
  String? _areaId;
  String _day = '';
  String? _reservationDay;
  String? _slotId;
  String? _selectedSeat;
  bool _hideSeats = true;

  LibbookLibrariesKey? _librariesKey;
  LibbookSeatsKey? _seatsKey;

  ResourceSlot<ReadResult<List<LibBookLibrary>>>? _librariesSlot;
  ResourceSlot<ReadResult<List<LibBookArea>>>? _areasSlot;
  ResourceSlot<ReadResult<LibBookAreaSchedule>>? _scheduleSlot;
  ResourceSlot<ReadResult<List<LibBookSeat>>>? _seatsSlot;

  bool _started = false;
  bool _busyStep = false;
  Object? _refreshToken;
  int _generation = 0;
  UiError? _stepError;
  Future<void> Function()? _retryStep;
  Timer? _windowTimer;
  BuildContext? _seatSheetContext;
  String? _lastBookingNotice;

  DateTime _now() => widget.now?.call() ?? clock.now();

  bool get _isVisible =>
      mounted &&
      TickerMode.valuesOf(context).enabled &&
      (ModalRoute.of(context)?.isCurrent ?? true);

  bool get _busy =>
      _refreshToken != null ||
      _busyStep ||
      (_librariesSlot?.value.isBusy ?? false) ||
      (_areasSlot?.value.isBusy ?? false) ||
      (_scheduleSlot?.value.isBusy ?? false) ||
      (_seatsSlot?.value.isBusy ?? false);

  Iterable<ResourceSlot<dynamic>> get _activeSlots => [
    if (_librariesSlot case final s? when !s.isDisposed) s,
    if (_areasSlot case final s? when !s.isDisposed) s,
    if (_scheduleSlot case final s? when !s.isDisposed) s,
    if (_seatsSlot case final s? when !s.isDisposed) s,
  ];

  void _reportSyncSlot(ResourceSlot<dynamic>? slot) {
    widget.onSyncSlotChanged?.call(slot);
  }

  void _restoreFromStorage() {
    final saved = PageStorage.maybeOf(
      context,
    )?.readState(context, identifier: _storageKey);
    if (saved is! _LibbookFlowMemory || saved.cacheEpoch != widget.cacheEpoch) {
      return;
    }
    _libraries = List<LibBookLibrary>.of(saved.libraries);
    _areas = List<LibBookArea>.of(saved.areas);
    _areaSchedule = saved.areaSchedule;
    _libraryId = saved.libraryId;
    _storeyId = saved.storeyId;
    _areaId = saved.areaId;
    if (saved.day.isNotEmpty) _day = saved.day;
    _reservationDay = saved.reservationDay;
    _slotId = saved.slotId;
  }

  void _saveToStorage() {
    final bucket = PageStorage.maybeOf(context);
    if (bucket == null) return;
    bucket.writeState(
      context,
      _LibbookFlowMemory(
        cacheEpoch: widget.cacheEpoch,
        libraries: List<LibBookLibrary>.unmodifiable(_libraries),
        areas: List<LibBookArea>.unmodifiable(_areas),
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
    _day = homeDateKey(homeCampusTime(_now()));
    widget.onRegisterRefresh?.call(refresh);
    _windowTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || !TickerMode.valuesOf(context).enabled) return;
      final notice = _bookingNotice;
      if (notice == _lastBookingNotice) return;
      _lastBookingNotice = notice;
      if (notice != null) {
        final sheetContext = _seatSheetContext;
        if (sheetContext != null && sheetContext.mounted) {
          Navigator.of(sheetContext).pop();
        }
      }
      setState(() {});
      if (notice == null && _areaId != null) {
        unawaited(_loadSchedule(_areaId!, forceRefresh: true));
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      _restoreFromStorage();
      _lastBookingNotice = _bookingNotice;
      if (TickerMode.valuesOf(context).enabled) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_isVisible) unawaited(_kickInitialLoad());
        });
      }
    } else if (TickerMode.valuesOf(context).enabled &&
        _librariesKey == null &&
        _refreshToken == null &&
        !_busyStep) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_isVisible && _librariesKey == null) unawaited(_kickInitialLoad());
      });
    }
  }

  @override
  void didUpdateWidget(covariant LibbookReservationView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.onRegisterRefresh != widget.onRegisterRefresh) {
      widget.onRegisterRefresh?.call(refresh);
    }
    if (oldWidget.cacheEpoch != widget.cacheEpoch ||
        !identical(oldWidget.store, widget.store)) {
      _clearAll();
      if (_isVisible) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_isVisible) unawaited(_kickInitialLoad(forceRefresh: true));
        });
      }
    }
  }

  @override
  void dispose() {
    _windowTimer?.cancel();
    _detachListeners();
    widget.onRegisterRefresh?.call(null);
    widget.onSyncSlotChanged?.call(null);
    super.dispose();
  }

  void _detachListeners() {
    _librariesSlot?.removeListener(_onSlotChanged);
    _areasSlot?.removeListener(_onSlotChanged);
    _scheduleSlot?.removeListener(_onSlotChanged);
    _seatsSlot?.removeListener(_onSlotChanged);
  }

  void _onSlotChanged() {
    if (!mounted) return;
    final seats = _seatsSlot?.value.data?.data;
    if (seats != null &&
        _selectedSeat != null &&
        !seats.any((s) => s.status == 1 && s.id == _selectedSeat)) {
      _selectedSeat = null;
    }
    setState(() {});
  }

  void _clearAll() {
    _detachListeners();
    _refreshToken = null;
    _generation++;
    _libraries = const [];
    _areas = const [];
    _areaSchedule = null;
    _libraryId = _storeyId = _areaId = _reservationDay = _slotId = null;
    _selectedSeat = null;
    _hideSeats = true;
    _librariesKey = null;
    _seatsKey = null;
    _librariesSlot = null;
    _areasSlot = null;
    _scheduleSlot = null;
    _seatsSlot = null;
    _stepError = null;
    _retryStep = null;
    _busyStep = false;
    _day = homeDateKey(homeCampusTime(_now()));
    _saveToStorage();
  }

  void _clearAreaSelection() {
    _areaSchedule = null;
    _reservationDay = _slotId = _selectedSeat = null;
    _hideSeats = true;
    _seatsKey = null;
    _scheduleSlot?.removeListener(_onSlotChanged);
    _seatsSlot?.removeListener(_onSlotChanged);
    _scheduleSlot = null;
    _seatsSlot = null;
  }

  Future<void> _kickInitialLoad({bool forceRefresh = false}) async {
    final day = _day.isNotEmpty ? _day : homeDateKey(homeCampusTime(_now()));
    _day = day;
    await _loadLibraries(day: day, forceRefresh: forceRefresh);
  }

  ResourceSlot<ReadResult<T>> _bindSlot<T>(
    DynamicResourceKey key,
    ResourceSlot<ReadResult<T>>? previous,
  ) {
    final next = widget.store.dynamicSlot<ReadResult<T>>(key);
    if (!identical(previous, next)) {
      previous?.removeListener(_onSlotChanged);
      next.addListener(_onSlotChanged);
    }
    _reportSyncSlot(next);
    return next;
  }

  Future<bool> _loadLibraries({
    required String day,
    required bool forceRefresh,
    int? pinnedGeneration,
  }) async {
    if (!_isVisible) return false;
    final gen = pinnedGeneration ?? ++_generation;
    final key = LibbookLibrariesKey(day);
    setState(() {
      _busyStep = true;
      _stepError = null;
      _retryStep = null;
      _selectedSeat = null;
      _hideSeats = true;
      _librariesKey = key;
      _librariesSlot = _bindSlot<List<LibBookLibrary>>(key, _librariesSlot);
    });
    await widget.store.refreshDynamicSlot<ReadResult<List<LibBookLibrary>>>(
      key,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
    );
    if (!mounted || gen != _generation) return false;
    final state = _librariesSlot!.value;
    setState(() => _busyStep = false);
    if (state.issue != null || state.data == null) {
      setState(() {
        _stepError = state.issue;
        _retryStep = () => _loadLibraries(day: day, forceRefresh: true);
      });
      return false;
    }
    final data = state.data!.data;
    _libraries = data;
    _day = day;
    if (data.isEmpty) {
      setState(() {
        _areas = const [];
        _libraryId = _storeyId = _areaId = null;
        _clearAreaSelection();
      });
      _saveToStorage();
      return true;
    }
    final candidates = _uniqueLibraries;
    if (candidates.isEmpty) {
      _saveToStorage();
      return true;
    }
    final wanted =
        _libraryId ?? UiPlaceMemory.read(context, UiPlaceKeys.libbookLibrary);
    final match = candidates.where((l) => l.id == wanted);
    final selected = match.length == 1 ? match.single : candidates.first;
    _saveToStorage();
    if (!_isVisible || gen != _generation) return false;
    if (_refreshToken != null) return true;
    return _chooseLibrary(
      selected,
      day: day,
      forceRefresh: forceRefresh,
      pinnedGeneration: gen,
    );
  }

  Future<bool> _chooseLibrary(
    LibBookLibrary library, {
    String? day,
    bool forceRefresh = false,
    int? pinnedGeneration,
  }) async {
    if (!_isVisible) return false;
    final targetDay = day ?? _day;
    final floors = library.storeys
        .where(
          (floor) =>
              floor.id.trim().isNotEmpty &&
              library.storeys.where((other) => other.id == floor.id).length ==
                  1,
        )
        .toList();
    final wantedFloor = library.id == _libraryId
        ? _storeyId
        : UiPlaceMemory.read(context, UiPlaceKeys.libbookStorey);
    final match = floors.where((floor) => floor.id == wantedFloor);
    final floorId = floors.isEmpty
        ? null
        : match.length == 1
        ? match.single.id
        : floors.first.id;
    _libraryId = library.id;
    _storeyId = floorId;
    _areaId = null;
    UiPlaceMemory.write(context, UiPlaceKeys.libbookLibrary, library.id);
    _clearAreaSelection();
    _areas = const [];
    _day = targetDay;
    _saveToStorage();
    return _loadAreas(
      premisesId: library.id,
      storeyId: floorId,
      day: targetDay,
      forceRefresh: forceRefresh,
      pinnedGeneration: pinnedGeneration,
    );
  }

  Future<bool> _chooseFloor(LibBookStorey floor) async {
    if (!_isVisible || _libraryId == null) return false;
    _storeyId = floor.id;
    _areaId = null;
    UiPlaceMemory.write(context, UiPlaceKeys.libbookStorey, floor.id);
    _clearAreaSelection();
    _areas = const [];
    _saveToStorage();
    return _loadAreas(
      premisesId: _libraryId!,
      storeyId: floor.id,
      day: _day,
      forceRefresh: false,
    );
  }

  Future<bool> _loadAreas({
    required String premisesId,
    required String? storeyId,
    required String day,
    required bool forceRefresh,
    int? pinnedGeneration,
  }) async {
    if (!_isVisible) return false;
    final gen = pinnedGeneration ?? ++_generation;
    final key = LibbookAreasKey(
      premisesId: premisesId,
      storeyId: storeyId,
      day: day,
    );
    setState(() {
      _busyStep = true;
      _stepError = null;
      _retryStep = null;
      _selectedSeat = null;
      _hideSeats = true;
      _areasSlot = _bindSlot<List<LibBookArea>>(key, _areasSlot);
    });
    await widget.store.refreshDynamicSlot<ReadResult<List<LibBookArea>>>(
      key,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
    );
    if (!mounted || gen != _generation) return false;
    final state = _areasSlot!.value;
    setState(() => _busyStep = false);
    if (state.issue != null || state.data == null) {
      setState(() {
        _stepError = state.issue;
        _retryStep = () => _loadAreas(
          premisesId: premisesId,
          storeyId: storeyId,
          day: day,
          forceRefresh: true,
        );
      });
      return false;
    }
    _areas = state.data!.data;
    final valid = _validAreas;
    if (valid.isEmpty) {
      setState(() {
        _areaId = null;
        _clearAreaSelection();
      });
      _saveToStorage();
      return true;
    }
    final wanted =
        _areaId ?? UiPlaceMemory.read(context, UiPlaceKeys.libbookArea);
    final match = valid.where((area) => area.id == wanted);
    final selected = match.length == 1 ? match.single : valid.first;
    _saveToStorage();
    if (!_isVisible || gen != _generation) return false;
    if (_refreshToken != null) return true;
    return _chooseArea(
      selected,
      forceRefresh: forceRefresh,
      pinnedGeneration: gen,
    );
  }

  Future<bool> _chooseArea(
    LibBookArea area, {
    bool forceRefresh = false,
    int? pinnedGeneration,
  }) async {
    if (!_isVisible || !_validArea(area)) return false;
    _areaId = area.id;
    UiPlaceMemory.write(context, UiPlaceKeys.libbookArea, area.id);
    _clearAreaSelection();
    _saveToStorage();
    return _loadSchedule(
      area.id,
      forceRefresh: forceRefresh,
      pinnedGeneration: pinnedGeneration,
    );
  }

  Future<bool> _loadSchedule(
    String areaId, {
    required bool forceRefresh,
    int? pinnedGeneration,
  }) async {
    if (!_isVisible) return false;
    final gen = pinnedGeneration ?? ++_generation;
    final key = LibbookAreaDetailKey(areaId);
    setState(() {
      _busyStep = true;
      _stepError = null;
      _retryStep = null;
      _selectedSeat = null;
      _hideSeats = true;
      _scheduleSlot = _bindSlot<LibBookAreaSchedule>(key, _scheduleSlot);
    });
    await widget.store.refreshDynamicSlot<ReadResult<LibBookAreaSchedule>>(
      key,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
    );
    if (!mounted || gen != _generation) return false;
    final state = _scheduleSlot!.value;
    setState(() => _busyStep = false);
    if (state.issue != null || state.data == null) {
      setState(() {
        _stepError = state.issue;
        _retryStep = () => _loadSchedule(areaId, forceRefresh: true);
      });
      return false;
    }
    final incoming = state.data!.data;
    final previousArea = _areaSchedule?.id;
    _areaSchedule = incoming.id == areaId ? incoming : null;
    if (_areaSchedule == null ||
        previousArea != _areaSchedule!.id ||
        _selectedDay == null) {
      _reservationDay = _slotId = null;
    } else if (_selectedSlot == null) {
      _slotId = null;
    }
    if (_selectedDay == null && _scheduleDays.isNotEmpty) {
      _reservationDay = _scheduleDays.first.day;
    }
    if (_selectedSlot == null && _scheduleSlots.isNotEmpty) {
      _slotId = _scheduleSlots.first.id;
    }
    _lastBookingNotice = _bookingNotice;
    _saveToStorage();
    setState(() {});
    if (!_isVisible || gen != _generation) return false;
    if (_refreshToken != null) return true;
    if (_selectedDay != null &&
        _selectedSlot != null &&
        _bookingNotice == null) {
      return _loadSeats(forceRefresh: forceRefresh, pinnedGeneration: gen);
    }
    return true;
  }

  Future<bool> _loadSeats({
    required bool forceRefresh,
    int? pinnedGeneration,
  }) async {
    if (!_isVisible) return false;
    final schedule = _areaSchedule;
    final day = _selectedDay;
    final slot = _selectedSlot;
    if (schedule == null || day == null || slot == null) return false;
    if (_bookingNotice != null) return false;
    final gen = pinnedGeneration ?? ++_generation;
    final key = LibbookSeatsKey(
      areaId: schedule.id,
      day: day.day,
      segment: slot.id,
      startTime: slot.start,
      endTime: slot.end,
    );
    setState(() {
      _busyStep = true;
      _stepError = null;
      _retryStep = null;
      _selectedSeat = null;
      _hideSeats = true;
      _seatsKey = key;
      _seatsSlot = _bindSlot<List<LibBookSeat>>(key, _seatsSlot);
    });
    await widget.store.refreshDynamicSlot<ReadResult<List<LibBookSeat>>>(
      key,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
    );
    if (!mounted || gen != _generation) return false;
    final state = _seatsSlot!.value;
    setState(() => _busyStep = false);
    if (state.issue != null || state.data == null) {
      setState(() {
        _stepError = state.issue;
        _retryStep = () => _loadSeats(forceRefresh: true);
      });
      return false;
    }
    final seats = state.data!.data;
    setState(() {
      _hideSeats = false;
      if (!seats.any((s) => s.status == 1 && s.id == _selectedSeat)) {
        _selectedSeat = null;
      }
    });
    return true;
  }

  Future<void> refresh() async {
    if (_busy) return;
    if (_bookingNotice != null && _areaId != null) {
      await _loadSchedule(_areaId!, forceRefresh: true);
      return;
    }
    final token = Object();
    final gen = ++_generation;
    final targetDay =
        _reservationDay ??
        (_day.isNotEmpty ? _day : homeDateKey(homeCampusTime(_now())));
    setState(() {
      _refreshToken = token;
      _selectedSeat = null;
      _hideSeats = true;
    });
    bool active() =>
        mounted &&
        identical(_refreshToken, token) &&
        gen == _generation &&
        TickerMode.valuesOf(context).enabled &&
        (ModalRoute.of(context)?.isCurrent ?? true);
    try {
      if (!await _loadLibraries(
            day: targetDay,
            forceRefresh: true,
            pinnedGeneration: gen,
          ) ||
          !active()) {
        return;
      }
      if (_libraries.isEmpty) return;
      final selection = _pickLibraryAndFloor();
      if (selection == null) return;
      _libraryId = selection.$1;
      _storeyId = selection.$2;
      _day = targetDay;
      if (!await _loadAreas(
            premisesId: selection.$1,
            storeyId: selection.$2,
            day: targetDay,
            forceRefresh: true,
            pinnedGeneration: gen,
          ) ||
          !active()) {
        return;
      }
      final areaId = _pickAreaId();
      if (areaId == null) {
        setState(() {
          _areaId = null;
          _clearAreaSelection();
        });
        _saveToStorage();
        return;
      }
      _areaId = areaId;
      if (!await _loadSchedule(
            areaId,
            forceRefresh: true,
            pinnedGeneration: gen,
          ) ||
          !active()) {
        return;
      }
      if (_selectedDay != null &&
          _selectedSlot != null &&
          _bookingNotice == null) {
        await _loadSeats(forceRefresh: true, pinnedGeneration: gen);
      }
    } finally {
      if (mounted && identical(_refreshToken, token)) {
        setState(() => _refreshToken = null);
      }
    }
  }

  List<LibBookLibrary> get _uniqueLibraries => _libraries
      .where(
        (item) =>
            item.id.trim().isNotEmpty &&
            _libraries.where((other) => other.id == item.id).length == 1,
      )
      .toList();

  bool _validArea(LibBookArea area) =>
      area.id.trim().isNotEmpty &&
      // 缺省父字段不构成冲突；明确不同的父字段不能被选择。
      (area.premisesId.trim().isEmpty || area.premisesId == _libraryId) &&
      (_storeyId == null ||
          area.storeyId.trim().isEmpty ||
          area.storeyId == _storeyId) &&
      _areas.where((other) => other.id == area.id).length == 1;

  List<LibBookArea> get _validAreas => _areas.where(_validArea).toList();

  (String, String?)? _pickLibraryAndFloor() {
    final libraries = _uniqueLibraries;
    if (libraries.isEmpty) return null;
    final library =
        libraries.where((p) => p.id == _libraryId).firstOrNull ??
        libraries.first;
    final floors = library.storeys
        .where(
          (p) =>
              p.id.trim().isNotEmpty &&
              library.storeys.where((other) => other.id == p.id).length == 1,
        )
        .toList();
    final floor =
        floors
            .where((p) => library.id == _libraryId && p.id == _storeyId)
            .firstOrNull ??
        floors.firstOrNull;
    return (library.id, floor?.id);
  }

  String? _pickAreaId() {
    final areas = _validAreas;
    if (areas.isEmpty) return null;
    return (areas.where((p) => p.id == _areaId).firstOrNull ?? areas.first).id;
  }

  List<LibBookDaySchedule> get _scheduleDays {
    final days = _areaSchedule?.days ?? const <LibBookDaySchedule>[];
    if (days.any(
      (day) =>
          days.where((other) => other.day.trim() == day.day.trim()).length != 1,
    )) {
      return const [];
    }
    return days.where((day) => _parsedDay(day.day) != null).toList();
  }

  LibBookDaySchedule? get _selectedDay {
    final matches = _scheduleDays.where((day) => day.day == _reservationDay);
    return matches.length == 1 ? matches.single : null;
  }

  List<LibBookTimeSlot> get _scheduleSlots {
    final slots = _selectedDay?.timeSlots ?? const <LibBookTimeSlot>[];
    return slots
        .where(
          (slot) =>
              [
                slot.id,
                slot.start,
                slot.end,
              ].every((value) => value.trim().isNotEmpty) &&
              slots.where((other) => other.id == slot.id).length == 1,
        )
        .toList();
  }

  LibBookTimeSlot? get _selectedSlot {
    final matches = _scheduleSlots.where((slot) => slot.id == _slotId);
    return matches.length == 1 ? matches.single : null;
  }

  String? get _bookingNotice {
    final day = _selectedDay;
    if (day == null) return null;
    return libbookBookingNotice(day, _now());
  }

  DateTime? _parsedDay(String value) {
    final date = DateTime.tryParse(value);
    if (date == null) return null;
    final formatted =
        '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
    return formatted == value ? date : null;
  }

  void _chooseDay(String day) {
    setState(() {
      _reservationDay = day;
      _slotId = _selectedSeat = null;
      _hideSeats = true;
      _generation++;
    });
    if (_scheduleSlots.isNotEmpty) _slotId = _scheduleSlots.first.id;
    _lastBookingNotice = _bookingNotice;
    _saveToStorage();
    if (_selectedSlot != null && _bookingNotice == null) {
      unawaited(_loadSeats(forceRefresh: false));
    }
  }

  void _chooseSlot(String id) {
    setState(() {
      _slotId = id;
      _selectedSeat = null;
      _hideSeats = true;
      _generation++;
    });
    _saveToStorage();
    if (_selectedSlot != null && _bookingNotice == null) {
      unawaited(_loadSeats(forceRefresh: false));
    }
  }

  void _publishLibraryPicker(BuildContext context) {
    final libraries = _uniqueLibraries;
    UiAppBarSlot.publish(
      context,
      FeatureId.libbook,
      libraries.isEmpty
          ? null
          : UiAppBarPicker<String>(
              key: const ValueKey('libbook-library'),
              tooltip: '切换楼馆',
              value: _libraryId,
              options: [
                for (final item in libraries)
                  (item.id, uiLibraryShortName(item.name)),
              ],
              onSelected: _busy
                  ? null
                  : (id) => unawaited(
                      _chooseLibrary(libraries.singleWhere((p) => p.id == id)),
                    ),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_bookingNotice case final notice?) {
      UiAppBarSlot.publish(context, FeatureId.libbook, null);
      return SlotVisibilityScope(
        slots: _activeSlots,
        child: Center(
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
                  onPressed: _busy || _areaId == null
                      ? null
                      : () {
                          if (_areaId case final areaId?) {
                            unawaited(
                              _loadSchedule(areaId, forceRefresh: true),
                            );
                          }
                        },
                  child: const Text('刷新'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    _publishLibraryPicker(context);

    final seatState = _seatsSlot?.value;
    final seatScope = _seatsKey;
    final seats = seatState?.data?.data;
    final showSeats =
        !_hideSeats && seatScope != null && seats != null && !_busy;
    final insets = UbaaTheme.pageInsets(context, top: 8, bottom: 16);
    final hasAnyData =
        _libraries.isNotEmpty || _areas.isNotEmpty || _areaSchedule != null;

    return SlotVisibilityScope(
      slots: _activeSlots,
      child: PullToRefresh(
        onRefresh: refresh,
        enabled: !widget.writeBusy,
        child: CustomScrollView(
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                insets.left,
                insets.top,
                insets.right,
                showSeats ? 0 : insets.bottom,
              ),
              sliver: SliverList.list(
                children: _headerItems(context, hasAnyData),
              ),
            ),
            if (showSeats)
              ..._seatSlivers(
                context,
                seats,
                seatScope,
                insets,
                writesEnabled:
                    (seatState?.canExecuteWrites ?? false) && !widget.writeBusy,
              ),
          ],
        ),
      ),
    );
  }

  List<Widget> _headerItems(BuildContext context, bool hasAnyData) {
    final libraries = _uniqueLibraries;
    final selectedLib = libraries.where((item) => item.id == _libraryId);
    final library = selectedLib.length == 1 ? selectedLib.single : null;
    final floors = library?.storeys ?? const <LibBookStorey>[];
    final areas = _validAreas;
    final areaSchedule = _areaSchedule;
    final days = _scheduleDays;
    final slots = _scheduleSlots;
    final librariesLoadedEmpty =
        !_busy &&
        _librariesSlot?.value.data != null &&
        _libraries.isEmpty &&
        _stepError == null;
    return [
      if (floors.isNotEmpty)
        UiChipStrip(
          bleed: true,
          padding: const EdgeInsets.symmetric(vertical: 4),
          children: [
            for (final floor in floors)
              if (floor.id.trim().isNotEmpty &&
                  floors.where((other) => other.id == floor.id).length == 1)
                FilterChip(
                  label: Text(
                    '${floor.name} · 空 ${floor.freeNum}/${floor.totalNum}',
                  ),
                  selected: floor.id == _storeyId,
                  onSelected: _busy
                      ? null
                      : (_) => unawaited(_chooseFloor(floor)),
                ),
          ],
        ),
      if (areas.isNotEmpty)
        UiChipStrip(
          bleed: true,
          padding: const EdgeInsets.symmetric(vertical: 4),
          children: [
            for (final area in areas)
              FilterChip(
                label: Text(
                  '${area.name} · 空 ${area.freeNum}/${area.totalNum}',
                ),
                selected: area.id == _areaId,
                onSelected: _busy ? null : (_) => unawaited(_chooseArea(area)),
              ),
          ],
        ),
      if (areaSchedule != null && !_busy) ...[
        if (days.length > 1)
          _chipRow('日期', _reservationDay, {
            for (final day in days) day.day: uiShortDateTime(day.day),
          }, _chooseDay),
        if (days.isEmpty && _areaSchedule!.days.isEmpty)
          const Text('当前分区暂无可用日期。'),
        if (_selectedDay != null && slots.length > 1)
          _chipRow('时段', _slotId, {
            for (final slot in slots)
              slot.id: '${slot.label} ${slot.start}–${slot.end}',
          }, _chooseSlot),
        if (_selectedDay != null &&
            slots.isEmpty &&
            _selectedDay!.timeSlots.isEmpty)
          const Text('当前日期暂无可用时段。'),
      ],
      if (areaSchedule != null)
        LibraryMapControl(areaId: areaSchedule.id, areaName: areaSchedule.name),
      if (_busy && !hasAnyData) const LoadingPlaceholder(compact: true),
      if (_stepError case final error? when !_busy)
        FriendlyErrorCard(
          error: error,
          onRetry: () => unawaited(_retryStep?.call() ?? refresh()),
        ),
      if (librariesLoadedEmpty)
        const UiStatePanel(
          compact: true,
          icon: Icons.inbox_outlined,
          title: '暂无可显示的结果',
        ),
    ];
  }

  Widget _chipRow(
    String label,
    String? selected,
    Map<String, String> choices,
    ValueChanged<String> select,
  ) => UiChipStrip(
    key: ValueKey('libbook-choice-$label'),
    padding: const EdgeInsets.symmetric(vertical: 4),
    children: [
      for (final entry in choices.entries)
        ChoiceChip(
          label: Text(entry.value),
          selected: entry.key == selected,
          onSelected: _busy ? null : (_) => select(entry.key),
        ),
    ],
  );

  List<Widget> _seatSlivers(
    BuildContext context,
    List<LibBookSeat> allSeats,
    LibbookSeatsKey scope,
    EdgeInsets insets, {
    required bool writesEnabled,
  }) {
    final seats = <LibBookSeat>[];
    final seenIds = <String>{};
    final duplicateIds = <String>{};
    for (final seat in allSeats) {
      if (seat.status == 1) {
        seats.add(seat);
        if (!seenIds.add(seat.id)) duplicateIds.add(seat.id);
      }
    }
    if (seats.isEmpty) {
      return [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            insets.left,
            8,
            insets.right,
            insets.bottom,
          ),
          sliver: const SliverToBoxAdapter(child: Text('当前分区暂无可预约座位')),
        ),
      ];
    }
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final crossAxisCount = MediaQuery.sizeOf(context).width >= 600 ? 8 : 5;
    final mainAxisExtent =
        64.0 *
        (MediaQuery.textScalerOf(context).scale(14) / 14).clamp(1.0, 2.0);
    return [
      SliverPadding(
        padding: EdgeInsets.fromLTRB(
          insets.left,
          8,
          insets.right,
          insets.bottom,
        ),
        sliver: SliverGrid.builder(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: crossAxisCount,
            mainAxisExtent: mainAxisExtent,
            crossAxisSpacing: 6,
            mainAxisSpacing: 6,
          ),
          itemCount: seats.length,
          itemBuilder: (context, index) => _seatCard(
            context,
            theme,
            colors,
            seats[index],
            scope,
            duplicateIds,
            writesEnabled: writesEnabled,
          ),
        ),
      ),
    ];
  }

  Widget _seatCard(
    BuildContext context,
    ThemeData theme,
    ColorScheme colors,
    LibBookSeat seat,
    LibbookSeatsKey scope,
    Set<String> duplicateIds, {
    required bool writesEnabled,
  }) {
    final action = seat.reserveAction(
      areaId: scope.areaId,
      day: scope.day,
      segment: scope.segment,
      startTime: scope.startTime,
      endTime: scope.endTime,
      writesEnabled: writesEnabled,
    );
    final unique = !duplicateIds.contains(seat.id);
    final canSelect =
        !_busy &&
        unique &&
        widget.onReserve != null &&
        uiCanReserveSeat(action);
    final status = seat.reserveEligibility == ActionEligibility.denied
        ? '不可预约'
        : null;
    return Card(
      margin: EdgeInsets.zero,
      color: _selectedSeat == seat.id ? colors.primaryContainer : null,
      child: InkWell(
        onTap: canSelect
            ? () => _showSeatPanel(
                context,
                seat,
                scope,
                action!,
                writesEnabled: writesEnabled,
              )
            : null,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (status == null)
                Icon(
                  Icons.event_seat_outlined,
                  size: 18,
                  color: canSelect ? colors.primary : colors.onSurfaceVariant,
                ),
              Text(
                seat.no.isEmpty ? seat.name : seat.no,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              if (status != null)
                Text(
                  status,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showSeatPanel(
    BuildContext context,
    LibBookSeat seat,
    LibbookSeatsKey scope,
    LibbookReserveAction action, {
    required bool writesEnabled,
  }) async {
    setState(() => _selectedSeat = _selectedSeat == seat.id ? null : seat.id);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) {
        _seatSheetContext = sheetContext;
        return StreamBuilder<int>(
          stream: Stream<int>.periodic(
            const Duration(seconds: 1),
            (value) => value,
          ),
          builder: (context, _) => SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '已选座位：${seat.no}',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 8),
                Text('${scope.day} ${scope.startTime}–${scope.endTime}'),
                if (_bookingNotice case final notice?) Text('不在预约时间\n$notice'),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed:
                      !_busy &&
                          writesEnabled &&
                          _bookingNotice == null &&
                          uiCanReserveSeat(action) &&
                          widget.onReserve != null
                      ? () {
                          Navigator.of(sheetContext).pop();
                          widget.onReserve?.call(action);
                        }
                      : null,
                  icon: const Icon(Icons.event_available),
                  label: const Text('预约此座位'),
                ),
              ],
            ),
          ),
        );
      },
    );
    _seatSheetContext = null;
    if (mounted) setState(() => _selectedSeat = null);
  }
}

final _libraryCampusSuffixPattern = RegExp(r'(校区)?图书馆$');
final _campusSuffixPattern = RegExp(r'校区$');

/// “学院路校区图书馆”→“学院路”，顶栏只放得下短名。
String uiLibraryShortName(String name) {
  final short = name
      .trim()
      .replaceAll(_libraryCampusSuffixPattern, '')
      .replaceAll(_campusSuffixPattern, '')
      .trim();
  return short.isEmpty ? name.trim() : short;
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
  final List<LibBookLibrary> libraries;
  final List<LibBookArea> areas;
  final LibBookAreaSchedule? areaSchedule;
  final String? libraryId;
  final String? storeyId;
  final String? areaId;
  final String day;
  final String? reservationDay;
  final String? slotId;
}
