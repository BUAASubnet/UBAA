import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/bridge/bridge_adapter.dart';
import 'package:ubaa_app/src/bridge/bridge_exceptions.dart';
import 'package:ubaa_app/src/bridge/live_bridge_adapter.dart';
import 'package:ubaa_app/src/services/assistant_business.dart';
import 'package:ubaa_app/src/services/task_business.dart';
import 'package:ubaa_app/src/session/app_session_writes.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

const direct = BridgeConnectionMode.direct, vpn = BridgeConnectionMode.webVpn;
const day = '2027-01-08';
const loans = BridgeTaskRead(id: 1, kind: BridgeTaskReadKind.loans);
const exams = BridgeTaskRead(id: 2, kind: BridgeTaskReadKind.exams);
const venues = BridgeTaskRead(
  id: 3,
  kind: BridgeTaskReadKind.venues,
  date: day,
  campus: '沙河',
);
const free = BridgeTaskRead(id: 4, kind: BridgeTaskReadKind.free, date: day);
const book = BridgeLibraryLoan(
  id: 'loan',
  title: '合成书目',
  dueDate: '2027-01-09 21:30:00',
  renewTimes: 1,
  canRenewTimes: 2,
  status: BridgeLibraryLoanStatus.normal,
);
const renew = BridgeTaskAction(
  kind: BridgeTaskActionKind.renew,
  reference: 'b1',
  expectedRoute: direct,
  targets: [],
  loan: BridgeLibraryLoanRenewRequest(
    loanId: 'loan',
    dueDate: '2027-01-09 21:30:00',
    renewTimes: 1,
    canRenewTimes: 2,
  ),
);
const target = BridgeCgyyReservationTarget(
  venueSiteId: 7,
  reservationDate: day,
  spaceId: 12,
  timeId: 9,
  timeOrdinal: 2,
);
BridgeTaskAction booking(int? id) => BridgeTaskAction(
  kind: BridgeTaskActionKind.reserve,
  expectedRoute: vpn,
  reference: 'v1',
  targets: [target],
  orderId: id,
);
final reserve = booking(null);
const itemId = '445ed1e2-b3a1-4040-b655-4d30d2539934';
const event = BridgeTaskAction(
  kind: BridgeTaskActionKind.event,
  orderId: 41,
  targets: [],
  content: BridgeAgendaContent(
    kind: BridgeAgendaKind.event,
    title: '研讨室',
    allDay: false,
    start: BridgeAgendaTime(
      rfc3339: '${day}T14:10:00+08:00',
      timezone: 'Asia/Shanghai',
    ),
    end: BridgeAgendaTime(
      rfc3339: '${day}T15:00:00+08:00',
      timezone: 'Asia/Shanghai',
    ),
  ),
);
const todo = BridgeTaskAction(
  kind: BridgeTaskActionKind.todo,
  targets: [],
  content: BridgeAgendaContent(
    kind: BridgeAgendaKind.task,
    title: '准备讨论材料',
    allDay: false,
    due: BridgeAgendaTime(
      rfc3339: '${day}T13:40:00+08:00',
      timezone: 'Asia/Shanghai',
    ),
  ),
);
BridgeTaskAction linkedTodo(int id) => BridgeTaskAction(
  kind: todo.kind,
  orderId: id,
  content: todo.content,
  targets: const [],
);
CgyySubmitInput formData(List<CgyyReserveAction> actions) => CgyySubmitInput(
  actions: actions,
  phone: '合成联系方式',
  theme: ' 合成主题 ',
  purposeType: 1,
  joinerNum: 2,
  activityContent: '讨论',
  joiners: '合成成员',
  isPhilosophySocialSciences: false,
  isOffSchoolJoiner: false,
);

