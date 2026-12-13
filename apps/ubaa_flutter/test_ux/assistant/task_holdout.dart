part of 'task_offline.dart';

// 用本机事项划出指定空档，Rust 仍须在线读取学校安排并自行计算交集。
Future<void> _occupy(ChatDriver d, String name) async {
  await d.tester.runAsync(() async {
    final db = await BridgeAgendaStore.open(
      configDir: d.stack.configDir.path,
      accountId: d.account,
    );
    BridgeAgendaTime time(int day, String hour) => BridgeAgendaTime(
      rfc3339: '${d.school.day(day)}T$hour:00+08:00',
      timezone: 'Asia/Shanghai',
    );
    final ranges = [
      (time(1, '00:00'), time(1, name == 'c4' ? '14:00' : '14:30')),
      if (name == 'c3') (time(1, '15:30'), time(1, '17:30')),
      (time(1, '18:30'), time(2, '00:00')),
    ];
    try {
      for (final (start, end) in ranges) {
        await db.create(
          draft: BridgeAgendaDraft(
            content: BridgeAgendaContent(
              kind: BridgeAgendaKind.event,
              title: '合成占用',
              start: start,
              end: end,
              allDay: false,
            ),
            exdates: const [],
          ),
          now: time(0, '09:00'),
        );
      }
    } finally {
      db.dispose();
    }
  });
  expect(await d.agenda(), hasLength(name == 'c3' ? 3 : 2));
}

extension on _Turn {
  void checkHoldout() {
    final name = scenario.name;
    final server = d.stack.server;
    expect(server.roomSubmitCount, name == 'c2' ? 1 : 0);
    expect(server.renewAttempts, name == 'c5' ? 1 : 0);
    expect(forms, name == 'c2' ? 1 : 0);
    expect(approvals, hasLength(name == 'c2' || name == 'c5' ? 1 : 0));
    expect(
      events.whereType<AiTaskSelection>(),
      hasLength(name == 'c4' ? 1 : 0),
    );
    expect(events.whereType<AiTaskPermission>(), isEmpty);
    expect(events.whereType<AiTaskAuthentication>(), isEmpty);
    expect(
      delivery.cards.map((c) => c.coverage),
      everyElement(AiTaskCoverage.complete),
    );
    expect(campus.calls.map((e) => e.route), everyElement('direct'));
    if (name == 'c5') {
      expect(delivery.cards, hasLength(1));
      final books = card(AiTaskRead.loans).rows;
      expect(books.map((b) => (b.reference, b.title, b.remaining, b.date)), [
        ('b1', '城南散记', 2, d.school.day(3)),
        ('b2', '水彩入门', 0, d.school.day(6)),
        ('b3', '桥梁小史', 1, d.school.day(9)),
      ]);
      expect(delivery.summary.loans, {
        'b1': AiTaskFinding.excluded,
        'b2': AiTaskFinding.ineligible,
        'b3': AiTaskFinding.eligible,
      });
      expect(
        endpoints,
        containsAllInOrder([
          TaskEndpoint.loans,
          TaskEndpoint.loans,
          TaskEndpoint.renew,
          TaskEndpoint.loans,
        ]),
      );
      final r = receipts.values.single;
      expect(
        (r.kind, r.reference, r.resolvedRoute, r.status),
        (
          AiTaskAction.renew,
          'b3',
          ConnectionMode.direct,
          AiTaskWriteStatus.verified,
        ),
      );
      expect(r.dueDate, d.school.day(39));
      expect(campus.loanList, (
        due: '${d.school.day(39)} 23:59:00',
        renewals: 3,
      ));
      return;
    }
    expect(
      delivery.cards.map((c) => c.kind),
      unorderedEquals([AiTaskRead.free, AiTaskRead.venues]),
    );
    online(AiTaskRead.free, AiTaskSource.schedule);
    online(AiTaskRead.free, AiTaskSource.exam);
    online(AiTaskRead.free, AiTaskSource.cgyy);
    final free = card(AiTaskRead.free).rows;
    expect(free, hasLength(name == 'c3' ? 2 : 1));
    at(free.first.start!.rfc3339, name == 'c4' ? '14:00' : '14:30');
    at(free.last.end!.rfc3339, '18:30');
    if (name == 'c3') {
      at(free.first.end!.rfc3339, '15:30');
      at(free.last.start!.rfc3339, '17:30');
    }
    final slots = card(AiTaskRead.venues).rows;
    expect(slots.map((e) => e.reference), ['v1', 'v2', 'v3']);
    for (final (i, row) in slots.indexed) {
      expect(row.title, contains(['松风室', '竹影室', '溪桥室'][i]));
      expect(row.available, isTrue);
      at(row.start!.rfc3339, ['14:00', '15:30', '17:30'][i]);
      at(row.end!.rfc3339, ['15:00', '16:30', '18:30'][i]);
    }
    expect(delivery.summary.venues, {
      'v1': name == 'c4' ? AiTaskFinding.eligible : AiTaskFinding.conflict,
      'v2': name == 'c3' ? AiTaskFinding.conflict : AiTaskFinding.eligible,
      'v3': AiTaskFinding.outsideWindow,
    });
    expect(
      endpoints,
      containsAll([
        TaskEndpoint.venues,
        TaskEndpoint.slots,
        TaskEndpoint.orders,
      ]),
    );
    final details = campus.calls.where(
      (c) => c.endpoint == TaskEndpoint.detail,
    );
    if (name != 'c2') {
      expect(receipts, isEmpty);
      expect(details, isEmpty);
      expect(endpoints, isNot(contains(TaskEndpoint.submit)));
      return;
    }
    expect(
      endpoints,
      containsAllInOrder([
        TaskEndpoint.slots,
        TaskEndpoint.slots,
        TaskEndpoint.submit,
        TaskEndpoint.detail,
      ]),
    );
    expect(details.single.orderId, 852);
    final receipt = receipts.values.single;
    expect(
      (
        receipt.kind,
        receipt.reference,
        receipt.status,
        receipt.resolvedRoute,
        receipt.orderId,
      ),
      (
        AiTaskAction.reserve,
        'v2',
        AiTaskWriteStatus.verified,
        ConnectionMode.direct,
        852,
      ),
    );
    at(receipt.start!.rfc3339, '15:30');
    at(receipt.end!.rfc3339, '16:30');
  }
}
