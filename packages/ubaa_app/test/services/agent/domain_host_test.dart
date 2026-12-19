import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/bridge/bridge_adapter.dart'
    show RequestCancellation;
import 'package:ubaa_app/src/services/agent/adapters/domain_host.dart';
import 'package:ubaa_app/src/services/agent/host_resources.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/fake_bridge.dart';
import '../business_fixture.dart';

const _evaluation = FeatureResult.success(
  resolvedRoute: ConnectionMode.direct,
  details: [
    FeatureDetail(
      title: '物理',
      presentation: EvaluationCoursePresentation(
        courseId: 'course',
        isEvaluated: false,
      ),
      actions: [
        EvaluationSubmitAction(
          eligibility: ActionEligibility.allowed,
          target: EvaluationSubmitTarget(
            rwid: 'rw',
            wjid: 'wj',
            kcdm: 'course',
          ),
        ),
      ],
    ),
  ],
);

class _Scans implements CloudPrintService {
  @override
  bool get isCurrent => true;
  final removed = <String>[];
  @override
  Future<List<UiError?>> delete(List<String> ids, {required bool scans}) async {
    expect(scans, isTrue);
    removed.addAll(ids);
    return [null];
  }

  @override
  Future<List<PrintDocument>> documents({required bool scans}) async {
    expect(scans, isTrue);
    if (removed.isNotEmpty) return [];
    return const [
      PrintDocument(
        id: '2',
        name: '扫描.pdf',
        date: '20261214',
        time: '120000',
        expired: false,
      ),
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      fail('意外调用 ${invocation.memberName}');
}

class _Drive extends Fake implements BhpanService {
  ConnectionMode route = ConnectionMode.direct;
  @override
  Future<BhpanPage> read(BhpanRead query) async {
    final root = query.view == BhpanReadView.personalRoot;
    final trash = query.view == BhpanReadView.recycle;
    if (!root && !trash) expect(query.target, 'root');
    return BhpanPage(
      items: [
        BhpanItem(
          handle: root ? 'root' : 'item',
          name: root ? '个人' : '笔记.txt',
          kind: root ? BhpanItemKind.folder : BhpanItemKind.file,
          scope: trash ? BhpanScope.recycle : BhpanScope.personal,
        ),
      ],
      range: BhpanListRange.unknown,
      route: route,
      fetchedAt: DateTime(2026),
    );
  }
}

class _Writes extends HandoffWrites {
  @override
  Future<ActionResult> bhpanWrite(BhpanMutation request) =>
      record(request, WriteOperation.bhpan);
}

class _Actions extends Fake implements AssistantHostActions {
  _Actions(this.sent);
  final List<String> sent;
  @override
  Future<AssistantAction?> openPage(String page) async =>
      AssistantAction('导航', () async {
        sent.add(page);
        return '已打开';
      });
  @override
  Future<AssistantAction?> updateSetting(String setting, String value) async {
    if (setting != 'theme' || value != 'dark') return null;
    return AssistantAction('切换深色模式', () async {
      sent.add(value);
      return '已切换';
    });
  }
}

class _Client extends FakeBridgeSessionClient {
  @override
  final _Drive bhpan = _Drive();
  @override
  final _Scans cloudPrint = _Scans();
  @override
  Future<Object?> fetchCoreSlot(
    CoreSlotId id, {
    String? scopeKey,
    bool forceRefresh = false,
    RequestCancellation? cancellation,
  }) async {
    expect(forceRefresh, isTrue);
    if (id == CoreSlotId.ygdk) {
      return businessPage(const [
        FeatureDetail(
          title: '长跑',
          presentation: YgdkItemPresentation(itemId: 2, name: '长跑'),
          actions: [
            YgdkSubmitAction(
              classifyId: 1,
              itemId: 2,
              eligibility: ActionEligibility.allowed,
            ),
          ],
        ),
      ]);
    }
    expect(id, CoreSlotId.evaluation);
    return _evaluation;
  }
}

class _Fixture {
  late final store = ResourceStore(client: client, accountId: client.accountId);
  final resources = AgentHostResourceStore();
  final writes = _Writes();
  final client = _Client();
  final sent = <String>[];
  late final AgentDomainHost adapter;
  _Fixture() {
    store.accountScopeSnapshot = const AccountScope(
      academic: StudentKind.undergraduate,
      detectedCampus: CampusArea.beijing,
    );
    addTearDown(client.dispose);
    addTearDown(store.dispose);
    addTearDown(resources.close);
    adapter = AgentDomainHost(
      store,
      client,
      writes,
      AiBusinessInteraction(
        choose: (_) => throw StateError('未预期选择'),
        confirm: (_, _) => throw StateError('不能重复确认'),
        sport: (items) async => YgdkSubmitInput(
          action: items.single.action<YgdkSubmitAction>()!,
          startTime: '09:00',
          endTime: '10:00',
          shareToSquare: false,
          photo: const YgdkPhotoInput(
            bytes: [0],
            fileName: 'private.png',
            mimeType: 'image/png',
          ),
        ),
      ),
      _Actions(sent),
      () => client.accountId,
    );
  }
  Future<BridgeAgentReply> call(
    Object request, {
    BridgeActionPrepared? submit,
  }) => adapter.call(
    BridgeAgentHostCall(
      kind: submit != null
          ? BridgeAgentHostKind.submit
          : request is BridgeAcademicRequest && request.action == null ||
                request is BridgeCampusInfoRequest ||
                request is BridgeAppRequest &&
                    request.action == BridgeAppAction.openPage
          ? BridgeAgentHostKind.read
          : BridgeAgentHostKind.prepare,
      academic: request is BridgeAcademicRequest ? request : null,
      campusInfo: request is BridgeCampusInfoRequest ? request : null,
      app: request is BridgeAppRequest ? request : null,
      files: request is BridgeFilesRequest ? request : null,
      exercise: request is BridgeExerciseRequest
          ? submit?.exercise ?? request
          : null,
      hostResourceToken: submit?.hostResourceToken,
    ),
    resources,
    () async => true,
  );
}

void main() {
  test('打开页面直接执行，无需准备写入资源', () async {
    final fixture = _Fixture();
    final result = await fixture.call(
      const BridgeAppRequest(action: BridgeAppAction.openPage, page: 'agenda'),
    );
    expect(result.kind, BridgeAgentReplyKind.read);
    expect(result.outcome!.kind, BridgeWriteOutcomeKind.verified);
    expect(fixture.sent, ['agenda']);
  });
  test('单门评教复核原目标，未知结果不重发', () async {
    final fixture = _Fixture();
    fixture.store.evaluation.seed(
      _evaluation,
      updatedAt: fixture.store.currentTimestamp(),
    );
    final rows = await fixture.call(
      const BridgeAcademicRequest(scope: BridgeAcademicScope.evaluations),
    );
    final target = rows.academicPage!.evaluations!.single.target;
    expect(target.title, '物理');
    final request = BridgeAcademicRequest(
      action: BridgeAcademicAction.submitEvaluation,
      scope: BridgeAcademicScope.evaluations,
      target: target,
    );
    final form = (await fixture.call(request)).actionPrepared!;
    expect(fixture.writes.sent, isEmpty);
    expect(
      (await fixture.call(request, submit: form)).outcome!.kind,
      BridgeWriteOutcomeKind.unknown,
    );
    expect(
      (await fixture.call(request, submit: form)).outcome!.kind,
      BridgeWriteOutcomeKind.rejected,
    );
    expect(fixture.writes.sent, hasLength(1));
  });
  test('阳光进度读取学校统计，不从记录列表推算', () async {
    final fixture = _Fixture();
    fixture.store.ygdk.seed(
      const FeatureResult.success(
        overview: YgdkOverview(
          termCount: 4,
          termTarget: 10,
          classifyId: 1,
          classifyName: '运动',
          defaultItemId: 2,
          defaultItemName: '长跑',
        ),
      ),
      updatedAt: fixture.store.currentTimestamp(),
    );
    final result = await fixture.call(
      const BridgeCampusInfoRequest(
        scope: BridgeCampusInfoScope.exerciseProgress,
      ),
    );
    expect(result.campusInfoPage!.exerciseProgress!.single.completedCount, 4);
  });
  test('打卡照片只留在宿主，轮次结束后令牌失效', () async {
    final fixture = _Fixture();
    const request = BridgeExerciseRequest();
    final form = (await fixture.call(request)).actionPrepared!;
    expect(form.confirmation.target, contains('长跑'));
    expect(form.confirmation.target, isNot(contains('private.png')));
    expect(form.hostResourceToken, startsWith('resource_'));
    fixture.resources.close();
    final result = await fixture.call(request, submit: form);
    expect(result.outcome!.kind, BridgeWriteOutcomeKind.rejected);
    expect(fixture.writes.sent, isEmpty);
  });
  test('确认后删除扫描件并回读核对', () async {
    final fixture = _Fixture();
    const request = BridgeFilesRequest(
      action: BridgeFilesAction.deleteScan,
      scope: BridgeFilesScope.cloudPrint,
      target: BridgeFileEntry(
        id: '2',
        parent: '',
        name: '扫描.pdf',
        folder: false,
        updatedAt: '20261214',
        kind: 'scan',
        view: BridgeFilesView.scans,
        available: true,
      ),
    );
    final form = (await fixture.call(request)).actionPrepared!;
    expect(form.confirmation.target, '扫描.pdf');
    expect(fixture.sent, isEmpty);
    final reply = await fixture.call(request, submit: form);
    expect(reply.outcome!.kind, BridgeWriteOutcomeKind.verified);
    expect(reply.outcome!.reason, isNull);
    expect(fixture.client.cloudPrint.removed, ['2']);
  });
  test('新建文件夹默认个人根目录，确认后才提交指定名称', () async {
    final fixture = _Fixture();
    const request = BridgeFilesRequest(
      action: BridgeFilesAction.createFolder,
      name: '期末复习',
    );
    final form = (await fixture.call(request)).actionPrepared!;
    expect(form.confirmation.consequence, contains('在根目录新建期末复习'));
    expect(fixture.writes.sent, isEmpty);
    final reply = await fixture.call(request, submit: form);
    expect(reply.outcome!.kind, BridgeWriteOutcomeKind.verified);
    final mutation = fixture.writes.sent.single as BhpanMutation;
    expect(
      (mutation.kind, mutation.target, mutation.name),
      (BhpanMutationKind.createFolder, 'root', '期末复习'),
    );
  });
  for (final (action, kind, trash) in [
    (BridgeFilesAction.rename, BhpanMutationKind.rename, false),
    (BridgeFilesAction.recycle, BhpanMutationKind.recycle, false),
    (BridgeFilesAction.restore, BhpanMutationKind.restore, true),
    (BridgeFilesAction.deleteForever, BhpanMutationKind.deleteForever, true),
  ]) {
    test('云盘 ${action.name} 复核文件和目录，已消费的确认不能重放', () async {
      final fixture = _Fixture();
      final request = BridgeFilesRequest(
        action: action,
        name: action == BridgeFilesAction.rename ? '复习.txt' : null,
        target: BridgeFileEntry(
          id: 'item',
          route: 'direct',
          parent: trash ? '' : 'root',
          name: '笔记.txt',
          folder: false,
          kind: 'file',
          available: true,
          view: trash ? BridgeFilesView.trash : BridgeFilesView.directory,
        ),
      );
      final form = (await fixture.call(request)).actionPrepared!;
      expect(fixture.writes.sent, isEmpty);
      expect(
        (await fixture.call(request, submit: form)).outcome!.kind,
        BridgeWriteOutcomeKind.verified,
      );
      expect(
        (await fixture.call(request, submit: form)).outcome!.kind,
        BridgeWriteOutcomeKind.rejected,
      );
      final mutation = fixture.writes.sent.single as BhpanMutation;
      expect(
        (mutation.kind, mutation.target, mutation.name),
        (kind, 'item', request.name),
      );
    });
  }
  test('确认后个人根目录路线变化不再新建', () async {
    final fixture = _Fixture();
    const request = BridgeFilesRequest(
      action: BridgeFilesAction.createFolder,
      name: '复习',
    );
    final form = (await fixture.call(request)).actionPrepared!;
    fixture.client.bhpan.route = ConnectionMode.webvpn;
    expect(
      (await fixture.call(request, submit: form)).outcome!.kind,
      BridgeWriteOutcomeKind.rejected,
    );
    expect(fixture.writes.sent, isEmpty);
  });
  test('设置只允许白名单，取消释放表单且不能提交', () async {
    final fixture = _Fixture();
    await expectLater(
      fixture.call(
        const BridgeAppRequest(
          action: BridgeAppAction.updateSetting,
          setting: 'theme',
          value: 'clearCache',
        ),
      ),
      throwsFormatException,
    );
    const request = BridgeAppRequest(
      action: BridgeAppAction.updateSetting,
      setting: 'theme',
      value: 'dark',
    );
    final form = (await fixture.call(request)).actionPrepared!;
    expect(fixture.sent, isEmpty);
    fixture.resources.close();
    expect(
      (await fixture.call(request, submit: form)).outcome!.kind,
      BridgeWriteOutcomeKind.rejected,
    );
    expect(fixture.sent, isEmpty);
    final next = _Fixture();
    final active = (await next.call(request)).actionPrepared!;
    expect(
      (await next.call(request, submit: active)).outcome!.kind,
      BridgeWriteOutcomeKind.verified,
    );
    expect(next.sent, ['dark']);
  });
}
