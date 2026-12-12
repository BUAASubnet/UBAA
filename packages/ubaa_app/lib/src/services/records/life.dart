part of '../assistant_records.dart';

extension _Life on RecordRead {
  Future<void> profile() async {
    final data = await core(CoreSlotId.campusProfile, store.campusProfile);
    if (data == null) return;
    evidence(data.profileEvidence, store.campusProfile.staleTime);
    // 不使用 preferredName，它可能回退为登录标识。
    if (data.displayName case final name?
        when name != data.username &&
            name != data.schoolId &&
            name.trim().isNotEmpty) {
      add('姓名', name);
    }
    if (data.department case final department? when department.isNotEmpty) {
      add('院系', department);
    }
    if (rows.isEmpty) unavailable('现有资料没有可展示的姓名或院系。');
  }

  Future<void> metrics() async {
    final metrics = kind == BridgeRecordTopic.traffic
        ? null
        : await core(CoreSlotId.campusMetrics, store.campusMetrics);
    if (kind == BridgeRecordTopic.cloudSpace) {
      final space = metrics?.cloudStorageRemaining;
      if (space is CampusMetricValue<CampusAmount>) {
        observe(space.fetchedAt, store.campusMetrics.staleTime);
        add('云盘剩余容量', _amount(space.value));
      } else {
        unavailable('未能读取云盘容量。');
      }
      return;
    }
    if (kind == BridgeRecordTopic.mail || kind == BridgeRecordTopic.loanCount) {
      final count = kind == BridgeRecordTopic.loanCount;
      final mail = count ? metrics?.borrowedBooks : metrics?.unreadMail;
      if (mail is CampusMetricValue<int>) {
        observe(mail.fetchedAt, store.campusMetrics.staleTime);
        add(
          count ? '在借数量' : '未读邮件',
          count ? '${mail.value} 本' : '${mail.value} 封',
        );
      } else {
        unavailable('未能读取数量。');
      }
      return;
    }
    final card = kind == BridgeRecordTopic.card;
    final amount = card ? metrics?.cardBalance : metrics?.networkBalance;
    if (amount is CampusMetricValue<CampusAmount>) {
      observe(amount.fetchedAt, store.campusMetrics.staleTime);
      add(card ? '校园卡余额' : '网络余额', _amount(amount.value));
    } else if (card) {
      unavailable('未能读取校园卡余额。');
    } else if (kind != BridgeRecordTopic.traffic) {
      partial = true;
      coverage.add('网络余额不可用');
    }
    if (card || kind == BridgeRecordTopic.networkBalance) return;
    final usage = await core(CoreSlotId.networkUsage, store.networkUsage);
    if (usage != null) {
      observe(usage.fetchedAt, store.networkUsage.staleTime);
      for (final item in usage.products) {
        if (!matches([item.productName])) continue;
        add(
          item.productName,
          _join([
            '已用 ${_amount(item.used)}',
            if (item.freeRemaining case final free?) '免费剩余 ${_amount(free)}',
            if (item.billableRemaining case final paid?)
              '计费剩余 ${_amount(paid)}',
          ]),
        );
      }
      if (usage.remainingExcludesPackages) note = '剩余流量不含流量包。';
    }
    if (rows.isNotEmpty && failed) {
      failed = false;
      partial = true;
      note = '部分网络指标不可用。';
    }
  }

  String _amount(CampusAmount a) => '${a.value} ${a.unit}';

  Future<void> finance() async {
    FinanceSnapshot? data;
    try {
      data = await client.fetchFinanceIncomes();
    } on Object {
      await check();
      data = await client.readCachedFinance();
      stale = true;
      coverage.add('在线读取失败');
    }
    if (data == null) {
      unavailable('财务收入暂不可用。');
      return;
    }
    coverage.add(data.fromCache ? '本机缓存' : '财务系统在线读取');
    stale |= data.fromCache;
    partial |= data.entries.length < data.total;
    range = '${data.fetchedAt.toLocal()}';
    for (final e in data.entries) {
      if (!matches([
        e.project,
        e.projectName,
        e.recordedDate,
        e.year,
        e.month,
      ])) {
        continue;
      }
      add(
        e.projectName ?? e.project ?? '收入记录',
        _join([
          e.recordedDate,
          if (e.amountCents case final cents?)
            '应发 ${(cents / 100).toStringAsFixed(2)} 元',
          if (e.paidCents case final paid?)
            '实发 ${(paid / 100).toStringAsFixed(2)} 元',
        ]),
      );
    }
    if (rows.isNotEmpty) note = '仅列财务系统记录，实际到账请核对银行流水。';
  }

