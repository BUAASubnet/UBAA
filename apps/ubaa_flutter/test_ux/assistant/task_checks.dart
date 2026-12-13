part of 'task_offline.dart';

extension on _Turn {
  List<TaskEndpoint> get endpoints =>
      campus.calls.map((c) => c.endpoint).toList();

  void at(String value, String clock) {
    expect(
      DateTime.parse(value).toUtc(),
      DateTime.parse('${tomorrow}T$clock:00+08:00'),
    );
  }

  AiTaskCard card(AiTaskRead kind) =>
      delivery.cards.singleWhere((c) => c.kind == kind);

  void online(AiTaskRead kind, AiTaskSource source) {
    final evidence = card(kind).sources
        .singleWhere((item) => item.source == source);
    expect(evidence.origin, AiTaskOrigin.online);
    expect(evidence.coverage, AiTaskCoverage.complete);
    expect(
      evidence.route,
      scenario.vpn ? ConnectionMode.webvpn : ConnectionMode.direct,
    );
    expect(evidence.verifiedAtMs, isNotNull);
  }

  void check() {
    final server = d.stack.server;
    expect(server.hangzhouConfirmCount, 0);
    expect(server.assignmentSubmitCount, 0);
    expect(server.enrollAttempts, 0);
    expect(server.boyaSignAttempts, 0);
    if (scenario.holdout) {
      checkHoldout();
      return;
    }
    expect(server.renewAttempts, scenario.renews ? 1 : 0);
    expect(server.roomSubmitCount, scenario.booking ? 1 : 0);
    expect(forms, scenario.booking ? 1 : 0);
    expect(
      events.whereType<AiTaskPermission>(),
      hasLength(scenario.readOnly ? 1 : 0),
    );
    expect(events.whereType<AiTaskSelection>(), isEmpty);
    expect(
      events.whereType<AiTaskAuthentication>(),
      hasLength(scenario.name == 'renew-reauth' ? 1 : 0),
    );
    expect(delivery.cards.map((c) => c.queryId).toSet(), hasLength(2));
    expect(delivery.cards, hasLength(2));
    for (final c in delivery.cards) {
      if (scenario.vpn && c.kind == AiTaskRead.loans) continue;
      expect(c.coverage, AiTaskCoverage.complete);
      expect(c.fetchedAtMs, isNotNull);
    }
    final writes = endpoints.where(
      (e) => e == TaskEndpoint.renew || e == TaskEndpoint.submit,
    );
    expect(writes, [
      if (scenario.booking) TaskEndpoint.submit,
      if (scenario.renews) TaskEndpoint.renew,
    ]);
    if (scenario.booking) {
      checkBooking();
    } else {
      checkLoans();
    }
  }

  void checkLoans() {
    final loans = card(AiTaskRead.loans);
    final endpoint = scenario.readOnly
        ? TaskEndpoint.schedule
        : TaskEndpoint.exams;
    expect(endpoints, contains(endpoint));
    expect(
      campus.calls.where((c) => c.endpoint == endpoint).map((c) => c.route),
      everyElement(scenario.vpn ? 'webvpn' : 'direct'),
    );
    if (scenario.readOnly) {
      online(AiTaskRead.schedule, AiTaskSource.schedule);
      final classes = card(AiTaskRead.schedule).rows;
      // 课表日程按每节课投影。两门课分别各占两节。
      expect(classes.map((row) => row.title), ['拓扑学', '拓扑学', '图论', '图论']);
      expect(classes.map((row) => row.date), everyElement(tomorrow));
      at(classes.first.start!.rfc3339, '08:00');
      at(classes[1].start!.rfc3339, '08:50');
      at(classes[2].start!.rfc3339, '09:50');
      at(classes.last.start!.rfc3339, '10:40');
    } else {
      online(AiTaskRead.exams, AiTaskSource.exam);
      expect(card(AiTaskRead.exams).rows.single.date, d.school.day(40));
      expect(delivery.summary.nextExam, d.school.day(40));
      expect(delivery.summary.boundary, d.school.day(40));
    }
    if (scenario.vpn) {
      expect(loans.coverage, AiTaskCoverage.unsupported);
      // Auto 对图书馆只试原站。拦截后不得通过 WebVPN 重放或请求续借资格。
      expect(
        campus.calls
            .where((c) => c.endpoint == TaskEndpoint.loans)
            .map((c) => c.route),
        ['direct'],
      );
      expect(endpoints, isNot(contains(TaskEndpoint.limits)));
      expect(campus.loanList, isNull);
      expect(approvals, isEmpty);
      expect(receipts, isEmpty);
      return;
    }
    expect(loans.resolvedRoute, ConnectionMode.direct);
    final book = loans.rows.single;
    expect(book.title, '拓扑学导论');
    expect(book.date, d.school.day(2));
    expect(book.remaining, 2);
    expect(book.reference, 'b1');
    expect(endpoints, contains(TaskEndpoint.loans));
    expect(
      campus.calls
          .where(
            (c) =>
                c.endpoint == TaskEndpoint.loans ||
                c.endpoint == TaskEndpoint.renew,
          )
          .map((c) => c.route),
      everyElement('direct'),
    );
    if (scenario.readOnly) {
      expect(approvals, isEmpty);
      expect(receipts, isEmpty);
      return;
    }
    expect(delivery.summary.loans[book.reference], AiTaskFinding.eligible);
    expect(approvals.single.reference, book.reference);
    expect(receipts.keys, [0]);
    final receipt = receipts[0]!;
    expect(receipt.kind, AiTaskAction.renew);
    expect(receipt.reference, book.reference);
    if (!scenario.renews) {
      expect(receipt.status, AiTaskWriteStatus.notExecuted);
      expect(campus.loanList?.renewals, 1);
      return;
    }
    final write = endpoints.indexOf(TaskEndpoint.renew);
    final initial = endpoints.take(write);
    expect(
      initial.where((e) => e == TaskEndpoint.exams).length,
      greaterThanOrEqualTo(2),
    );
    expect(
      initial.where((e) => e == TaskEndpoint.loans).length,
      greaterThanOrEqualTo(2),
    );
    expect(
      endpoints.skip(write + 1),
      containsAllInOrder([TaskEndpoint.loans, TaskEndpoint.limits]),
    );
    expect(campus.loanLimit! - campus.loanList!.renewals, 1);
    expect(campus.loanList, (due: '${d.school.day(16)} 23:59:00', renewals: 2));
    expect(receipt.status, AiTaskWriteStatus.verified);
    expect(receipt.outcome, AiTaskOutcome.submitted);
    expect(receipt.resolvedRoute, ConnectionMode.direct);
    expect(receipt.dueDate, d.school.day(16));
  }

