import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/bridge/bridge_exceptions.dart';
import 'package:ubaa_app/src/bridge/live_bridge_dynamic_reads.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import 'task_business_fixture.dart';

void main() {
  test('历史卡只按条件重查，保留时间、路线和剩余次数，不发放可办理引用', () async {
    final h = TaskFixture();
    final bookCard = await h.task.refreshHistory(
      loans,
      current: () async => true,
    );
    expect(bookCard.resolvedRoute, direct);
    expect(bookCard.fetchedAtMs, isNotNull);
    expect(bookCard.rows.single.date, '2027-01-09');
    expect(bookCard.rows.single.remaining, 2);
    expect(bookCard.rows.single.reference, isNull);
    h.api.books = const BridgeLibraryLoans(entries: [], total: 0);
    final refreshed = await h.task.refreshHistory(
      loans,
      current: () async => true,
    );
    expect(refreshed.rows, isEmpty);
    expect(refreshed.coverage, BridgeTaskCoverage.complete);
    final venueCard = await h.task.refreshHistory(
      venues,
      current: () async => true,
    );
    expect(venueCard.resolvedRoute, vpn);
    expect(venueCard.rows.single.reference, isNull);
    expect(venueCard.rows.single.available, isTrue);
    expect(venueCard.rows.single.start?.rfc3339, '${day}T14:00:00+08:00');
    expect((await h.review(reserve, [venues])).review?.sameTarget, isFalse);
    expect(h.api.sent, isEmpty);
  });

  test('历史刷新不受理日历，撤权后丢弃已返回的借阅', () async {
    final h = TaskFixture();
    await expectLater(
      h.task.refreshHistory(exams, current: () async => true),
      throwsA(isA<AiException>()),
    );
    var active = true;
    h.api.readLoans = () async {
      active = false;
      return const BridgeLibraryLoansResult(
        data: BridgeLibraryLoans(entries: [book], total: 1),
        route: BridgeRouteDecision(
          resolvedRoute: direct,
          initialRoute: direct,
          network: BridgeNetworkState.campus,
          usedFallback: false,
        ),
      );
    };
    await expectLater(
      h.task.refreshHistory(loans, current: () async => active),
      throwsA(isA<AiException>()),
    );
    expect(h.api.sent, isEmpty);
  });

  test('普通页面沿用原入口与提交校验，未提供路线时不改为任务写入', () async {
    final h = TaskFixture();
    await h.libraryLoanRenew(const LibraryLoanRenewRequest(loanId: 'loan'));
    await expectLater(
      h.cgyySubmitReservation(formData([])),
      throwsA(isA<BackendException>()),
    );
    expect(h.api.ordinary, [WriteOperation.libraryLoanRenew]);
    await h.cgyySubmitReservation(
      formData([
        const CgyyReserveAction(
          venueSiteId: 7,
          reservationDate: day,
          spaceId: 12,
          timeId: 9,
          venueSpaceGroupId: null,
          timeOrdinal: 2,
          eligibility: ActionEligibility.allowed,
        ),
      ]),
    );
    expect(h.api.ordinary, [
      WriteOperation.libraryLoanRenew,
      WriteOperation.cgyySubmitReservation,
    ]);
    expect(h.api.sent, isEmpty);
  });

  test('同号重新打开日程服务后，旧复查结果不能交给后端', () async {
    final h = TaskFixture();
    final agenda = await h.openAgenda();
    expect((await h.review(todo, [])).review?.eligible, isTrue);
    await h.store.agendaService!.openAccount('a');
    expect((await h.submit(todo)).result?.outcome, BridgeTaskOutcome.notSent);
    expect(agenda.creates, 0);
  });

  test('普通页仍能按列表使用空借阅，任务保留账号、来源、总数和实际路线', () async {
    final h = TaskFixture();
    h.api.books = const BridgeLibraryLoans(entries: [], total: 1);
    final list =
        await h.client.fetchDynamicSlot(const LibraryLoansKey())
            as List<LibraryLoan>;
    expect(list, isEmpty);
    final read = list as OnlineLibraryLoans;
    expect(read.evidence.accountId, 'a');
    expect(read.evidence.origin, DataOrigin.online);
    expect(read.evidence.complete, isFalse);
    final result = (await h.read([loans])).reads.single;
    expect(result.loans?.total, 1);
    expect(result.coverage, BridgeTaskCoverage.partial);
    expect(result.resolvedRoute, direct);
    expect(result.fetchedAtMs, isNotNull);
  });

  test('考试和借阅并行，WebVPN 借阅受限不覆盖考试或伪造完整空集', () async {
    final h = TaskFixture();
    final started = Completer<void>();
    h.api.readLoans = () async {
      started.complete();
      throw const BackendException(
        UbaaErrorCode.unsupported,
        resolvedRoute: ConnectionMode.webvpn,
      );
    };
    var calendars = 0;
    final result = await h.read(
      [exams, loans],
      calendar: () async {
        calendars++;
        await started.future;
      },
    );
    expect(calendars, 1);
    expect(result.reads.single.id, loans.id);
    expect(result.reads.single.coverage, BridgeTaskCoverage.unsupported);
    expect(result.reads.single.loans, isNull);
    expect((await h.read([exams])).reads, isEmpty);
  });

  test('预检变化、路线不符或者失效都不能提交', () async {
    for (final change in ['次数', '路线', '撤销']) {
      final h = TaskFixture();
      await h.read([loans]);
      if (change == '次数') h.api.eligible = false;
      if (change == '路线') h.api.preflightRoute = vpn;
      final review = await h.review(renew, [loans]);
      if (change == '撤销') {
        expect(review.review?.eligible, isTrue);
        h.active = false;
      } else {
        expect(review.review?.eligible, isFalse);
      }
      await h.submit(renew);
      expect(h.api.sent, isEmpty);
    }
  });

  test('续借传原始基线，结果未知只查一次原路线，重复投递不再写', () async {
    final h = TaskFixture();
    await h.read([loans]);
    await h.review(renew, [loans]);
    h.api.failure = const BackendException(
      UbaaErrorCode.outcomeUnknown,
      resolvedRoute: ConnectionMode.direct,
    );
    final replies = await Future.wait([h.submit(renew), h.submit(renew)]);
    expect(h.api.sent.single, (direct, renew.loan));
    final result = replies
        .map((r) => r.result)
        .whereType<BridgeTaskResult>()
        .single;
    expect(result.outcome, BridgeTaskOutcome.unknown);
    expect(result.errorCode, BridgeErrorCode.outcomeUnknown);
    expect(result.resolvedRoute, direct);
    expect((await h.check(renew)).check?.loans?.data, h.api.books);
    expect(h.api.pinned, [direct]);
  });

  test('请求超时、断网或响应无法解析均不足以证明未发送', () async {
    for (final code in [
      UbaaErrorCode.timeout,
      UbaaErrorCode.networkError,
      UbaaErrorCode.parseError,
    ]) {
      final h = TaskFixture();
      await h.read([loans]);
      await h.review(renew, [loans]);
      h.api.failure = BackendException(
        code,
        resolvedRoute: ConnectionMode.direct,
        retryable: true,
      );
      final result = (await h.submit(renew)).result!;
      expect(result.outcome, BridgeTaskOutcome.unknown);
      expect(result.errorCode?.name, code.name);
      expect(result.resolvedRoute, direct);
      await h.check(renew);
      expect(h.api.pinned, [direct]);
      expect(h.api.sent, hasLength(1));
    }
  });

  test('认证只在写入外请求，学校拒绝和写后失联分开交付', () async {
    final h = TaskFixture();
    h.api.readLoans = () async =>
        throw const BackendException(UbaaErrorCode.authenticationRequired);
    expect((await h.read([loans])).kind, BridgeTaskReplyKind.authenticate);
    for (final failure in [
      UbaaErrorCode.businessRejected,
      UbaaErrorCode.authenticationRequired,
    ]) {
      final run = TaskFixture();
      await run.read([loans]);
      await run.review(renew, [loans]);
      run.api.failure = BackendException(
        failure,
        resolvedRoute: ConnectionMode.direct,
      );
      final reply = await run.submit(renew);
      expect(reply.kind, BridgeTaskReplyKind.result);
      expect(
        reply.result?.outcome,
        failure == UbaaErrorCode.businessRejected
            ? BridgeTaskOutcome.rejected
            : BridgeTaskOutcome.notSent,
      );
    }
  });

  test('杭州组合不调用北京接口，原杭州订单核对固定路线', () async {
    final h = TaskFixture();
    h.store.accountScopeSnapshot = const AccountScope(
      detectedCampus: CampusArea.hangzhou,
    );
    expect(
      (await h.read([venues])).reads.single.coverage,
      BridgeTaskCoverage.unsupported,
    );
    expect(h.api.sites, 0);
    await readPinnedOrders(h.api, const CgyyOrdersKey(hangzhou: true), direct);
    expect(h.api.hangzhou, [direct]);
  });

  test('表单退出、替换动作、重查后时段失效均不写；只在填完之后刷新日历', () async {
    for (final change in ['退出', '替换', '失效']) {
      final h = TaskFixture();
      final row = (await h.read([venues])).reads.single.venues.single;
      expect(row.targets, [target]);
      expect(row.start.rfc3339, '${day}T14:00:00+08:00');
      h.form = (input) async {
        if (change == '退出') return null;
        if (change == '失效') h.api.available = false;
        return formData(change == '替换' ? [] : input.actions);
      };
      final reply = await h.review(reserve, [venues, free]);
      if (change == '退出') {
        expect(reply.kind, BridgeTaskReplyKind.cancel);
      } else {
        expect(reply.review?.eligible, isFalse);
      }
      expect(h.calendars, change == '失效' ? 1 : 0);
      await h.submit(reserve);
      expect(h.api.sent, isEmpty);
    }
  });

  test('中断只关闭当前表单，迟到的表单不能发起复查', () async {
    final h = TaskFixture();
    await h.read([venues]);
    final open = Completer<AiVenueForm>();
    final answer = Completer<CgyySubmitInput?>();
    h.form = (input) {
      open.complete(input);
      return answer.future;
    };
    final pending = h.review(reserve, [venues, free]);
    final input = await open.future;
    h.active = false;
    h.task.dismiss();
    h.task.dismiss();
    answer.complete(formData(input.actions));
    expect((await pending).kind, BridgeTaskReplyKind.interrupted);
    expect(h.dismissed, 1);
    expect(h.calendars, 0);
    expect(h.api.sites, 1);
  });

  test('北京按 WebVPN 提交，收据与详情分开交付；缺号不猜，错号不采信', () async {
    for (final id in [null, 41, 42]) {
      final h = TaskFixture();
      await h.read([venues]);
      h.api.receipt = id;
      h.form = (input) async {
        expect(h.calendars, 0);
        expect(input.route, ConnectionMode.webvpn);
        return formData(input.actions);
      };
      expect(
        (await h.review(reserve, [venues, free])).review?.eligible,
        isTrue,
      );
      final result = (await h.submit(reserve)).result!;
      expect(h.api.sent.single.$1, vpn);
      final dto = h.api.sent.single.$2 as BridgeCgyySubmitReservationRequest;
      expect(dto.theme, '合成主题');
      expect(dto.selections.single.timeId, target.timeId);
      expect(result.outcome, BridgeTaskOutcome.submitted);
      expect(result.cgyyReceipt?.orderId, id);
      expect(h.api.pinned, isEmpty);
      final detail = (await h.check(booking(id))).check!;
      expect(h.api.pinned, [vpn]);
      expect(h.api.details, id == null ? [] : [id]);
      if (id == null) expect(h.cards.single.unknown, isTrue);
      expect(detail.order?.data.id, id == 41 ? 41 : null);
      expect(h.calendars, 1);
    }
  });

  test('预约和待办分别只消费一次复查，失联后仅查列表，不认同名订单', () async {
    for (final lost in [false, true]) {
      final h = TaskFixture();
      final agenda = await h.openAgenda();
      h.api.receipt = 41;
      if (lost) {
        h.api.failure = const BackendException(
          UbaaErrorCode.timeout,
          resolvedRoute: ConnectionMode.webvpn,
        );
      }
      await h.read([venues, free]);
      await h.review(reserve, [venues, free]);
      final receipt = (await h.submit(reserve)).result!;
      expect((await h.submit(reserve)).kind, BridgeTaskReplyKind.interrupted);
      expect(h.api.sent, hasLength(1));
      final check = await h.check(booking(receipt.cgyyReceipt?.orderId));
      expect(h.api.pinned, [vpn]);
      expect(h.calendars, 2);
      if (lost) {
        expect(receipt.outcome, BridgeTaskOutcome.unknown);
        expect(check.check?.order, isNull);
        expect(h.api.details, isEmpty);
        expect(agenda.creates, 0);
        continue;
      }
      expect(check.check?.order?.data.id, 41);
      final action = linkedTodo(41);
      await h.review(action, []);
      expect(
        (await h.submit(action)).result?.agendaItem?.content,
        todo.content,
      );
      await h.submit(action);
      expect(agenda.creates, 1);
    }
  });

  test('日程使用 Rust 给定时间，仅提交时创建，读取实际事项后回执', () async {
    final h = TaskFixture();
    final agenda = await h.openAgenda();
    await h.review(todo, []);
    expect(agenda.creates, 0);
    final result = (await h.submit(todo)).result!;
    expect(result.agendaItem?.content.due, todo.content!.due);
    expect(result.outcome, BridgeTaskOutcome.created);
    expect(agenda.reads, [itemId]);
    await h.submit(todo);
    expect(agenda.creates, 1);
  });

  test('固定路线借阅读回缺页、路线不符或原账号换代均不交付', () async {
    final h = TaskFixture();
    h.api.pinnedOverride = vpn;
    expect((await h.check(renew)).check?.loans, isNull);
    h.api.pinnedOverride = null;
    h.api.books = const BridgeLibraryLoans(entries: [book], total: 2);
    expect((await h.check(renew)).check?.loans, isNull);
    h.store.attachClient(h.client, accountId: 'a');
    expect((await h.check(renew)).kind, BridgeTaskReplyKind.interrupted);
    expect(h.api.pinned, [direct, direct]);
  });

  test('只拼同房间首尾相接的两段，不能把中间空隙算成可预约', () async {
    for (final start in ['15:00', '15:10']) {
      final h = TaskFixture();
      h.api.secondStart = start;
      final rows = (await h.read([venues])).reads.single.venues;
      expect(rows.where((r) => r.targets.length == 1), hasLength(2));
      final combined = rows.where((r) => r.targets.length == 2);
      if (start == '15:00') {
        expect(combined.single.targets.map((a) => a.timeId), [9, 10]);
        expect(combined.single.end.rfc3339, '${day}T16:00:00+08:00');
      } else {
        expect(combined, isEmpty);
      }
    }
  });

  test('管理员占用说明仅转为受限标记，复查时新增限制也停止预约', () async {
    final h = TaskFixture();
    await h.read([venues]);
    h.api.remark = '合成占用说明';
    final result = await h.review(reserve, [venues]);
    expect(result.review?.eligible, isFalse);
    await h.submit(reserve);
    expect(h.api.sent, isEmpty);
    h.api.secondStart = '15:00';
    final rows = (await h.read([venues])).reads.single.venues;
    for (final row in rows) {
      expect(row.levels.join(' · '), isNot(contains(h.api.remark!)));
      expect(row.restriction, row.targets.contains(target) ? '受限' : null);
    }
  });

  test('日程只接续本轮已核对的原订单，不能把事项复查结果用于另一单', () async {
    final h = TaskFixture();
    final agenda = await h.openAgenda();
    expect((await h.review(event, [])).review?.sameTarget, isFalse);
    await h.check(booking(41));
    expect((await h.review(linkedTodo(41), [])).review?.eligible, isTrue);
    expect(
      (await h.submit(linkedTodo(42))).kind,
      BridgeTaskReplyKind.interrupted,
    );
    await h.submit(linkedTodo(41));
    expect(agenda.creates, 0);
  });

  test('加入日程按原订单号查重，隐藏、改名仍然算同一项', () async {
    final h = TaskFixture();
    final agenda = await h.openAgenda();
    await h.check(booking(41));
    final result = await h.review(event, []);
    expect(result.review?.alreadyExists, isTrue);
    expect(agenda.queries.single.route, ConnectionMode.webvpn);
    expect(agenda.queries.single.includeHidden, isTrue);
    await h.submit(event);
    expect(agenda.creates, 0);
  });

  test('事项创建后无法回读不宣告成功，不重建', () async {
    final h = TaskFixture();
    final agenda = await h.openAgenda();
    agenda.missing = true;
    await h.review(todo, []);
    final result = (await h.submit(todo)).result!;
    expect(result.outcome, BridgeTaskOutcome.unknown);
    expect(result.agendaItem, isNull);
    await h.submit(todo);
    expect(agenda.creates, 1);
  });
}