  Future<void> health() async {
    var page = await client.fetchHealthCloudPage();
    if (selection.term.isNotEmpty) {
      final year = page.years
          .where((y) => '${y.year}' == selection.term)
          .singleOrNull;
      if (year == null || year.key.isEmpty) {
        choose = true;
        note = '可查询的年份：${page.years.map((y) => y.year).join("、")}';
        return;
      }
      if (year.key != page.selectedYear) {
        await check();
        final resolved = await client.fetchHealthCloudPage(year: year.key);
        if (resolved.selectedYear != year.key || resolved.route != page.route) {
          unavailable('未核实到该年度的体测结果。');
          return;
        }
        page = resolved;
      }
    }
    coverage.add('体测系统在线读取');
    range =
        page.years
            .where((y) => y.key == page.selectedYear)
            .singleOrNull
            ?.year
            .toString() ??
        selection.term;
    final report = page.report;
    if (report == null || report.events.isEmpty) {
      unavailable('当前没有可展示的体测项目。');
      return;
    }
    for (final e in report.events) {
      if (!matches([e.name, e.grade])) continue;
      add(
        e.name,
        _join([
          e.result ?? '未提供结果',
          if (e.score != null) '${_number(e.score)} 分',
          e.grade,
        ]),
      );
    }
  }

  Future<void> loans() async {
    final items = await dynamicRead<List<LibraryLoan>>(const LibraryLoansKey());
    if (items == null) return;
    for (final loan in items) {
      if (!matches([loan.title, loan.author, loan.location]) ||
          !selection.when(date: loan.dueDate)) {
        continue;
      }
      if (kind == BridgeRecordTopic.dueSoon &&
          loan.status != LibraryLoanStatus.soon) {
        continue;
      }
      if (kind == BridgeRecordTopic.overdue &&
          loan.status != LibraryLoanStatus.overdue) {
        continue;
      }
      if (loan.id.isNotEmpty && (loan.canRenewTimes ?? 0) > 0) {
        action(BridgeAiBusiness.loanRenew, (
          loan.id,
          loan.dueDate,
          loan.renewTimes,
          loan.canRenewTimes,
          loan.loanDate,
          loan.status,
        ));
      }
      add(
        loan.title,
        _join([
          loan.author,
          loan.location,
          if (loan.loanDate case final date?) '借于 $date',
          if (loan.dueDate case final date?) '应还 $date',
          if (loan.renewTimes case final times?) '已续借 $times 次',
          if (loan.canRenewTimes case final times?) '还可续借 $times 次',
          switch (loan.status) {
            LibraryLoanStatus.normal => '在借',
            LibraryLoanStatus.soon => '即将到期',
            LibraryLoanStatus.overdue => '已逾期',
            LibraryLoanStatus.other => '状态未确认',
          },
        ]),
      );
    }
  }

  void _ihomeLink(int id, String title, ConnectionMode route) {
    if (id > 0) {
      selection.links[rows.length] = RecordScope(
        kind,
        target: (parent: route.name, id: '$id', title: title),
      );
    }
  }

  Future<void> ihome() async {
    final service = client.ihome;
    if (service == null) {
      unavailable('当前账号未提供 iHome 服务。');
      return;
    }
    coverage.add('iHome 在线读取');
    final target = selection.target;
    final mine = topic == AiReadTopic.ihome;
    if (target != null) {
      final id = int.parse(target.id);
      if (topic == AiReadTopic.notices) {
        final result = await service.notice(id);
        final notice = result.data;
        if (result.route.name != target.parent ||
            notice.id != id ||
            notice.title != target.title) {
          unavailable('未能核实原公告。');
          return;
        }
        add(notice.title, _join([notice.date, notice.content]));
      } else {
        final result = await service.detail(id, mine: mine);
        final appeal = result.data;
        if (result.route.name != target.parent ||
            appeal.id != id ||
            mine && !appeal.isMine ||
            appeal.category != target.title) {
          unavailable('未能核实原诉求。');
          return;
        }
        add(
          appeal.category,
          _join([appeal.status, appeal.publishedAt, appeal.content]),
        );
        for (final reply in appeal.replies) {
          add(reply.department, _join([reply.createdAt, reply.content]));
        }
      }
      return;
    }
    if (topic == AiReadTopic.notices) {
      final list = await service.notices();
      for (final item in list.data) {
        if (!matches([item.title, item.date])) continue;
        _ihomeLink(item.id, item.title, list.route);
        add(item.title, item.date);
      }
    } else {
      final result = await service.page(
        IhomeQuery(
          scope: mine ? IhomeScope.mine : IhomeScope.public,
          page: selection.page,
          limit: IhomeQuery.defaultLimit,
          keyword: '',
          filter: mine ? IhomeFilter.newest : IhomeFilter.all,
          categoryId: null,
        ),
      );
      final page = result.data;
      if (page.page != selection.page) {
        unavailable('诉求页码与请求不符。');
        return;
      }
      range = '第 ${page.page} 页 · 共 ${page.lastPage} 页';
      partial |= !selection.explicitPage && page.lastPage > page.page;
      for (final entry in page.entries) {
        final a = entry.appeal;
        if (mine && !a.isMine) {
          partial = true;
          continue;
        }
        if (!matches([a.category, a.status, a.content])) continue;
        _ihomeLink(a.id, a.category, result.route);
        if (a.id > 0 && !mine) {
          final key = (a.id, result.route);
          if (a.isFollowed != null)
            action(
              a.isFollowed!
                  ? BridgeAiBusiness.ihomeUnfollow
                  : BridgeAiBusiness.ihomeFollow,
              key,
            );
          if (a.isSupported != null)
            action(
              a.isSupported!
                  ? BridgeAiBusiness.ihomeUnsupport
                  : BridgeAiBusiness.ihomeSupport,
              key,
            );
        }
        add(a.category, _join([a.publishedAt, a.status]));
      }
    }
  }