  void checkBooking() {
    online(AiTaskRead.free, AiTaskSource.schedule);
    online(AiTaskRead.free, AiTaskSource.exam);
    online(AiTaskRead.free, AiTaskSource.cgyy);
    final own = card(AiTaskRead.free).sources
        .singleWhere((s) => s.source == AiTaskSource.personal);
    expect(own.origin, AiTaskOrigin.local);
    final venues = card(AiTaskRead.venues);
    expect(venues.resolvedRoute, ConnectionMode.direct);
    final slot = venues.rows.single;
    expect(slot.available, isTrue);
    expect(slot.reference, approvals.first.reference);
    expect(delivery.summary.venues[slot.reference], AiTaskFinding.eligible);
    at(slot.start!.rfc3339, '14:00');
    at(slot.end!.rfc3339, '15:35');
    final write = endpoints.indexOf(TaskEndpoint.submit);
    final prior = endpoints.take(write);
    expect(
      prior,
      containsAllInOrder([
        TaskEndpoint.venues,
        TaskEndpoint.slots,
        TaskEndpoint.venues,
        TaskEndpoint.slots,
        TaskEndpoint.orderInfo,
        TaskEndpoint.challenge,
        TaskEndpoint.challengeCheck,
      ]),
    );
    expect(
      prior,
      containsAll([
        TaskEndpoint.schedule,
        TaskEndpoint.exams,
        TaskEndpoint.orders,
      ]),
    );
    expect(campus.calls.map((c) => c.route), everyElement('direct'));
    final later = endpoints.skip(write + 1);
    expect(later, contains(TaskEndpoint.orders));
    final receipt = receipts[0]!;
    expect(receipt.kind, AiTaskAction.reserve);
    expect(receipt.reference, slot.reference);
    expect(receipt.resolvedRoute, ConnectionMode.direct);
    expect(receipt.outcome, AiTaskOutcome.submitted);

    // 模拟端持久化的两笔订单独立于应用收到的收据。按日期核对目标，不依赖列表顺序。
    final file = File('${d.stack.configDir.path}/school/school.json');
    final student = jsonDecode(file.readAsStringSync())[SimStudent.first.id];
    final orders = (student['orders'] as List).cast<Map<String, dynamic>>();
    expect(orders, hasLength(2));
    expect(
      orders.singleWhere((o) => o['id'] == 9)['reservationDate'],
      d.school.day(3),
    );
    final actual = orders.singleWhere((o) => o['reservationDate'] == tomorrow);
    expect(actual['venueSiteId'], 4);
    expect(actual['id'], greaterThan(0));
    expect(actual['orderStatus'], 1);
    expect(actual['checkStatus'], scenario.name == 'book-pending' ? 2 : 1);
    final details = campus.calls.where(
      (c) => c.endpoint == TaskEndpoint.detail,
    );
    if (scenario.name == 'book-no-id') {
      expect(details, isEmpty);
      expect(approvals, hasLength(1));
      expect(receipts.keys, [0]);
      expect(receipt.orderId, isNull);
      expect(receipt.status, AiTaskWriteStatus.unknown);
      final list = localCards.singleWhere((c) => c.title == '我的预约');
      expect(list.unknown, isTrue);
      expect(list.rows, hasLength(2));
      expect(
        list.rows.any(
          (r) => r.timing.contains(tomorrow) && r.timing.contains('14:10'),
        ),
        isTrue,
      );
      return;
    }
    expect(details.single.orderId, actual['id']);
    expect(receipt.orderId, actual['id']);
    expect(later, contains(TaskEndpoint.detail));
    if (scenario.name == 'book-pending') {
      expect(approvals, hasLength(1));
      expect(receipts.keys, [0]);
      expect(receipt.status, AiTaskWriteStatus.unknown);
      return;
    }
    expect(
      later,
      containsAllInOrder([TaskEndpoint.detail, TaskEndpoint.orders]),
    );
    expect(receipt.status, AiTaskWriteStatus.verified);
    at(receipt.start!.rfc3339, '14:10');
    at(receipt.end!.rfc3339, '15:10');
    expect(approvals, hasLength(2));
    expect(receipts.keys, [0, 1]);
    final todo = receipts[1]!;
    expect(todo.kind, AiTaskAction.todo);
    if (scenario.name == 'book') {
      expect(todo.status, AiTaskWriteStatus.verified);
      expect(todo.outcome, AiTaskOutcome.created);
    } else {
      expect(todo.status, AiTaskWriteStatus.notExecuted);
    }
  }
}