class TaskFixture with AppSessionWrites {
  TaskFixture() {
    addTearDown(store.dispose);
  }
  final api = FixtureApi();
  final cards = <AiToolCard>[];
  late final client = LiveBridgeSessionClient(
    api,
    configDir: '',
    accountId: 'a',
  );
  late final store = ResourceStore(client: client);
  @override
  ResourceStore get writeStore => store;
  @override
  BridgeSessionClient requireActiveWriteClient() => client;
  @override
  void markMutationCommitted(FeatureId? feature) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('意外调用');

  int serial = 0, calendars = 0, dismissed = 0;
  bool active = true;
  Future<CgyySubmitInput?> Function(AiVenueForm) form = (v) async =>
      formData(v.actions);
  late final task = TaskBusiness(
    business: AssistantBusiness(
      client,
      this,
      ihome: () => null,
      report: (_) {},
    ),
    resources: store,
    tools: AiTurnTools(
      onCard: cards.add,
      onTask: (_) => fail('不由预约表单发起任务'),
      onBusiness: () => AiBusinessInteraction(
        choose: (_) async => fail('不由宿主代选'),
        confirm: (_, _) async => fail('不由表单决定提交'),
        dismiss: () => dismissed++,
        venue: form,
      ),
    ),
  );
  Future<BridgeTaskReply> _reply(
    BridgeTaskNeedKind kind,
    BridgeTaskAction? action,
    List<BridgeTaskRead> reads, {
    Future<void> Function()? calendar,
  }) => task.respond(
    BridgeTaskNeed(
      sharingSummary: false,
      ticket: BridgeTaskTicket(task: BigInt.one, serial: ++serial),
      kind: kind,
      requiredCategories: const [],
      automatic: false,
      action: action,
      reads: reads,
      choices: const [],
    ),
    current: () async => active,
    readCalendar:
        calendar ??
        () async {
          calendars++;
        },
  );
  Future<BridgeTaskReply> read(
    List<BridgeTaskRead> reads, {
    Future<void> Function()? calendar,
  }) => _reply(BridgeTaskNeedKind.reads, null, reads, calendar: calendar);
  Future<BridgeTaskReply> review(
    BridgeTaskAction action,
    List<BridgeTaskRead> reads,
  ) => _reply(BridgeTaskNeedKind.review, action, reads);
  Future<BridgeTaskReply> submit(BridgeTaskAction action) =>
      _reply(BridgeTaskNeedKind.submit, action, []);
  Future<BridgeTaskReply> check(BridgeTaskAction action) =>
      _reply(BridgeTaskNeedKind.check, action, []);
  Future<FixtureAgenda> openAgenda() async {
    final backend = FixtureAgenda();
    final service = AgendaService(backend);
    await service.openAccount('a');
    addTearDown(service.dispose);
    store.agendaService = service;
    return backend;
  }
}

BridgeRouteDecision _route(BridgeConnectionMode route) => BridgeRouteDecision(
  resolvedRoute: route,
  network: BridgeNetworkState.unknown,
  initialRoute: route,
  usedFallback: false,
);

class FixtureApi implements BridgeClient {
  final sent = <(BridgeConnectionMode, Object)>[];
  final ordinary = <WriteOperation>[];
  @override
  Future<BridgeActionResult> libraryLoanRenew({
    required BridgeLibraryLoanRenewRequest request,
  }) async {
    ordinary.add(WriteOperation.libraryLoanRenew);
    return const BridgeActionResult(
      success: true,
      message: '',
      resolvedRoute: direct,
    );
  }

  @override
  Future<BridgeActionResult> cgyySubmitReservation({
    required BridgeCgyySubmitReservationRequest request,
  }) async {
    ordinary.add(WriteOperation.cgyySubmitReservation);
    return const BridgeActionResult(
      success: true,
      message: '',
      resolvedRoute: vpn,
    );
  }