  Future<void> records(DynamicResourceKey Function(int) key) async {
    final filtered =
        selection.filter.isNotEmpty ||
        selection.day != null ||
        selection.period != null;
    await for (final data in pages(key, all: filtered)) {
      _projectRecords(data);
    }
  }

  void _order(FeatureDetail detail, ConnectionMode? route, int? id) {
    final hz = detail.action<HangzhouCgyyCancelAction>();
    final bj = detail.action<CgyyCancelAction>();
    if (kind == BridgeRecordTopic.hangzhou &&
        hz != null &&
        hz.isUsable &&
        (id == null || hz.orderId == id)) {
      action(BridgeAiBusiness.hangzhouCancel, (
        BridgeAiBusiness.hangzhouCancel,
        hz.orderId,
        route,
      ));
    } else if (kind == BridgeRecordTopic.rooms &&
        bj != null &&
        bj.hasCanonicalTarget &&
        bj.orderId == id) {
      action(BridgeAiBusiness.venueCancel, (
        bj.targetOrderId,
        route,
        bj.orderStatus,
        bj.checkStatus,
      ));
    }
  }

  void _projectRecords(FeatureResult data) {
    for (final detail in data.details) {
      final p = detail.presentation;
      if (p is LibbookBookingPresentation) {
        if (!matches([p.name, p.areaName, p.seatNumber, p.statusName]) ||
            !selection.when(date: p.day, start: p.beginTime, end: p.endTime)) {
          continue;
        }
        final cancel = detail.action<LibbookCancelAction>();
        if (kind == BridgeRecordTopic.seats &&
            cancel?.eligibility == ActionEligibility.allowed &&
            cancel?.bookingId == p.id &&
            p.id.isNotEmpty) {
          action(BridgeAiBusiness.seatCancel, (
            BridgeAiBusiness.seatCancel,
            p.id,
            data.resolvedRoute,
            p.status,
          ));
        }
        add(
          _join([p.name, p.areaName, p.seatNumber]),
          _join([p.day, '${p.beginTime}–${p.endTime}', p.statusName]),
        );
      } else if (p is CgyyOrderPresentation) {
        if (!matches([
              p.venueName,
              p.siteName,
              p.venueSpaceName,
              p.statusText,
            ]) ||
            !selection.when(
              date: p.reservationDate,
              start: p.reservationStartDate,
              end: p.reservationEndDate,
            )) {
          continue;
        }
        _order(detail, data.resolvedRoute, p.id);
        add(
          _join([p.venueName, p.siteName, p.venueSpaceName]),
          _join([
            p.reservationDateDetail ?? p.reservationDate,
            p.reservationStartDate,
            p.reservationEndDate,
            p.statusText,
          ]),
        );
      } else if (p is YgdkRecordPresentation) {
        add(
          p.itemName ?? '打卡记录',
          _join([p.createdAtLabel ?? p.createdAt, p.startTime, p.endTime]),
        );
      } else if (topic == AiReadTopic.hangzhou) {
        const allowed = {'场馆', '日期', '开始', '结束', '订单状态', '审核状态'};
        final fields = {
          for (final f in detail.fields)
            if (allowed.contains(f.label)) f.label: f.value,
        };
        if (fields.isNotEmpty &&
            matches(fields.values) &&
            selection.when(
              date: fields['日期'],
              start: fields['开始'],
              end: fields['结束'],
            )) {
          _order(detail, data.resolvedRoute, null);
          add('杭州空间', _join(fields.values));
        }
      }
    }
    if (data.details.isNotEmpty &&
        rows.isEmpty &&
        selection.filter.isEmpty &&
        selection.day == null &&
        selection.period == null) {
      unavailable('当前记录没有可展示的字段。');
    }
  }
}
