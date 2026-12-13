part of '../../task_business.dart';

extension on TaskBusiness {
  Future<BridgeTaskResult> _submitSchool(
    _Reviewed ready,
    BusinessCurrent current,
  ) async {
    final writes = business!.writes;
    final action = ready.action;
    final route = fromConnectionMode(action.expectedRoute!);
    final loan = action.loan;
    try {
      final result = action.kind == BridgeTaskActionKind.renew
          ? await writes.libraryLoanRenew(
              LibraryLoanRenewRequest(
                loanId: loan!.loanId,
                dueDate: loan.dueDate,
                renewTimes: loan.renewTimes,
                canRenewTimes: loan.canRenewTimes,
              ),
              expectedRoute: route,
            )
          : await writes.cgyySubmitReservation(
              ready.input!,
              expectedRoute: route,
            );
      final actual = result.resolvedRoute;
      final receipt = result.cgyyReceipt;
      return BridgeTaskResult(
        outcome: result.success && actual == route
            ? BridgeTaskOutcome.submitted
            : result.issue?.code == UbaaErrorCode.businessRejected
            ? BridgeTaskOutcome.rejected
            : BridgeTaskOutcome.unknown,
        resolvedRoute: actual == null ? null : toConnectionMode(actual),
        errorCode: result.success
            ? null
            : BridgeErrorCode.values.asNameMap()[result.issue?.code.name],
        cgyyReceipt: receipt == null || receipt.orderId <= 0
            ? null
            : BridgeCgyyReservationReceipt(
                orderId: receipt.orderId,
                venueSiteId: receipt.venueSiteId,
                reservationDate: receipt.reservationDate,
                orderStatus: receipt.orderStatus,
              ),
      );
    } on BackendException catch (e) {
      final outcome = _outcome(e.code);
      final actual = e.resolvedRoute;
      final reason = e.libraryLoanRejectionReason;
      if (outcome == BridgeTaskOutcome.rejected &&
          reason != null &&
          await current()) {
        tools?.onCard(
          AiToolCard(
            title: '学校未接受续借',
            range: '',
            rows: const [],
            coverage: const [],
            unknown: false,
            note: reason,
          ),
        );
      }
      return BridgeTaskResult(
        outcome: outcome,
        resolvedRoute: actual == null ? null : toConnectionMode(actual),
        errorCode: e.captchaRequired
            ? BridgeErrorCode.captchaRequired
            : e.clientDisposed
            ? BridgeErrorCode.clientDisposed
            : e.accountMismatch
            ? BridgeErrorCode.cacheIdentityMismatch
            : BridgeErrorCode.values.asNameMap()[e.code.name],
      );
    }
  }

  Future<BridgeTaskReply> _check(
    BridgeTaskAction action,
    BusinessCurrent current,
  ) async {
    final route = action.expectedRoute;
    if (route == null) return _unknownCheck;
    final client = _client;
    final BridgeTaskCheck check;
    switch (action.kind) {
      case BridgeTaskActionKind.renew:
        if (route != BridgeConnectionMode.direct) return _unknownCheck;
        final result = await client.libraryLoansOnRoute(route);
        if (result.pinnedRoute != route ||
            result.data.total != result.data.entries.length) {
          return _unknownCheck;
        }
        check = BridgeTaskCheck(loans: result);
      case BridgeTaskActionKind.reserve:
        final id = action.orderId;
        if (id == null || id <= 0) {
          final page = await client.cgyyOrdersOnRoute(
            route,
            const CgyyOrdersKey(),
          );
          if (page.pinnedRoute == route && await current()) _showOrders(page);
          return _unknownCheck;
        }
        final result = await client.cgyyOrderDetailOnRoute(route, id);
        if (!await current()) return _interrupted;
        final order = result.data;
        final target = action.targets.first;
        if (result.pinnedRoute != route ||
            order.id != id ||
            order.venueSiteId != target.venueSiteId ||
            order.reservationDate != target.reservationDate) {
          return _unknownCheck;
        }
        _checkedOrder = (
          id: id,
          route: fromConnectionMode(route),
          date: target.reservationDate,
        );
        check = BridgeTaskCheck(order: result);
      case BridgeTaskActionKind.event:
      case BridgeTaskActionKind.todo:
        return _unknownCheck;
    }
    return BridgeTaskReply(
      kind: BridgeTaskReplyKind.check,
      reads: const [],
      check: check,
    );
  }

  void _showOrders(BridgeCallerPinnedCgyyOrders page) {
    final data = bridgeMapCgyyOrdersResult(
      page.data,
      fromConnectionMode(page.pinnedRoute),
    );
    tools?.onCard(
      AiToolCard(
        title: '我的预约',
        range: '首页',
        unknown: true,
        note: '未取得本次订单编号，请在我的预约中核对。',
        coverage: const [],
        rows: [
          for (final item in presentations<CgyyOrderPresentation>(data))
            (
              title: item.siteName ?? '研讨室预约',
              location: item.venueSpaceName,
              timing: businessLabel([
                item.reservationStartDate,
                item.reservationEndDate,
              ]),
              source: item.statusText,
            ),
        ],
      ),
    );
  }
}

// 传输错误可能发生在请求发出后，不能用 retryable 判断是否送达。
BridgeTaskOutcome _outcome(UbaaErrorCode code) => switch (code) {
  UbaaErrorCode.businessRejected => BridgeTaskOutcome.rejected,
  UbaaErrorCode.invalidInput ||
  UbaaErrorCode.authenticationRequired ||
  UbaaErrorCode.invalidCredentials ||
  UbaaErrorCode.passwordRiskConfirmationFailed ||
  UbaaErrorCode.permissionDenied ||
  UbaaErrorCode.unsupported ||
  UbaaErrorCode.confirmationRequired ||
  UbaaErrorCode.intentExpired ||
  UbaaErrorCode.updateRequired => BridgeTaskOutcome.notSent,
  UbaaErrorCode.outcomeUnknown ||
  UbaaErrorCode.internalError ||
  UbaaErrorCode.operationConflict ||
  UbaaErrorCode.networkError ||
  UbaaErrorCode.timeout ||
  UbaaErrorCode.upstreamUnavailable ||
  UbaaErrorCode.businessUnavailable ||
  UbaaErrorCode.upstreamChanged ||
  UbaaErrorCode.parseError => BridgeTaskOutcome.unknown,
};
