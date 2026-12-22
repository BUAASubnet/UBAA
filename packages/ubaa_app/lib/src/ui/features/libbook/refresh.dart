part of 'reservation_flow.dart';

extension LibbookReservationRefresh on LibbookReservationFlowState {
  Future<void> _refreshAll() async {
    if (_busy || widget.onQuery == null) return;
    if (_bookingNotice != null) {
      await _read(
        FeatureQuery(
          view: FeatureQueryView.libbookAreaDetail,
          areaId: _areaId,
          date: _parsedDay(_reservationDay ?? ''),
          fullRefresh: true,
        ),
      );
      return;
    }
    final token = Object();
    final date = widget.query.date ?? _parsedDay(_day ?? '');
    _change(() {
      _refreshToken = token;
      _selectedSeat = null;
      _hideSeats = true;
    });
    try {
      await _runRefreshSequence(token, date);
    } finally {
      if (mounted && identical(_refreshToken, token)) {
        _change(() => _refreshToken = null);
      }
    }
  }

  Future<void> _runRefreshSequence(Object token, DateTime? date) async {
    bool current() =>
        mounted &&
        identical(_refreshToken, token) &&
        TickerMode.valuesOf(context).enabled;
    Future<bool> read(FeatureQuery query) async {
      if (!current()) return false;
      await _read(query);
      if (!current()) return false;
      // 宿主 Future 完成后，等待对应快照进入本页再继续下一项读取。
      await WidgetsBinding.instance.endOfFrame;
      return current() &&
          widget.query.hasSameParameters(query) &&
          widget.snapshot.error == null &&
          widget.snapshot.evidence?.complete != false &&
          const {
            FeatureLoadStatus.success,
            FeatureLoadStatus.empty,
          }.contains(widget.snapshot.status);
    }

    if (!await read(FeatureQuery(date: date, fullRefresh: true))) return;
    if (widget.snapshot.details.isEmpty) {
      _change(() {
        _libraries = [];
        _areas = [];
        _libraryId = _storeyId = _areaId = null;
        _clearAreaSelection();
      });
      _saveToStorage();
      return;
    }
    final selection = _pickLibraryAndFloor();
    if (selection == null) return;
    if (!await read(
      FeatureQuery(
        view: FeatureQueryView.libbookAreas,
        premisesId: selection.$1,
        storeyId: selection.$2,
        date: date,
        fullRefresh: true,
      ),
    )) {
      return;
    }
    final areaId = _pickAreaId();
    if (areaId == null) {
      _change(() {
        _areaId = null;
        _clearAreaSelection();
      });
      _saveToStorage();
      return;
    }
    if (!await read(
      FeatureQuery(
        view: FeatureQueryView.libbookAreaDetail,
        areaId: areaId,
        date: date,
        fullRefresh: true,
      ),
    )) {
      return;
    }
    if (_selectedDay != null &&
        _selectedSlot != null &&
        _bookingNotice == null) {
      await read(_seatDraft.copyWith(fullRefresh: true));
    }
  }

  (String, String?)? _pickLibraryAndFloor() {
    final libraries = _libraries
        .where(
          (item) =>
              item.id.trim().isNotEmpty &&
              _libraries.where((other) => other.id == item.id).length == 1,
        )
        .toList();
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
    final areas = _areas
        .map((d) => d.space)
        .whereType<LibbookAreaRecord>()
        .where(_validArea)
        .toList();
    if (areas.isEmpty) return null;
    return (areas.where((p) => p.id == _areaId).firstOrNull ?? areas.first).id;
  }
}
