part of 'assistant_business_test.dart';

void handoffTests() {
  late FakeBridgeSessionClient client;
  late HandoffWrites writes;
  late AssistantBusiness business;
  late bool active;
  final phases = <AiPhase>[];
  setUp(() {
    client = FakeBridgeSessionClient();
    writes = HandoffWrites();
    phases.clear();
    active = true;
    business = AssistantBusiness(
      client,
      writes,
      ihome: () => null,
      report: (_) {},
    );
  });
  Future<int?> first(AiBusinessSelection options) async => 0;
  Future<bool> confirm(String operation, String label) async => true;
  Future<String> run(BridgeAiBusiness task, AiBusinessInteraction ui) =>
      business.runVerified(
        decisionFor(task),
        ui,
        prompt: task.name,
        fullAccess: false,
        current: () async => active,
        onPhase: phases.add,
      );
  test('博雅上下课只响应对应签到资格，要求定位时只用本轮前台坐标', () async {
    client.remoteCoreData[CoreSlotId.bykcChosen] = businessPage(const [
      FeatureDetail(
        title: '活动',
        presentation: BykcChosenPresentation(
          recordId: 7,
          courseId: 11,
          courseName: '活动',
        ),
        actions: [
          BykcSignAction(
            courseId: 11,
            kind: BykcSignKind.signOut,
            eligibility: ActionEligibility.allowed,
            requiresCoordinates: true,
          ),
        ],
      ),
    ]);
    final ui = AiBusinessInteraction(
      choose: first,
      confirm: confirm,
      location: () async => (lat: 1.0, lng: 2.0),
    );
    await run(BridgeAiBusiness.bykcSignIn, ui);
    expect(writes.sent, isEmpty);
    await run(BridgeAiBusiness.bykcSignOut, ui);
    expect(writes.sent, [(BykcSignKind.signOut, 1.0, 2.0)]);
  });
  test('阳光打卡使用表单照片和当前项目，选照期间撤销不发写入', () async {
    const target = YgdkSubmitAction(
      classifyId: 1,
      itemId: 2,
      eligibility: ActionEligibility.allowed,
    );
    client.remoteCoreData[CoreSlotId.ygdk] = businessPage(const [
      FeatureDetail(
        title: '合成活动',
        presentation: YgdkItemPresentation(itemId: 2, name: '合成活动'),
        actions: [target],
      ),
    ]);
    await run(
      BridgeAiBusiness.ygdk,
      AiBusinessInteraction(
        choose: first,
        confirm: confirm,
        sport: (_) async => null,
      ),
    );
    expect(writes.sent, isEmpty);
    expect(phases, [AiPhase.interaction, AiPhase.cancelled]);
    phases.clear();
    var revoke = true;
    final ui = AiBusinessInteraction(
      choose: first,
      confirm: confirm,
      sport: (items) async {
        expect(items.single.action<YgdkSubmitAction>(), target);
        if (revoke) active = false;
        return const YgdkSubmitInput(
          action: target,
          startTime: '09:00',
          endTime: '10:00',
          shareToSquare: false,
          photo: YgdkPhotoInput(
            bytes: [0],
            fileName: 'test.png',
            mimeType: 'image/png',
          ),
        );
      },
    );
    await run(BridgeAiBusiness.ygdk, ui);
    expect(writes.sent, isEmpty);
    expect(phases, [AiPhase.interaction]);
    phases.clear();
    revoke = false;
    active = true;
    expect(await run(BridgeAiBusiness.ygdk, ui), contains('合成回执'));
    expect(phases, [AiPhase.interaction, AiPhase.submitting, AiPhase.applied]);
    writes.unknown = true;
    expect(await run(BridgeAiBusiness.ygdk, ui), contains('核对'));
    expect(
      client.fetchedDynamicSlots.last,
      const YgdkRecordsKey(classifyId: 1),
    );
    expect(writes.sent, hasLength(2));
  });
  test('关闭预约窗口不发座位读取，重新开放仅允许对应时段目标', () async {
    final today = homeDateKey(homeCampusTime(DateTime.now()));
    const slot = LibbookTimeSlotPresentation(
      id: 'slot',
      start: '13:00',
      end: '15:00',
      label: '下午',
    );
    final values = client.remoteDynamicData;
    values[LibbookLibrariesKey(today)] = businessPage([
      FeatureDetail(
        title: '馆',
        presentation: LibbookLibraryPresentation(
          id: 'a',
          name: '馆',
          freeNum: 1,
          totalNum: 1,
          queryDate: today,
          storeys: const [],
        ),
      ),
    ]);
    values[LibbookAreasKey(premisesId: 'a', day: today)] = businessPage([
      FeatureDetail(
        title: '区',
        presentation: LibbookAreaPresentation(
          id: 'b',
          name: '区',
          areaName: '区',
          premisesId: 'a',
          storeyId: '',
          freeNum: 1,
          totalNum: 1,
          queryDate: today,
        ),
      ),
    ]);
    void schedule(String? end) {
      values[const LibbookAreaDetailKey('b')] = businessPage([
        FeatureDetail(
          title: '区',
          presentation: LibbookAreaSchedulePresentation(
            id: 'b',
            name: '区',
            days: [
              LibbookDaySchedulePresentation(
                day: today,
                bookStart: '00:00',
                bookEnd: end,
                bookClose: end,
                timeSlots: const [slot],
              ),
            ],
          ),
        ),
      ]);
    }

    schedule(null);
    final ui = AiBusinessInteraction(choose: first, confirm: confirm);
    await run(BridgeAiBusiness.seatReserve, ui);
    expect(client.fetchedDynamicSlots.whereType<LibbookSeatsKey>(), isEmpty);
    schedule('23:59');
    final action = LibbookReserveAction(
      areaId: 'b',
      seatId: 'c',
      day: today,
      segment: 'slot',
      startTime: slot.start,
      endTime: slot.end,
      eligibility: ActionEligibility.allowed,
    );
    values[LibbookSeatsKey(
      areaId: 'b',
      day: today,
      segment: 'slot',
      startTime: slot.start,
      endTime: slot.end,
    )] = businessPage([
      FeatureDetail(
        title: '座位',
        presentation: LibbookSeatPresentation(
          id: 'c',
          name: '座位',
          number: '01',
          status: 1,
          statusName: '空闲',
          areaId: 'b',
          queryDate: today,
          segment: 'slot',
          startTime: slot.start,
          endTime: slot.end,
        ),
        actions: [action],
      ),
    ]);
    await run(BridgeAiBusiness.seatReserve, ui);
    expect(writes.sent, [action]);
    writes.sent.clear();
    final original = values[LibbookLibrariesKey(today)] as FeatureResult;
    values[LibbookLibrariesKey(today)] = businessPage([
      FeatureDetail(
        title: '北馆',
        presentation: LibbookLibraryPresentation(
          id: 'X',
          name: '北馆',
          freeNum: 0,
          totalNum: 1,
          queryDate: today,
          storeys: const [],
        ),
      ),
      ...original.details,
    ]);
    values[LibbookAreasKey(premisesId: 'X', day: today)] = businessPage([]);
    await business.runVerified(
      BridgeAiBusinessDecision(
        allowChoice: true,
        fields: const ['library'],
        preferred: const [],
        plan: BridgeAiBusinessPlan(
          operation: BridgeAiBusiness.seatReserve,
          day: today,
          period: '13:00-15:00',
          terms: const ['馆'],
          exclude: const [],
        ),
      ),
      AiBusinessInteraction(
        choose: (_) async => fail('明确的时段和座位无需逐级选择'),
        confirm: (_, _) async => fail('全权不重复确认'),
      ),
      prompt: '馆 $today 13:00-15:00 约个座位',
      fullAccess: true,
      current: () async => active,
    );
    expect(writes.sent, [action]);
    values[LibbookLibrariesKey(today)] = original;
    await seatPreferenceCases(business, client, writes, today, slot);
    writes.unknown = true;
    expect(await run(BridgeAiBusiness.seatReserve, ui), contains('核对'));
    expect(client.fetchedDynamicSlots.last, const LibbookBookingsKey());
    expect(writes.sent, hasLength(2));
  });

  test('扫码只传本轮在线目标，扫码期间签到状态改变不得提交', () async {
    FeatureResult classes(int status) => businessPage([
      FeatureDetail(
        title: '课堂',
        presentation: SigninPresentation(
          courseId: '展示编号',
          actionTarget: '二维码目标',
          classBeginTime: '00:00',
          classEndTime: '23:59:59.999999',
          signStatus: status,
        ),
      ),
    ]);
    client.remoteCoreData[CoreSlotId.signinToday] = classes(0);
    var seen = '';
    var permitted = true;
    await run(
      BridgeAiBusiness.scanSignin,
      AiBusinessInteraction(
        choose: first,
        confirm: confirm,
        scan: (target, check) async {
          seen = target;
          client.remoteCoreData[CoreSlotId.signinToday] = classes(1);
          permitted = await check();
          return null;
        },
      ),
    );
    expect(seen, '二维码目标');
    expect(permitted, isFalse);
  });
  for (final hz in [true, false]) {
    test('单时段预约杭州=$hz：用本机表单，时段被占用不提交', () async {
      const site = CgyySitePresentation(
        id: 1,
        campusName: '校区',
        siteName: '地点',
        venueName: '场馆',
        queryDate: '2026-12-13',
      );
      final slots = CgyyDayKey(siteId: 1, date: site.queryDate!, hangzhou: hz);
      const a = CgyyReserveAction(
        venueSiteId: 1,
        reservationDate: '2026-12-13',
        spaceId: 2,
        timeId: 3,
        venueSpaceGroupId: null,
        timeOrdinal: 0,
        eligibility: ActionEligibility.allowed,
      );
      client.remoteDynamicData[CgyySitesKey(hangzhou: hz)] = businessPage(
        const [FeatureDetail(title: '站点', presentation: site)],
      );
      final day = businessPage(const [
        FeatureDetail(
          title: '日表',
          presentation: CgyyDayPresentation(
            venueSiteId: 1,
            reservationDate: '2026-12-13',
            availableDates: ['2026-12-13'],
            timeSlots: [],
            spaces: [],
          ),
        ),
        FeatureDetail(
          title: '合成时段',
          presentation: CgyySlotPresentation(
            venueSiteId: 1,
            spaceId: 2,
            timeId: 3,
            reservationDate: '2026-12-13',
            spaceName: '讨论',
            timeLabel: '下午',
            beginTime: '13:00',
            endTime: '15:00',
          ),
          actions: [a],
        ),
      ]);
      client.remoteDynamicData[slots] = day;
      var changed = false;
      final ui = AiBusinessInteraction(
        choose: first,
        confirm: (_, _) async => fail('表单已确认'),
        venue: (form) async {
          if (changed) client.remoteDynamicData[slots] = businessPage([]);
          return CgyySubmitInput(
            actions: form.actions,
            phone: '合成',
            theme: '主题',
            purposeType: 1,
            joinerNum: 1,
            activityContent: '讨论',
            joiners: '合成',
            isPhilosophySocialSciences: false,
            isOffSchoolJoiner: false,
          );
        },
        hangzhou: (form) async {
          if (changed) client.remoteDynamicData[slots] = businessPage([]);
          return HangzhouCgyySubmitInput(
            actions: form.actions,
            phone: '合成',
            challengeId: '合成',
            sliderOffsetX: 1,
            tapX: 1,
            tapY: 1,
          );
        },
      );
      final op = hz
          ? BridgeAiBusiness.hangzhouReserve
          : BridgeAiBusiness.venueReserve;
      expect(await run(op, ui), contains('合成回执'));
      writes.sent.clear();
      client.remoteDynamicData[CgyySitesKey(
        hangzhou: hz,
      )] = businessPage(const [
        FeatureDetail(
          title: '另一场馆',
          presentation: CgyySitePresentation(
            id: 2,
            campusName: '校区',
            venueName: '另一场馆',
            siteName: '地点',
            queryDate: '2026-12-13',
          ),
        ),
        FeatureDetail(title: '场馆', presentation: site),
      ]);
      client.remoteDynamicData[CgyyDayKey(
        siteId: 2,
        date: '2026-12-13',
        hangzhou: hz,
      )] = businessPage(const [
        FeatureDetail(
          title: '不可约',
          presentation: CgyyDayPresentation(
            venueSiteId: 2,
            reservationDate: '2026-12-13',
            availableDates: ['2026-12-13'],
            timeSlots: [],
            spaces: [],
          ),
        ),
      ]);
      final res = await business.runVerified(
        BridgeAiBusinessDecision(
          allowChoice: true,
          preferred: const [],
          plan: BridgeAiBusinessPlan(
            operation: op,
            day: '2026-12-13',
            period: '下午',
            terms: const [],
            exclude: const [],
          ),
        ),
        AiBusinessInteraction(
          choose: (_) async => fail('不应手选'),
          confirm: (_, _) async => fail('表单已确认'),
          venue: ui.venue,
          hangzhou: ui.hangzhou,
        ),
        prompt: '2026-12-13 下午约一个场馆',
        fullAccess: false,
        current: () async => true,
      );
      expect(res, contains('合成回执'));
      expect(writes.sent, hasLength(1));
      client.remoteDynamicData[CgyySitesKey(hangzhou: hz)] = businessPage(
        const [FeatureDetail(title: '场馆', presentation: site)],
      );
      writes.unknown = true;
      expect(await run(op, ui), contains('核对'));
      expect(client.fetchedDynamicSlots.last, CgyyOrdersKey(hangzhou: hz));
      changed = true;
      expect(await run(op, ui), contains('变化'));
      expect(writes.sent, hasLength(2));
    });
  }

  test('博雅没有允许动作、已满或目标不一致时不能选课', () async {
    const select = BykcSelectAction(
      courseId: 2,
      eligibility: ActionEligibility.allowed,
    );
    final ui = AiBusinessInteraction(choose: first, confirm: confirm);
    for (final status in [BykcCourseStatus.full, BykcCourseStatus.available]) {
      client.remoteDynamicData[const BykcCoursesKey(all: true)] = businessPage([
        FeatureDetail(
          title: '博雅',
          actions: const [select],
          presentation: BykcCoursePresentation(
            id: 2,
            courseName: '合成课程',
            status: status,
          ),
        ),
      ]);
      await run(BridgeAiBusiness.bykcSelect, ui);
      expect(writes.sent, status == BykcCourseStatus.full ? isEmpty : [select]);
    }
  });
  test('评教只交付本门问卷，返回未知不重试', () async {
    const target = EvaluationSubmitTarget(rwid: '1', wjid: '2', kcdm: '3');
    client.remoteCoreData[CoreSlotId.evaluation] = businessPage(const [
      FeatureDetail(
        title: '课',
        actions: [
          EvaluationSubmitAction(
            eligibility: ActionEligibility.allowed,
            target: target,
          ),
        ],
      ),
    ]);
    expect(
      await run(
        BridgeAiBusiness.evaluation,
        AiBusinessInteraction(choose: first, confirm: confirm),
      ),
      contains('核对'),
    );
    expect(phases, [AiPhase.confirmation, AiPhase.submitting, AiPhase.unknown]);
    expect(writes.sent, [target]);
  });
  group('提交前告知后果', () {
    setUp(() {
      client.remoteDynamicData[const LibraryLoansKey()] = const [
        LibraryLoan(id: '1', title: '合成书名', canRenewTimes: 1),
      ];
      client.remoteDynamicData[const LibbookBookingsKey()] = businessPage(
        const [
          FeatureDetail(
            title: '座位',
            presentation: LibbookBookingPresentation(
              id: 'b',
              name: '馆',
              areaName: '区',
              seatNumber: '1',
              day: '合成',
              beginTime: '14:00',
              endTime: '15:00',
              status: 1,
              statusName: '已预约',
            ),
            actions: [
              LibbookCancelAction(
                bookingId: 'b',
                page: 1,
                limit: 20,
                eligibility: ActionEligibility.allowed,
              ),
            ],
          ),
        ],
      );
      client.remoteDynamicData[const CgyyOrdersKey()] = businessPage(const [
        FeatureDetail(
          title: '普通',
          presentation: CgyyOrderPresentation(id: 4, statusText: '预约中'),
          actions: [
            CgyyCancelAction(
              orderId: 4,
              orderStatus: 1,
              checkStatus: 1,
              targetOrderId: 4,
              eligibility: ActionEligibility.allowed,
            ),
          ],
        ),
      ]);
    });
    for (final full in [false, true]) {
      for (final (op, warning, expected) in [
        (
          BridgeAiBusiness.loanRenew,
          '续借会更新应还日期，并消耗一次续借机会。',
          isA<LibraryLoanRenewRequest>(),
        ),
        (BridgeAiBusiness.seatCancel, '取消后座位可能被他人预约，无法恢复。', equals('b')),
        (BridgeAiBusiness.venueCancel, '取消后时段可能被他人预约，无法恢复。', equals(4)),
      ]) {
        test('${full ? '全权唯一目标' : '逐笔确认'} ${op.name} 只提交一次', () async {
          final picks = <String>[];
          final confirmations = <String>[];
          final ui = AiBusinessInteraction(
            choose: (request) async {
              picks.add(request.choices.single);
              return 0;
            },
            confirm: (_, title) async {
              confirmations.add(title);
              return true;
            },
          );
          await business.runVerified(
            decisionFor(op),
            prompt: op.name,
            ui,
            fullAccess: full,
            current: () async => active,
          );
          expect(picks, isEmpty);
          expect(confirmations, hasLength(full ? 0 : 1));
          if (!full)
            expect(confirmations.single, endsWith(warning), reason: op.name);
          expect(writes.sent.single, expected);
        });
      }
    }
  });
  test('取消杭州订单的原因只来自本机用户', () async {
    client.remoteDynamicData[const CgyyOrdersKey(
      hangzhou: true,
    )] = businessPage(const [
      FeatureDetail(
        title: '杭州',
        presentation: CgyyOrderPresentation(id: 9, statusText: '预约中'),
        actions: [
          HangzhouCgyyCancelAction(
            orderId: 9,
            eligibility: ActionEligibility.allowed,
          ),
        ],
      ),
    ]);
    await run(
      BridgeAiBusiness.hangzhouCancel,
      AiBusinessInteraction(
        choose: first,
        confirm: confirm,
        reason: () async => '用户输入',
      ),
    );
    expect(writes.sent, [(9, '用户输入')]);
  });
}
