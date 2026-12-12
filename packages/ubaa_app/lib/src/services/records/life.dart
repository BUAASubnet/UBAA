part of '../assistant_records.dart';

extension _Life on _Read {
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
    final metrics = await core(CoreSlotId.campusMetrics, store.campusMetrics);
    if (topic == AiReadTopic.mail) {
      final mail = metrics?.unreadMail;
      if (mail is CampusMetricValue<int>) {
        observe(mail.fetchedAt, store.campusMetrics.staleTime);
        add('未读邮件', '${mail.value} 封');
      } else {
        unavailable('未能读取未读数量。');
      }
      return;
    }
    final card = topic == AiReadTopic.card;
    final amount = card ? metrics?.cardBalance : metrics?.networkBalance;
    if (amount is CampusMetricValue<CampusAmount>) {
      observe(amount.fetchedAt, store.campusMetrics.staleTime);
      add(card ? '校园卡余额' : '网络余额', _amount(amount.value));
    } else if (card) {
      unavailable('未能读取校园卡余额。');
    } else {
      partial = true;
      coverage.add('网络余额不可用');
    }
    if (card) return;
    final usage = await core(CoreSlotId.networkUsage, store.networkUsage);
    if (usage != null) {
      observe(usage.fetchedAt, store.networkUsage.staleTime);
      for (final item in usage.products) {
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
    final page = await client.fetchHealthCloudPage();
    coverage.add('体测系统在线读取');
    range = page.selectedYear ?? '';
    final report = page.report;
    if (report == null || report.events.isEmpty) {
      unavailable('当前没有可展示的体测项目。');
      return;
    }
    for (final e in report.events) {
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
      if (!matches([loan.title])) continue;
      add(
        loan.title,
        _join([
          if (loan.dueDate case final date?) '应还 $date',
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

  Future<void> ihome() async {
    final service = client.ihome;
    if (service == null) {
      unavailable('当前账号未提供 iHome 服务。');
      return;
    }
    if (topic == AiReadTopic.notices) {
      final list = await service.notices();
      for (final item in list.data) {
        add(item.title, item.date);
      }
    } else {
      final mine = topic == AiReadTopic.ihome;
      final page = (await service.page(
        IhomeQuery(
          scope: mine ? IhomeScope.mine : IhomeScope.public,
          page: selection.page,
          limit: IhomeQuery.defaultLimit,
          keyword: '',
          filter: mine ? IhomeFilter.newest : IhomeFilter.all,
          categoryId: null,
        ),
      )).data;
      range = '第 ${page.page} 页 · 仅筛选本页';
      for (final entry in page.entries) {
        final a = entry.appeal;
        if (!matches([a.category, a.status, a.content])) continue;
        add(a.category, _join([a.publishedAt, a.status]));
      }
    }
    coverage.add('iHome 在线读取');
  }

  Future<void> records(DynamicResourceKey key) async {
    final data = await feature(key);
    if (data == null) return;
    range = '第 ${selection.page} 页';
    for (final detail in data.details) {
      final p = detail.presentation;
      if (p is LibbookBookingPresentation) {
        add(
          _join([p.name, p.areaName, p.seatNumber]),
          _join([p.day, '${p.beginTime}–${p.endTime}', p.statusName]),
        );
      } else if (p is CgyyOrderPresentation) {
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
        // 杭州列表与北京订单的展示投影不同，不取订单主题、详情或开锁入口。
        const allowed = {'场馆', '日期', '开始', '结束', '订单状态', '审核状态'};
        final fields = detail.fields.where((f) => allowed.contains(f.label));
        if (fields.isNotEmpty) add('杭州空间', _join(fields.map((f) => f.value)));
      }
    }
    if (data.details.isNotEmpty && rows.isEmpty) unavailable('当前记录没有可展示的字段。');
  }
}