  final pinned = <BridgeConnectionMode>[];
  final details = <int>[];
  final hangzhou = <BridgeConnectionMode>[];
  var sites = 0;
  var eligible = true, available = true;
  var preflightRoute = direct;
  int? receipt;
  String? secondStart;
  String? remark;
  BridgeConnectionMode? pinnedOverride;
  BackendException? failure;
  Future<BridgeLibraryLoansResult> Function()? readLoans;
  BridgeLibraryLoans books = const BridgeLibraryLoans(
    entries: [book],
    total: 1,
  );
  @override
  Future<BridgeLibraryLoansResult> currentLibraryLoans() async =>
      readLoans?.call() ??
      BridgeLibraryLoansResult(data: books, route: _route(direct));
  @override
  Future<BridgeLibraryLoanPreflight> preflightLibraryLoanRenew({
    required String loanId,
  }) async => BridgeLibraryLoanPreflight(
    data: eligible
        ? book
        : const BridgeLibraryLoan(
            id: 'loan',
            title: '合成书目',
            canRenewTimes: 0,
            status: BridgeLibraryLoanStatus.normal,
          ),
    route: _route(preflightRoute),
  );
  @override
  Future<BridgeActionResult> libraryLoanRenewIfRouteMatches({
    required BridgeLibraryLoanRenewRequest request,
    required BridgeConnectionMode expectedRoute,
  }) async {
    sent.add((expectedRoute, request));
    if (failure case final error?) throw error;
    return const BridgeActionResult(
      success: true,
      message: '',
      resolvedRoute: direct,
    );
  }

  @override
  Future<BridgeCallerPinnedLibraryLoans> libraryLoansOnRoute({
    required BridgeConnectionMode route,
  }) async {
    pinned.add(route);
    return BridgeCallerPinnedLibraryLoans(
      data: books,
      pinnedRoute: pinnedOverride ?? route,
    );
  }

  @override
  Future<BridgeRoutedCgyySites> cgyySites() async {
    sites++;
    return BridgeRoutedCgyySites(
      data: const [
        BridgeCgyyVenueSite(
          id: 7,
          siteName: '研讨室',
          venueName: '图书馆',
          campusName: '沙河校区',
        ),
      ],
      route: _route(vpn),
      complete: true,
    );
  }

  @override
  Future<BridgeRoutedCgyyDayInfo> cgyyDayInfo({
    required int siteId,
    required String date,
  }) async => BridgeRoutedCgyyDayInfo(
    data: BridgeCgyyDayInfo(
      venueSiteId: siteId,
      reservationDate: date,
      availableDates: const [day],
      timeSlots: [
        const BridgeCgyyTimeSlot(
          id: 9,
          beginTime: '14:00',
          endTime: '15:00',
          label: '14:00–15:00',
        ),
        if (secondStart case final next?)
          BridgeCgyyTimeSlot(
            id: 10,
            beginTime: next,
            endTime: '16:00',
            label: '$next–16:00',
          ),
      ],
      spaces: [
        BridgeCgyySpaceAvailability(
          spaceId: 12,
          spaceName: '小组间',
          venueSiteId: 7,
          slots: [
            if (available)
              BridgeCgyySlotStatus(
                timeId: 9,
                adminRemark: remark,
                reservationEligibility: BridgeActionEligibility.allowed,
                reservationTarget: target,
              ),
            if (secondStart != null)
              const BridgeCgyySlotStatus(
                timeId: 10,
                reservationEligibility: BridgeActionEligibility.allowed,
                reservationTarget: BridgeCgyyReservationTarget(
                  venueSiteId: 7,
                  reservationDate: day,
                  spaceId: 12,
                  timeId: 10,
                  timeOrdinal: 3,
                ),
              ),
          ],
        ),
      ],
    ),
    route: _route(vpn),
  );
  @override
  Future<BridgeCgyyReservationPreflight> preflightCgyyReservation({
    required BridgeCgyySubmitReservationRequest request,
  }) async => BridgeCgyyReservationPreflight(
    venueSiteId: 7,
    reservationDate: day,
    targets: const [target],
    route: _route(vpn),
  );
  @override
  Future<BridgeActionResult> cgyySubmitReservationIfRouteMatches({
    required BridgeCgyySubmitReservationRequest request,
    required BridgeConnectionMode expectedRoute,
  }) async {
    sent.add((expectedRoute, request));
    if (failure case final error?) throw error;
    return BridgeActionResult(
      success: true,
      message: '尚待核实',
      resolvedRoute: vpn,
      cgyyReceipt: receipt == null
          ? null
          : BridgeCgyyReservationReceipt(orderId: receipt!),
    );
  }

