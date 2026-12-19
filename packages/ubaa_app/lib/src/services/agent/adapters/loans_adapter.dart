import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../../bridge/bridge_exceptions.dart';
import '../../../bridge/live_bridge_adapter.dart';
import '../../../bridge/live_bridge_dynamic_reads.dart';
import '../../../store/resource_keys.dart';
import '../../../store/resource_store.dart';
import '../../../session/app_session_writes.dart';
import '../host_resources.dart';

BridgeAgentLoan _loan(LibraryLoan row) => BridgeAgentLoan(
  id: row.id,
  title: row.title,
  loanDate: row.loanDate,
  dueDate: row.dueDate,
  renewTimes: row.renewTimes,
  remaining: row.canRenewTimes,
  route: ConnectionMode.direct.name,
  overdue: switch (row.status) {
    LibraryLoanStatus.other => null,
    LibraryLoanStatus.overdue => true,
    LibraryLoanStatus.normal || LibraryLoanStatus.soon => false,
  },
);

final class AgentLoansAdapter {
  AgentLoansAdapter({
    required this.read,
    required this.prepare,
    required this.send,
  });
  final Future<List<BridgeAgentLoan>> Function(bool pinned) read;
  final Future<BridgeAgentLoan> Function(String) prepare;
  final Future<ActionResult> Function(LibraryLoanRenewRequest) send;

  factory AgentLoansAdapter.live(
    ResourceStore store,
    LiveBridgeSessionClient client,
    AppSessionWrites writes,
  ) {
    final owner = client.accountId;
    void current() {
      if (owner == null ||
          client.accountId != owner ||
          !identical(store.activeBridgeClient, client)) {
        throw const FormatException('借阅账号已变化');
      }
    }

    return AgentLoansAdapter(
      read: (pinned) async {
        current();
        if (!pinned) {
          const key = LibraryLoansKey();
          await store.refreshDynamicSlot<List<LibraryLoan>>(
            key,
            forceRefresh: true,
          );
          current();
          final slot = store.dynamicSlot<List<LibraryLoan>>(key).value;
          if (slot.issue case final issue?) throw issue;
          final rows = slot.data;
          if (rows is! OnlineLibraryLoans ||
              rows.evidence.accountId != owner ||
              !rows.evidence.complete ||
              rows.route != ConnectionMode.direct) {
            throw const FormatException('未取得当前账号的完整借阅列表');
          }
          return rows.map(_loan).toList();
        }
        final result = await client.libraryLoansOnRoute(
          BridgeConnectionMode.direct,
        );
        current();
        if (result.pinnedRoute != BridgeConnectionMode.direct ||
            result.data.total != result.data.entries.length) {
          throw const FormatException('借阅记录不完整');
        }
        return result.data.entries.map(bridgeLibraryLoan).map(_loan).toList();
      },
      prepare: (id) async {
        current();
        final checked = await client.preflightLibraryLoanRenew(id);
        current();
        if (checked.route.resolvedRoute != BridgeConnectionMode.direct) {
          throw const FormatException('续借路线已变化');
        }
        return _loan(bridgeLibraryLoan(checked.data));
      },
      send: (request) {
        current();
        return writes.libraryLoanRenew(
          request,
          expectedRoute: ConnectionMode.direct,
        );
      },
    );
  }

  Future<BridgeAgentReply> call(
    BridgeAgentHostCall call,
    AgentHostResourceStore resources,
    Future<bool> Function() valid,
  ) async {
    final request = call.campusRequest!;
    final loan = request.loan;
    if (loan != null && loan.route != ConnectionMode.direct.name) {
      throw const FormatException('原借阅路线不可用');
    }
    switch (call.kind) {
      case BridgeAgentHostKind.read:
        final rows = await read(loan != null);
        return BridgeAgentReply(kind: BridgeAgentReplyKind.read, loans: rows);
      case BridgeAgentHostKind.prepare:
        if (loan == null ||
            request.kind != BridgeCampusOperation.renew ||
            await prepare(loan.id) != loan ||
            !await valid()) {
          return const BridgeAgentReply(
            kind: BridgeAgentReplyKind.prepared,
            error: BridgeAgentHostError.ineligible,
          );
        }
        return BridgeAgentReply(
          kind: BridgeAgentReplyKind.prepared,
          campusPrepared: BridgeCampusPrepared(
            request: request,
            hostResourceToken: resources.put(loan),
            confirmation: BridgeAgentConfirmation(
              target: '${loan.title} · ${loan.dueDate}',
              conflicts: const [],
              consequence: '成功后消耗一次续借机会',
            ),
          ),
        );
      case BridgeAgentHostKind.submit:
        if (loan == null ||
            request.kind != BridgeCampusOperation.renew ||
            call.submitToken == null ||
            resources.take<BridgeAgentLoan>(call.hostResourceToken ?? '') !=
                loan ||
            !await valid()) {
          return _result(BridgeWriteOutcomeKind.rejected);
        }
        return _submit(loan, valid);
    }
  }

  Future<BridgeAgentReply> _submit(
    BridgeAgentLoan loan,
    Future<bool> Function() valid,
  ) async {
    try {
      final result = await send(
        LibraryLoanRenewRequest(
          loanId: loan.id,
          dueDate: loan.dueDate,
          renewTimes: loan.renewTimes,
          canRenewTimes: loan.remaining,
        ),
      );
      if (result.issue?.code == UbaaErrorCode.businessRejected) {
        return _result(BridgeWriteOutcomeKind.rejected);
      }
      if (result.resolvedRoute != ConnectionMode.direct || !await valid()) {
        return _result(BridgeWriteOutcomeKind.unknown);
      }
    } on BackendException catch (error) {
      if (error.code == UbaaErrorCode.businessRejected) {
        return _result(BridgeWriteOutcomeKind.rejected);
      }
      return _result(BridgeWriteOutcomeKind.unknown);
    }
    return BridgeAgentReply(
      kind: BridgeAgentReplyKind.submitted,
      renewalBaseline: loan,
      loans: await read(true),
    );
  }

  BridgeAgentReply _result(BridgeWriteOutcomeKind kind) => BridgeAgentReply(
    kind: BridgeAgentReplyKind.submitted,
    outcome: BridgeWriteOutcome(kind: kind),
  );
}
