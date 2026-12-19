import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/bridge/bridge_adapter.dart'
    show RequestCancellation;
import 'package:ubaa_app/src/services/agent/adapters/loans_adapter.dart';
import 'package:ubaa_app/src/services/agent/adapters/spaces_adapter.dart';
import 'package:ubaa_app/src/services/agent/host_resources.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/fake_bridge.dart';
import '../business_fixture.dart';

const _date = '2026-12-18';
Future<bool> _valid() async => true;
BridgeAgentHostCall _submit(BridgeCampusPrepared form) => BridgeAgentHostCall(
  kind: BridgeAgentHostKind.submit,
  submitToken: BigInt.one,
  hostResourceToken: form.hostResourceToken,
  campusRequest: form.request,
);

class _Client extends FakeBridgeSessionClient {
  UiError? hangzhouError;
  int dayReads = 0;
  final cancelled = <int>{};
  FeatureDetail _order(int id) {
    final done = cancelled.contains(id);
    return FeatureDetail(
      title: '预约',
      space: CgyyOrderRecord(
        id: id,
        venueSiteId: 1,
        siteName: '研讨室',
        venueName: '主楼',
        campusName: '沙河',
        venueSpaceName: '房间$id',
        reservationDate: _date,
        reservationStartDate: '09:00',
        reservationEndDate: '10:00',
        statusText: done ? '已取消' : '审批通过',
      ),
      actions: [
        CgyyCancelAction(
          orderId: id,
          state: done ? CgyyOrderState.cancelled : CgyyOrderState.established,
          targetOrderId: done ? null : id,
          cancelledTargetOrderId: done ? id : null,
          eligibility: done
              ? ActionEligibility.denied
              : ActionEligibility.allowed,
        ),
      ],
    );
  }