  static const order = BridgeCgyyOrder(
    state: BridgeCgyyOrderState.established,
    id: 41,
    venueSiteId: 7,
    reservationDate: day,
    reservationStartDate: '$day 14:10:00',
    reservationEndDate: '$day 15:00:00',
    orderStatus: 1,
    checkStatus: 1,
    cancelEligibility: BridgeActionEligibility.unknown,
  );
  @override
  Future<BridgeCallerPinnedCgyyOrder> cgyyOrderDetailOnRoute({
    required BridgeConnectionMode route,
    required int id,
  }) async {
    pinned.add(route);
    details.add(id);
    return BridgeCallerPinnedCgyyOrder(data: order, pinnedRoute: route);
  }

  @override
  Future<BridgeCallerPinnedCgyyOrders> cgyyOrdersOnRoute({
    required BridgeConnectionMode route,
    required int page,
    required int size,
  }) async {
    pinned.add(route);
    return BridgeCallerPinnedCgyyOrders(
      data: BridgeCgyyOrdersPage(
        content: [order],
        complete: false,
        totalElements: 1,
        totalPages: 1,
        size: size,
        number: page,
      ),
      pinnedRoute: route,
    );
  }

  @override
  Future<BridgeCallerPinnedCgyyOrders> hangzhouCgyyOrdersOnRoute({
    required BridgeConnectionMode route,
    required int page,
    required int size,
  }) async {
    hangzhou.add(route);
    return BridgeCallerPinnedCgyyOrders(
      data: BridgeCgyyOrdersPage(
        content: [],
        complete: false,
        totalElements: 0,
        totalPages: 0,
        size: size,
        number: page,
      ),
      pinnedRoute: route,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('意外调用 ${invocation.memberName}');
}

class FixtureAgenda implements AgendaBackend {
  AgendaItem? stored;
  int creates = 0;
  bool missing = false;
  final queries = <AgendaQuery>[];
  @override
  Future<AgendaQueryResult> query(AgendaQuery query) async {
    queries.add(query);
    final timing = AgendaTiming(kind: AgendaTimingKind.period);
    return AgendaQueryResult(
      entries: [
        AgendaEntry(
          timing: timing,
          soon: false,
          completed: false,
          hidden: true,
          school: SchoolAgendaItem(
            key: SchoolAgendaKey(source: 'cgyy', upstreamId: '41'),
            timing: timing,
            title: '显示名称已变',
            subtitle: '',
            statusLabel: '',
            homeTodo: true,
            upstreamStatus: AgendaUpstreamStatus(
              feature: AgendaFeature.cgyy,
              completed: false,
            ),
            navigation: AgendaNavigation(
              feature: AgendaFeature.cgyy,
              orderId: 41,
            ),
          ),
        ),
      ],
      sources: [],
    );
  }

  final reads = <String>[];
  @override
  Future<void> openAccount(String accountId) async {}
  @override
  Future<void> deactivate() async {}
  @override
  Future<AgendaItem> create(AgendaDraft draft, AgendaTime now) async {
    creates++;
    return stored = AgendaItem(
      id: itemId,
      content: draft.content,
      exdates: [],
      overrides: [],
      completions: [],
      createdAt: now,
      updatedAt: now,
      locallyModified: true,
    );
  }

  @override
  Future<AgendaItem?> get(String itemId) async {
    reads.add(itemId);
    return missing ? null : stored;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('意外调用');
}
