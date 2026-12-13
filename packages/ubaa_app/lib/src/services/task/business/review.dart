part of '../../task_business.dart';

typedef _Reviewed = ({
  BigInt task,
  BridgeTaskAction action,
  CgyySubmitInput? input,
  AgendaService? agenda,
  int? generation,
});
const _changed = BridgeTaskReply(
  kind: BridgeTaskReplyKind.review,
  reads: [],
  review: BridgeTaskReview(
    sameTarget: false,
    eligible: false,
    alreadyExists: false,
  ),
);

_Venue? _findVenue(Iterable<_Venue> venues, BridgeTaskAction action) => venues
    .where(
      (v) =>
          toConnectionMode(v.route) == action.expectedRoute &&
          listEquals(v.row.targets, action.targets),
    )
    .singleOrNull;

extension on TaskBusiness {
  Future<BridgeTaskReply> _review(
    BridgeTaskNeed need,
    BusinessCurrent current,
    Future<void> Function() readCalendar,
  ) async {
    _reviewed = null;
    final action = need.action!;
    CgyySubmitInput? input;
    final original = _findVenue(_venues, action);
    if (action.kind == BridgeTaskActionKind.reserve) {
      if (original == null) return _changed;
      final data = await _form(original, current);
      if (!await current()) return _interrupted;
      if (data == null) {
        return const BridgeTaskReply(
          kind: BridgeTaskReplyKind.cancel,
          reads: [],
        );
      }
      if (data.actions.length != original.actions.length ||
          data.actions.indexed.any(
            (p) => !identical(p.$2, original.actions[p.$1]),
          )) {
        return _changed;
      }
      input = validateCgyySubmitInput(data);
    }
    final venues = <_Venue>[];
    final reads = await _batch(need.reads, current, readCalendar, venues);
    if (!await current()) return _interrupted;
    var exists = false;
    final eligible = reads.every(
      (r) => r.coverage == BridgeTaskCoverage.complete,
    );
    AgendaService? agenda;
    switch (action.kind) {
      case BridgeTaskActionKind.renew:
        if (!await _canRenew(action, reads)) return _changed;
      case BridgeTaskActionKind.reserve:
        final fresh = _findVenue(venues, action);
        if (original == null ||
            fresh == null ||
            input == null ||
            !listEquals(fresh.row.levels, original.row.levels) ||
            fresh.row.start != original.row.start ||
            fresh.row.end != original.row.end) {
          return _changed;
        }
        if (eligible) {
          final checked = await _client.preflightCgyyReservation(input);
          final first = input.actions.first;
          if (checked.route.resolvedRoute != action.expectedRoute ||
              checked.venueSiteId != first.venueSiteId ||
              checked.reservationDate != first.reservationDate ||
              !listEquals(checked.targets, action.targets)) {
            return _changed;
          }
        }
      case BridgeTaskActionKind.todo:
      case BridgeTaskActionKind.event:
        agenda = resources?.agendaService;
        if (agenda == null ||
            agenda.accountId == null ||
            action.content == null ||
            action.orderId != _checkedOrder?.id ||
            business != null && agenda.accountId != _client.accountId) {
          return _changed;
        }
        if (action.kind == BridgeTaskActionKind.event &&
            _checkedOrder != null) {
          exists = await _alreadyAdded(agenda);
        }
    }
    if (!await current()) return _interrupted;
    if (eligible && !exists) {
      _reviewed = (
        task: need.ticket.task,
        action: action,
        input: input,
        agenda: agenda,
        generation: agenda?.accountGeneration,
      );
    }
    return BridgeTaskReply(
      kind: BridgeTaskReplyKind.review,
      reads: reads,
      review: BridgeTaskReview(
        sameTarget: true,
        eligible: eligible,
        alreadyExists: exists,
      ),
    );
  }

  Future<bool> _canRenew(
    BridgeTaskAction action,
    List<BridgeTaskReadResult> reads,
  ) async {
    final loan = action.loan;
    if (loan == null || action.expectedRoute != BridgeConnectionMode.direct) {
      return false;
    }
    final fresh = reads.where((r) => r.loans != null).singleOrNull;
    final entry = fresh?.loans?.entries
        .where((v) => v.id == loan.loanId)
        .singleOrNull;
    if (fresh?.resolvedRoute != action.expectedRoute ||
        fresh?.coverage != BridgeTaskCoverage.complete ||
        !_sameLoan(entry, loan)) {
      return false;
    }
    final checked = await _client.preflightLibraryLoanRenew(loan.loanId);
    return checked.route.resolvedRoute == action.expectedRoute &&
        _sameLoan(checked.data, loan) &&
        (checked.data.canRenewTimes ?? 0) > 0;
  }

  Future<CgyySubmitInput?> _form(_Venue venue, BusinessCurrent current) async {
    final dialog = tools?.business ?? tools?.onBusiness?.call();
    final form = dialog?.venue;
    if (form == null) throw const AiException('当前设备无法填写预约表');
    _dialog = dialog;
    try {
      final row = venue.row;
      final result = await form((
        actions: venue.actions,
        route: venue.route,
        label: businessLabel([
          ...row.levels,
          venue.actions.first.reservationDate,
          '${row.start.rfc3339.substring(11, 16)}–${row.end.rfc3339.substring(11, 16)}',
        ]),
        purposes: (refresh) async {
          if (!await current() || !identical(_dialog, dialog)) {
            throw const AiException('任务已停止');
          }
          final value = await business!.writes.fetchCgyyPurposes(
            forceRefresh: refresh,
          );
          if (!await current() || !identical(_dialog, dialog)) {
            throw const AiException('任务已停止');
          }
          return value;
        },
      ));
      if (!identical(_dialog, dialog)) throw const AiException('表单已关闭');
      return result;
    } finally {
      _dialog = null;
    }
  }

  Future<BridgeTaskReply> _submit(
    BridgeTaskNeed need,
    BusinessCurrent current,
  ) async {
    final ready = _reviewed;
    _reviewed = null;
    final action = need.action!;
    if (ready == null ||
        ready.task != need.ticket.task ||
        !_sameAction(ready.action, action) ||
        !await current()) {
      return _interrupted;
    }
    final result = switch (action.kind) {
      BridgeTaskActionKind.renew ||
      BridgeTaskActionKind.reserve => await _submitSchool(ready, current),
      BridgeTaskActionKind.todo ||
      BridgeTaskActionKind.event => await _create(ready, current),
    };
    return BridgeTaskReply(
      kind: BridgeTaskReplyKind.result,
      reads: const [],
      result: result,
    );
  }
}

bool _sameLoan(BridgeLibraryLoan? value, BridgeLibraryLoanRenewRequest loan) =>
    value != null &&
    (value.id, value.dueDate, value.renewTimes, value.canRenewTimes) ==
        (loan.loanId, loan.dueDate, loan.renewTimes, loan.canRenewTimes);

bool _sameAction(BridgeTaskAction a, BridgeTaskAction b) =>
    a.kind == b.kind &&
    a.reference == b.reference &&
    a.expectedRoute == b.expectedRoute &&
    a.orderId == b.orderId &&
    a.loan == b.loan &&
    a.content == b.content &&
    listEquals(a.targets, b.targets);