  @override
  Future<Object?> fetchDynamicSlot(
    DynamicResourceKey key, {
    bool forceRefresh = false,
    RequestCancellation? cancellation,
  }) async {
    expect(forceRefresh, isTrue);
    if (key is CgyyDayKey) dayReads++;
    if (key is CgyySitesKey && key.hangzhou && hangzhouError != null)
      throw hangzhouError!;
    return FeatureResult.success(
      resolvedRoute: ConnectionMode.direct,
      details: switch (key) {
        LibbookLibrariesKey() => [
          for (final name in ['主馆', '杭州图书馆', '沙河馆'])
            FeatureDetail(
              title: name,
              space: LibbookLibraryRecord(
                id: name,
                name: name,
                freeNum: 1,
                totalNum: 1,
                queryDate: _date,
                storeys: const [],
              ),
            ),
        ],
        LibbookAreasKey() => [
          FeatureDetail(
            title: '一层',
            space: LibbookAreaRecord(
              id: 'area',
              name: '一层',
              areaName: '一层',
              premisesId: key.premisesId,
              storeyId: '',
              freeNum: 1,
              totalNum: 1,
              queryDate: _date,
            ),
          ),
        ],
        LibbookAreaDetailKey() => const [
          FeatureDetail(
            title: '开放',
            space: LibbookAreaScheduleRecord(
              id: 'area',
              name: '一层',
              days: [
                LibbookDaySchedulePresentation(
                  day: _date,
                  bookStart: '00:00',
                  bookEnd: '23:59',
                  bookClose: '23:59',
                  timeSlots: [
                    LibbookTimeSlotPresentation(
                      id: 'slot',
                      start: '09:00',
                      end: '10:00',
                      label: '上午',
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
        LibbookSeatsKey() => const [
          FeatureDetail(
            title: '座位',
            space: LibbookSeatRecord(
              id: 'seat',
              name: '座位',
              number: '01',
              status: 1,
              statusName: '空闲',
              areaId: 'area',
              queryDate: _date,
              segment: 'slot',
              startTime: '09:00',
              endTime: '10:00',
            ),
            actions: [
              LibbookReserveAction(
                areaId: 'area',
                seatId: 'seat',
                day: _date,
                segment: 'slot',
                startTime: '09:00',
                endTime: '10:00',
                eligibility: ActionEligibility.allowed,
              ),
            ],
          ),
        ],
        CgyySitesKey() => const [
          FeatureDetail(
            title: '主楼',
            space: CgyySiteRecord(
              id: 1,
              siteName: '研讨室',
              venueName: '主楼',
              campusName: '沙河',
            ),
          ),
        ],
        CgyyDayKey() => [
          const FeatureDetail(
            title: '日表',
            space: CgyyDayRecord(
              venueSiteId: 1,
              reservationDate: _date,
              availableDates: [_date],
              timeSlots: [],
              spaces: [],
            ),
          ),
          for (final id in [1, 2])
            FeatureDetail(
              title: '房间$id',
              space: CgyySlotRecord(
                venueSiteId: 1,
                reservationDate: _date,
                spaceId: id,
                spaceName: '房间$id',
                timeId: 1,
                beginTime: '09:00',
                endTime: '10:00',
              ),
              actions: [
                CgyyReserveAction(
                  venueSiteId: 1,
                  reservationDate: _date,
                  spaceId: id,
                  timeId: 1,
                  venueSpaceGroupId: null,
                  timeOrdinal: 0,
                  eligibility: ActionEligibility.allowed,
                ),
              ],
            ),
        ],
        CgyyOrderDetailKey() => [_order(key.orderId)],
        CgyyOrdersKey() => [_order(1)],
        LibbookBookingsKey() => [],
        _ => throw StateError('意外读取'),
      },
    );
  }
}

class _Writes extends LoanWrites {
  _Writes(this.client);
  final _Client client;
  @override
  Future<ActionResult> cgyySubmitReservation(
    CgyySubmitInput input, {
    ConnectionMode? expectedRoute,
  }) async {
    expect(expectedRoute, ConnectionMode.direct);
    final id = input.actions.single.spaceId;
    sent.add((id, input.theme));
    return ActionResult(
      operation: WriteOperation.cgyySubmitReservation,
      success: true,
      message: '成功',
      resolvedRoute: expectedRoute,
      cgyyReceipt: CgyyReservationReceipt(orderId: id),
    );
  }

  @override
  Future<ActionResult> cgyyCancelOrder(CgyyCancelAction action) async {
    sent.add(action.orderId);
    client.cancelled.add(action.orderId);
    return const ActionResult(
      operation: WriteOperation.cgyyCancelOrder,
      success: true,
      message: '成功',
      resolvedRoute: ConnectionMode.direct,
    );
  }
}

final _ui = AiBusinessInteraction(
  choose: (_) async => null,
  confirm: (_, _) async => false,
  venue: (form) async => CgyySubmitInput(
    actions: form.actions,
    phone: '合成号码',
    theme: '主题${form.actions.single.spaceId}',
    purposeType: 1,
    joinerNum: 2,
    activityContent: '讨论',
    joiners: '合成参与者',
    isPhilosophySocialSciences: false,
    isOffSchoolJoiner: false,
  ),
);

void main() {
  late AgentHostResourceStore resources;
  late AgentSpacesAdapter adapter;
  late _Writes writes;
  setUp(() {
    resources = AgentHostResourceStore();
    final client = _Client();
    writes = _Writes(client);
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    adapter = AgentSpacesAdapter(store, writes, _ui);
  });
  tearDown(() => resources.close());
  Future<BridgeAgentReply> call(BridgeAgentHostCall request) =>
      adapter.call(request, resources, _valid);
  Future<BridgeCampusPrepared> prepare(
    BridgeAgentSpace row,
    BridgeCampusOperation kind,
  ) async => (await call(
    BridgeAgentHostCall(
      kind: BridgeAgentHostKind.prepare,
      campusRequest: BridgeCampusRequest(kind: kind, space: row),
    ),
  )).campusPrepared!;
  Future<BridgeAgentSpaces> search(
    BridgeSpaceScope scope, [
    String? campus,
  ]) async => (await call(
    BridgeAgentHostCall(
      kind: BridgeAgentHostKind.read,
      campusRequest: BridgeCampusRequest(
        kind: BridgeCampusOperation.spaces,
        filter: BridgeSpaceQuery(
          scope: scope,
          date: _date,
          campuses: campus == null
              ? null
              : campus == '北京'
              ? ['北京', '沙河', '学院路']
              : [campus],
        ),
      ),
    ),
  )).spaces!;
  test('主馆按北京筛选，杭州和沙河独立匹配', () async {
    for (final (campus, expected) in [
      ('北京', {'主馆': '北京', '沙河馆': '沙河'}),
      ('杭州', {'杭州图书馆': '杭州'}),
      ('沙河', {'沙河馆': '沙河'}),
    ]) {
      final page = await search(BridgeSpaceScope.librarySeats, campus);
      expect({for (final row in page.items) row.site: row.campus}, expected);
    }
  });
  test('单个场馆源不可用仍返回其余场馆，认证失效则上报', () async {
    writes.client.hangzhouError = const UiError(
      code: UbaaErrorCode.networkError,
      title: '测试',
      message: '不可用',
    );
    final page = await search(BridgeSpaceScope.venues);
    expect(page.items, isNotEmpty);
    expect(page.missingSources, ['hangzhou']);
    writes.client.hangzhouError = const UiError(
      code: UbaaErrorCode.authenticationRequired,
      title: '测试',
      message: '需要认证',
    );
    await expectLater(
      search(BridgeSpaceScope.venues),
      throwsA(
        isA<UiError>().having(
          (error) => error.code,
          '认证状态',
          UbaaErrorCode.authenticationRequired,
        ),
      ),
    );
  });
  test('指定学院路时不读取沙河场馆的日表', () async {
    final page = await search(BridgeSpaceScope.venues, '学院路');
    expect(writes.client.dayReads, 0);
    expect(page.items, isEmpty);
    expect(page.missingSources, isEmpty);
  });
  test('北京场馆查询包含沙河校区', () async {
    final rows = (await call(
      const BridgeAgentHostCall(
        kind: BridgeAgentHostKind.read,
        campusRequest: BridgeCampusRequest(
          kind: BridgeCampusOperation.spaces,
          filter: BridgeSpaceQuery(
            scope: BridgeSpaceScope.venues,
            date: _date,
            campuses: ['北京', '学院路', '沙河'],
          ),
        ),
      ),
    )).spaces!.items;
    expect(rows.map((row) => row.campus), contains('沙河'));
  });
  test('两笔预约逆序消费各自表单，已消费的许可不能再次提交', () async {
    final rows = (await call(
      const BridgeAgentHostCall(
        kind: BridgeAgentHostKind.read,
        campusRequest: BridgeCampusRequest(
          kind: BridgeCampusOperation.spaces,
          filter: BridgeSpaceQuery(
            scope: BridgeSpaceScope.venues,
            date: _date,
            campuses: ['沙河'],
          ),
        ),
      ),
    )).spaces!.items;
    final first = await prepare(rows.first, BridgeCampusOperation.reserve);
    final second = await prepare(rows.last, BridgeCampusOperation.reserve);
    expect(first.hostResourceToken, isNot(second.hostResourceToken));
    for (final form in [second, first]) {
      final reply = await call(_submit(form));
      expect(reply.orderCheck!.actual.id, form.request.space!.id);
    }
    expect(
      (await call(_submit(first))).outcome!.kind,
      BridgeWriteOutcomeKind.rejected,
    );
    expect(writes.sent, [(2, '主题2'), (1, '主题1')]);
  });
  test('取消后只读核对原订单，不再次调用取消', () async {
    final rows = (await call(
      const BridgeAgentHostCall(
        kind: BridgeAgentHostKind.read,
        campusRequest: BridgeCampusRequest(
          kind: BridgeCampusOperation.spaces,
          filter: BridgeSpaceQuery(scope: BridgeSpaceScope.myBookings),
        ),
      ),
    )).spaces!.items;
    final item = rows.first;
    final form = await prepare(item, BridgeCampusOperation.cancel);
    expect((await call(_submit(form))).orderCheck!.cancelled, isTrue);
    final check = await call(
      BridgeAgentHostCall(
        kind: BridgeAgentHostKind.read,
        campusRequest: BridgeCampusRequest(
          kind: BridgeCampusOperation.checkSpace,
          space: item,
          cancel: true,
        ),
      ),
    );
    expect(check.orderCheck!.actual.id, item.id);
    expect(writes.sent, [1]);
  });
  test('续借核对保留原借阅身份，未见新应还日时不签发回执', () async {
    const loan = BridgeAgentLoan(
      id: '借阅甲',
      title: '物理',
      dueDate: _date,
      remaining: 1,
      renewTimes: 0,
      overdue: false,
      route: 'direct',
    );
    var row = loan;
    var count = 0;
    final loans = AgentLoansAdapter(
      read: (pinned) async {
        expect(pinned, isTrue);
        return [row];
      },
      prepare: (_) async => row,
      send: (request) async {
        count++;
        expect(request.dueDate, _date);
        return const ActionResult(
          operation: WriteOperation.libraryLoanRenew,
          success: true,
          message: '成功',
          resolvedRoute: ConnectionMode.direct,
        );
      },
    );
    final form = await loans.call(
      const BridgeAgentHostCall(
        kind: BridgeAgentHostKind.prepare,
        campusRequest: BridgeCampusRequest(
          kind: BridgeCampusOperation.renew,
          loan: loan,
        ),
      ),
      resources,
      _valid,
    );
    final sent = await loans.call(
      _submit(form.campusPrepared!),
      resources,
      _valid,
    );
    expect(sent.renewalBaseline, loan);
    expect(sent.loans!.single, loan);
    expect(sent.outcome, isNull);
    row = const BridgeAgentLoan(
      id: '借阅甲',
      title: '物理',
      dueDate: '2027-01-18',
      remaining: 0,
      renewTimes: 1,
      overdue: false,
      route: 'direct',
    );
    final check = await loans.call(
      const BridgeAgentHostCall(
        kind: BridgeAgentHostKind.read,
        campusRequest: BridgeCampusRequest(
          kind: BridgeCampusOperation.checkLoan,
          loan: loan,
        ),
      ),
      resources,
      _valid,
    );
    expect(check.loans!.single.dueDate, '2027-01-18');
    expect(count, 1);
  });
}
