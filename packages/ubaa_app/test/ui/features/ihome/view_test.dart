import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_app/src/ui/features/ihome/view.dart';

IhomeAppeal appeal(
  int id, {
  String content = '测试诉求',
  bool isMine = false,
  bool canEvaluate = false,
  bool followed = false,
  bool supported = false,
  List<IhomeReply> replies = const [
    IhomeReply(content: '官方回复内容', department: '服务中心', createdAt: '2026-10-25'),
  ],
  List<IhomeHistory> history = const [],
}) => IhomeAppeal(
  id: id,
  content: content,
  status: '已回复',
  category: '校园服务',
  publishedAt: '2026-10-25',
  departments: const ['服务中心'],
  isMine: isMine,
  canEvaluate: canEvaluate,
  isFollowed: followed,
  isSupported: supported,
  followCount: 1,
  supportCount: 2,
  replies: replies,
  evaluations: const [],
  history: history,
);
ReadResult<IhomePage> page(
  int id, {
  int current = 1,
  int lastPage = 1,
  String content = '测试诉求',
}) => ReadResult(
  data: IhomePage(
    entries: [
      IhomeEntry(appeal: appeal(id, content: content), evaluation: null),
    ],
    page: current,
    lastPage: lastPage,
    total: lastPage,
  ),
  resolvedRoute: ConnectionMode.webVpn,
);

class Service implements IhomeService {
  final queries = <IhomeQuery>[];
  Future<ReadResult<IhomePage>> Function(IhomeQuery)? load;
  Future<ReadResult<IhomeConfig>> Function()? loadConfig;
  Future<ReadResult<void>> Function()? onAcceptAgreement;
  Future<ReadResult<void>> Function(
    IhomeCreateAppealRequest request,
    ConnectionMode expectedRoute,
  )?
  onCreateAppeal;
  Future<ReadResult<IhomePendingEvaluationDepartment?>> Function(int appealId)?
  onWaitEvaluationDepartment;
  Future<ReadResult<IhomePendingEvaluationDepartment?>> Function(
    IhomeSubmitEvaluationRequest request,
    ConnectionMode expectedRoute,
  )?
  onSubmitEvaluation;
  int detailCalls = 0;
  int agreeCalls = 0;
  int configCalls = 0;
  IhomeAppeal? detailValue;
  final writes = <(int, IhomeReaction, bool, ConnectionMode)>[];
  final createCalls = <(IhomeCreateAppealRequest, ConnectionMode)>[];
  final waitEvaluationCalls = <int>[];
  final evaluationCalls = <(IhomeSubmitEvaluationRequest, ConnectionMode)>[];
  bool failWrite = false;
  ConnectionMode? responseRoute;
  @override
  Future<ReadResult<IhomePage>> page(IhomeQuery q) async {
    queries.add(q);
    return load?.call(q) ??
        Future.value(
          ReadResult(
            data: IhomePage(
              entries: [IhomeEntry(appeal: appeal(42), evaluation: null)],
              page: 1,
              lastPage: 1,
              total: 1,
            ),
            resolvedRoute: ConnectionMode.webVpn,
          ),
        );
  }

  @override
  Future<ReadResult<IhomeConfig>> config() async {
    configCalls++;
    return loadConfig?.call() ??
        const ReadResult(
          data: IhomeConfig(
            supportEnabled: true,
            supportLabel: '支持',
            appealTitle: '我要提诉求',
            appealPrompt: '请描述具体问题',
            openToUsersEnabled: true,
            anonymousEnabled: true,
            distributionDepartment: '接诉中心',
            categories: [
              IhomeCategory(id: 7, name: '生活服务', desc: '宿管、餐饮、校园卡等'),
            ],
          ),
          resolvedRoute: ConnectionMode.webVpn,
        );
  }

  @override
  Future<ReadResult<IhomeAppeal>> detail(int id, {bool mine = false}) async {
    detailCalls++;
    return ReadResult(
      data:
          detailValue ??
          appeal(
            id,
            history: const [
              IhomeHistory(content: '已分办', createdAt: '2026-10-25'),
            ],
          ),
      resolvedRoute: ConnectionMode.webVpn,
    );
  }

  @override
  Future<ReadResult<List<IhomeNotice>>> notices() async => const ReadResult(
    data: [IhomeNotice(id: 8, title: '通知', content: '', date: '2026-10-25')],
    resolvedRoute: ConnectionMode.webVpn,
  );
  @override
  Future<ReadResult<IhomeNotice>> notice(int id) async => ReadResult(
    data: IhomeNotice(id: id, title: '通知', content: '公告正文', date: '2026-10-25'),
    resolvedRoute: ConnectionMode.webVpn,
  );
  @override
  Future<ReadResult<void>> acceptAgreement() async {
    agreeCalls++;
    return onAcceptAgreement?.call() ??
        const ReadResult<void>(
          data: null,
          resolvedRoute: ConnectionMode.webVpn,
        );
  }

  @override
  Future<ReadResult<IhomeAppeal>> setReaction(
    int id,
    IhomeReaction reaction,
    bool enabled,
    ConnectionMode route,
  ) async {
    writes.add((id, reaction, enabled, route));
    if (failWrite)
      throw const UiError(
        code: UbaaErrorCode.outcomeUnknown,
        title: '结果未知',
        message: '操作结果未确认，请刷新详情后核对',
      );
    return ReadResult(
      data: appeal(
        id,
        followed: reaction == IhomeReaction.follow && enabled,
        supported: reaction == IhomeReaction.support && enabled,
      ),
      resolvedRoute: responseRoute ?? route,
    );
  }

  @override
  Future<ReadResult<void>> createAppeal(
    IhomeCreateAppealRequest request,
    ConnectionMode expectedRoute,
  ) async {
    createCalls.add((request, expectedRoute));
    if (onCreateAppeal case final handler?) {
      return handler(request, expectedRoute);
    }
    return ReadResult<void>(
      data: null,
      resolvedRoute: responseRoute ?? expectedRoute,
    );
  }

  @override
  Future<ReadResult<IhomePendingEvaluationDepartment?>>
  waitEvaluationDepartment(int appealId) async {
    waitEvaluationCalls.add(appealId);
    if (onWaitEvaluationDepartment case final handler?) {
      return handler(appealId);
    }
    return const ReadResult(
      data: IhomePendingEvaluationDepartment(code: 'dept_a', name: '后勤服务中心'),
      resolvedRoute: ConnectionMode.webVpn,
    );
  }

  @override
  Future<ReadResult<IhomePendingEvaluationDepartment?>> submitEvaluation(
    IhomeSubmitEvaluationRequest request,
    ConnectionMode expectedRoute,
  ) async {
    evaluationCalls.add((request, expectedRoute));
    if (onSubmitEvaluation case final handler?) {
      return handler(request, expectedRoute);
    }
    return ReadResult(
      data: null,
      resolvedRoute: responseRoute ?? expectedRoute,
    );
  }
}

Future<void> mount(
  WidgetTester tester,
  Service service, {
  Object? scope,
  bool connecting = false,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: TargetPlatform.macOS),
      home: Scaffold(
        body: IhomeView(
          service: service,
          scopeKey: scope,
          connecting: connecting,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('同账号服务恢复保留已展开内容，恢复期间禁止关注操作', (tester) async {
    final previous = Service();
    await mount(tester, previous, scope: 'fixture');
    await tester.tap(find.text('查看详情'));
    await tester.pumpAndSettle();
    expect(find.text('已分办'), findsOneWidget);
    final next = Service();
    await mount(tester, next, scope: 'fixture', connecting: true);
    expect(find.text('测试诉求'), findsOneWidget);
    expect(find.text('已分办'), findsOneWidget);
    expect(next.queries, isEmpty);
    expect(
      tester
          .widget<IconButton>(
            find.byWidgetPredicate(
              (widget) => widget is IconButton && widget.tooltip == '关注',
            ),
          )
          .onPressed,
      isNull,
    );
    await mount(tester, next, scope: 'fixture');
    expect(next.detailCalls, 1);
    expect(find.text('已分办'), findsOneWidget);
  });

  testWidgets('iHome 空列表下拉刷新且按钮加入同一进行中读取', (tester) async {
    final service = Service()
      ..load = (_) async => const ReadResult(
        data: IhomePage(entries: [], page: 1, lastPage: 1, total: 0),
        resolvedRoute: ConnectionMode.direct,
      );
    await mount(tester, service);
    final before = service.queries.length;
    final gate = Completer<ReadResult<IhomePage>>();
    service.load = (_) => gate.future;
    await tester.drag(find.byType(ListView), const Offset(0, 350));
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.byTooltip('刷新'));
    await tester.pump();
    expect(service.queries, hasLength(before + 1));
    gate.complete(page(10));
    await tester.pumpAndSettle();
    expect(find.text('测试诉求'), findsOneWidget);
  });

  testWidgets('长诉求和多条回复完整展示且点击复制不触发详情', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final content = List.generate(8, (i) => '诉求第$i段：完整展示并支持选择复制。').join('\n');
    final reply = List.generate(6, (i) => '回复第$i段：说明处理结果和后续安排。').join('\n');
    final service = Service()
      ..load = (q) async => ReadResult(
        data: IhomePage(
          entries: [
            IhomeEntry(
              appeal: appeal(
                42,
                content: content,
                replies: [
                  IhomeReply(content: reply, department: '服务中心', createdAt: ''),
                  const IhomeReply(
                    content: '第二条完整回复',
                    department: '另一部门',
                    createdAt: '',
                  ),
                ],
              ),
              evaluation: null,
            ),
          ],
          page: 1,
          lastPage: 1,
          total: 1,
        ),
        resolvedRoute: ConnectionMode.direct,
      );
    await mount(tester, service);
    final copied = _mockClipboard();
    for (final value in [content, '服务中心：$reply', '另一部门：第二条完整回复']) {
      final text = find.text(value);
      await tester.ensureVisible(text);
      await tester.tap(text);
      await tester.pumpAndSettle();
      expect(service.detailCalls, 0);
      final editable = find.byWidgetPredicate(
        (widget) => widget is EditableText && widget.controller.text == value,
      );
      final state = tester.state<EditableTextState>(editable);
      final render = state.renderEditable;
      expect(
        render.getLocalRectForCaret(TextPosition(offset: value.length)).bottom,
        lessThanOrEqualTo(render.size.height + 1),
      );
      state.selectAll(SelectionChangedCause.keyboard);
      state.copySelection(SelectionChangedCause.keyboard);
      await tester.pump();
      expect(copied(), value);
      expect(service.detailCalls, 0);
    }
  });
  testWidgets('查看详情只追加进度，保持原回复布局与搜索并支持刷新及原位收起', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final service = Service()
      ..detailValue = appeal(
        42,
        content: '详情响应中的其他正文',
        replies: const [
          IhomeReply(content: '详情中的不同回复', department: '其他部门', createdAt: ''),
        ],
        history: const [IhomeHistory(content: '已分办', createdAt: '2026-10-25')],
      );
    await mount(tester, service);
    await tester.enterText(find.byType(TextField), '校园');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    final reads = service.queries.length;
    final reply = find.text('服务中心：官方回复内容');
    final position = tester.getTopLeft(reply);
    final size = tester.getSize(reply);
    await tester.tap(find.text('查看详情'));
    await tester.pumpAndSettle();
    expect(service.detailCalls, 1);
    expect(find.text('校园'), findsOneWidget);
    expect(find.text('已分办'), findsOneWidget);
    expect(tester.getTopLeft(reply), position);
    expect(tester.getSize(reply), size);
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    expect(service.detailCalls, 2);
    expect(service.queries.length, reads + 1);
    await tester.tap(find.text('收起详情'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(reply), position);
    await tester.tap(find.text('查看详情'));
    await tester.pumpAndSettle();
    expect(service.detailCalls, 2);
  });
  testWidgets('列表支持无需打开详情并更新按钮状态', (tester) async {
    final service = Service();
    await mount(tester, service);
    await _confirmReaction(
      tester,
      '支持',
      expectNoDetail: () {
        expect(service.detailCalls, 0);
      },
    );
    expect(service.writes, [
      (42, IhomeReaction.support, true, ConnectionMode.webVpn),
    ]);
    expect(find.byTooltip('取消支持'), findsOneWidget);
  });
  testWidgets('同一诉求的不同评价均保留且刷新失败保留内容', (tester) async {
    final service = Service();
    service.load = (q) async => ReadResult(
      data: IhomePage(
        entries: [
          for (final id in [1, 2])
            IhomeEntry(
              appeal: appeal(42),
              evaluation: IhomeEvaluation(
                id: id,
                department: '服务中心',
                speed: 5,
                satisfaction: 5,
                degree: 5,
                content: '评价$id',
                createdAt: '',
              ),
            ),
        ],
        page: 1,
        lastPage: 1,
        total: 2,
      ),
      resolvedRoute: ConnectionMode.direct,
    );
    await mount(tester, service);
    await tester.tap(find.text('我的评价'));
    await tester.pumpAndSettle();
    expect(find.text('我的评价：评价1'), findsOneWidget);
    expect(find.text('我的评价：评价2'), findsOneWidget);
    service.load = (q) async => throw StateError('模拟断网');
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    expect(find.text('我的评价：评价1'), findsOneWidget);
  });
  testWidgets('搜索提交到服务且切换个人列表清除公共筛选', (tester) async {
    final service = Service();
    await mount(tester, service);
    await tester.enterText(find.byType(TextField), '校园 回复');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(service.queries.last.keyword, '校园 回复');
    await tester.tap(find.text('我的诉求'));
    await tester.pumpAndSettle();
    expect(service.queries.last.scope, IhomeScope.mine);
    expect(service.queries.last.keyword, '');
    expect(service.queries.last.page, 1);
  });
  testWidgets('迟到的公共搜索不会覆盖已切换的个人列表', (tester) async {
    final service = Service();
    await mount(tester, service);
    final delayed = Completer<ReadResult<IhomePage>>();
    service.load = (q) => q.scope == IhomeScope.public
        ? delayed.future
        : Future.value(page(9, content: '我的诉求内容'));
    await tester.enterText(find.byType(TextField), '延迟');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    await tester.tap(find.text('我的诉求'));
    await tester.pumpAndSettle();
    delayed.complete(page(8, content: '迟到的公共内容'));
    await tester.pumpAndSettle();
    expect(find.text('我的诉求内容'), findsOneWidget);
    expect(find.text('迟到的公共内容'), findsNothing);
  });
  testWidgets('iHome 首屏不足一屏时按共享样本自动续载次页', (tester) async {
    final json =
        jsonDecode(
              File(
                '../../fixtures/business_contracts/boundaries.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    final row = (json['paging'] as List).cast<List>().singleWhere(
      (row) => row.first == 'ihome',
    );
    final samples = <int, int>{
      for (final [request as int, display as int?]
          in (row[4] as List).cast<List>())
        if (display != null) request: display,
    };
    final service = Service()
      ..load = (query) async {
        final display = samples[query.page]!;
        return page(
          display,
          current: display,
          lastPage: samples.length,
          content: '诉求样本 $display',
        );
      };
    await mount(tester, service);
    expect(find.text('诉求样本 1'), findsOneWidget);
    expect(find.text('诉求样本 2'), findsOneWidget);
    expect(service.queries.map((query) => (query.page, query.limit)), [
      for (final requested in samples.keys) (requested, row[3]),
    ]);
  });
  testWidgets('续页失败时保留首屏，手动重试只读取失败页', (tester) async {
    var failed = false;
    final service = Service()
      ..load = (query) async {
        if (query.page == 2 && !failed) {
          failed = true;
          throw const UiError(
            code: UbaaErrorCode.networkError,
            title: '网络不可用',
            message: '暂时无法加载下一页',
          );
        }
        return page(
          query.page,
          current: query.page,
          lastPage: 2,
          content: '诉求 ${query.page}',
        );
      };
    await mount(tester, service);
    expect(find.text('诉求 1'), findsOneWidget);
    expect(find.text('暂时无法加载下一页'), findsOneWidget);
    expect(service.queries.map((q) => q.page), [1, 2]);

    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(service.queries.map((q) => q.page), [1, 2, 2]);
    expect(find.text('诉求 1'), findsOneWidget);
    expect(find.text('诉求 2'), findsOneWidget);
  });
  testWidgets('上游重复首屏时终止分页并保留已显示诉求', (tester) async {
    final service = Service()..load = (_) async => page(42, lastPage: 3);
    await mount(tester, service);
    expect(service.queries.map((query) => (query.page, query.limit)), [
      (ihomeFirstPage, ihomeDefaultLimit),
      (ihomeFirstPage + 1, ihomeDefaultLimit),
    ]);
    expect(find.text('测试诉求'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
  });
  testWidgets('跨路线回执不能改变关注状态，只读核对一次且不重发', (tester) async {
    final service = Service()..responseRoute = ConnectionMode.direct;
    await mount(tester, service);
    await _confirmReaction(tester, '关注');
    expect(service.writes, [
      (42, IhomeReaction.follow, true, ConnectionMode.webVpn),
    ]);
    expect(service.detailCalls, 1);
    expect(find.byTooltip('取消关注'), findsNothing);
    expect(_reactionButton(tester, '关注').onPressed, isNull);
  });
  for (final confirmedFollowed in [true, false]) {
    testWidgets(
      '关注结果未知只读核对一次，${confirmedFollowed ? '确认后显示取消关注' : '未确认时锁定直到刷新'}',
      (tester) async {
        final service = Service()
          ..failWrite = true
          ..detailValue = confirmedFollowed ? appeal(42, followed: true) : null;
        await mount(tester, service);
        await _confirmReaction(
          tester,
          '关注',
          expectNoDetail: () {
            expect(service.detailCalls, 0);
            expect(service.writes, isEmpty);
          },
        );
        expect(service.writes, [
          (42, IhomeReaction.follow, true, ConnectionMode.webVpn),
        ]);
        expect(service.detailCalls, 1);
        if (confirmedFollowed) {
          expect(find.byTooltip('取消关注'), findsOneWidget);
        } else {
          expect(_reactionButton(tester, '关注').onPressed, isNull);
          await tester.tap(find.text('刷新'));
          await tester.pumpAndSettle();
          expect(_reactionButton(tester, '关注').onPressed, isNotNull);
        }
      },
    );
  }
  testWidgets('公告在窄屏列表内展开收起并保留页签', (tester) async {
    final service = Service();
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await mount(tester, service);
    // 窄屏页签单行横向滚动，末尾的“公告”需先滚入视野。
    await tester.ensureVisible(find.text('公告'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('公告'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('通知'));
    await tester.pumpAndSettle();
    expect(find.text('公告正文'), findsOneWidget);
    await tester.tap(find.text('通知'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('诉求广场'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('诉求广场'));
    await tester.pumpAndSettle();
    expect(find.text('测试诉求'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('多页刷新并行拉取第 2..N 页且配置槽位重开命中缓存', (tester) async {
    final store = ResourceStore();
    addTearDown(store.dispose);
    var configCalls = 0;
    final page2Refresh = Completer<ReadResult<IhomePage>>();
    var page3StartedBeforePage2Done = false;
    var refreshStarted = false;
    final service = _ConfigCountingService(onConfig: () => configCalls++)
      ..load = (q) async {
        if (refreshStarted && q.page == 2) return page2Refresh.future;
        if (refreshStarted && q.page == 3) {
          page3StartedBeforePage2Done = !page2Refresh.isCompleted;
        }
        return page(
          q.page,
          current: q.page,
          lastPage: 3,
          content: '诉求 ${q.page}',
        );
      };

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.macOS),
        home: Scaffold(
          body: IhomeView(service: service, store: store, scopeKey: 'acct-1'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(configCalls, 1);

    await tester.drag(find.byType(ListView), const Offset(0, -1000));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, 1000));
    await tester.pumpAndSettle();
    refreshStarted = true;
    await tester.tap(find.byTooltip('刷新'));
    await tester.pump();
    await tester.pump();
    expect(page3StartedBeforePage2Done, isTrue);
    page2Refresh.complete(page(2, current: 2, lastPage: 3, content: '诉求 2'));
    await tester.pumpAndSettle();

    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.macOS),
        home: Scaffold(
          body: IhomeView(service: service, store: store, scopeKey: 'acct-1'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(configCalls, 1);
  });

  testWidgets('iHome 返回 414 时展示官方用户须知并支持应用内同意后自动刷新', (tester) async {
    var agreed = false;
    final agreementRequired = UiError(
      code: UbaaErrorCode.businessRejected,
      kind: UbaaErrorKind.upstream,
      title: '需先同意 iHome 用户须知',
      message: '请先阅读并同意 iHome 用户须知后继续使用',
      diagnostic: ErrorDiagnostic.parse(
        '{"source":"crates/ubaa_core/src/features/ihome/mod.rs:128",'
        '"stage":"response","reason":"ihome_not_activated","status":414}',
      ),
    );
    final service = Service()
      ..load = (_) async {
        if (!agreed) throw agreementRequired;
        return page(42, content: '同意后的诉求');
      }
      ..loadConfig = () async {
        if (!agreed) throw agreementRequired;
        return const ReadResult(
          data: IhomeConfig(
            supportEnabled: true,
            supportLabel: '支持',
            appealTitle: '我要提诉求',
            appealPrompt: '请描述具体问题',
            openToUsersEnabled: false,
            anonymousEnabled: false,
            distributionDepartment: '接诉中心',
            categories: [IhomeCategory(id: 7, name: '生活服务', desc: '宿管、餐饮等')],
          ),
          resolvedRoute: ConnectionMode.webVpn,
        );
      }
      ..onAcceptAgreement = () async {
        agreed = true;
        return const ReadResult<void>(
          data: null,
          resolvedRoute: ConnectionMode.webVpn,
        );
      };

    await mount(tester, service);
    expect(find.text('需先同意 iHome 用户须知'), findsOneWidget);
    expect(find.textContaining('以上内容解释权归学生中心所有'), findsOneWidget);
    expect(find.text('同意用户须知并继续'), findsOneWidget);
    expect(find.text('请先阅读并同意 iHome 用户须知后继续使用'), findsNothing);

    await tester.tap(find.text('同意用户须知并继续'));
    await tester.pumpAndSettle();
    expect(service.agreeCalls, 1);
    expect(service.configCalls, 2);
    expect(find.text('同意后的诉求'), findsOneWidget);
    expect(find.text('全部分类'), findsOneWidget);
  });

  testWidgets('同意用户须知提交失败时不自动重试，重新检测只刷新不重发同意请求', (tester) async {
    var agreed = false;
    final agreementRequired = UiError(
      code: UbaaErrorCode.businessRejected,
      kind: UbaaErrorKind.upstream,
      title: '需先同意 iHome 用户须知',
      message: '请先阅读并同意 iHome 用户须知后继续使用',
      diagnostic: ErrorDiagnostic.parse(
        '{"source":"crates/ubaa_core/src/features/ihome/mod.rs:128",'
        '"stage":"response","reason":"ihome_not_activated","status":414}',
      ),
    );
    final service = Service()
      ..load = (_) async {
        if (!agreed) throw agreementRequired;
        return page(42, content: '已解锁诉求');
      }
      ..loadConfig = () async {
        if (!agreed) throw agreementRequired;
        return const ReadResult(
          data: IhomeConfig(
            supportEnabled: true,
            supportLabel: '支持',
            appealTitle: '我要提诉求',
            appealPrompt: '请描述具体问题',
            openToUsersEnabled: false,
            anonymousEnabled: false,
            distributionDepartment: null,
            categories: [],
          ),
          resolvedRoute: ConnectionMode.webVpn,
        );
      }
      ..onAcceptAgreement = () async {
        throw const UiError(
          code: UbaaErrorCode.networkError,
          title: '网络不可用',
          message: '请检查网络后重试',
        );
      };

    await mount(tester, service);
    await tester.tap(find.text('同意用户须知并继续'));
    await tester.pumpAndSettle();
    expect(service.agreeCalls, 1);
    expect(find.text('请检查网络后重试'), findsOneWidget);

    agreed = true;
    await tester.tap(find.text('重新检测'));
    await tester.pumpAndSettle();
    expect(service.agreeCalls, 1);
    expect(find.text('已解锁诉求'), findsOneWidget);
  });

  testWidgets('列表与配置返回相同错误时不重复渲染，重试时同步恢复配置', (tester) async {
    var fail = true;
    const error = UiError(
      code: UbaaErrorCode.networkError,
      title: '无法连接学校服务',
      message: '请检查网络后重试',
    );
    final service = Service()
      ..load = (_) async {
        if (fail) throw error;
        return page(42, content: '恢复后的诉求');
      }
      ..loadConfig = () async {
        if (fail) throw error;
        return const ReadResult(
          data: IhomeConfig(
            supportEnabled: true,
            supportLabel: '支持',
            appealTitle: '我要提诉求',
            appealPrompt: '请描述具体问题',
            openToUsersEnabled: false,
            anonymousEnabled: false,
            distributionDepartment: '接诉中心',
            categories: [IhomeCategory(id: 7, name: '生活服务', desc: '宿管、餐饮等')],
          ),
          resolvedRoute: ConnectionMode.webVpn,
        );
      };

    await mount(tester, service);
    expect(find.text('请检查网络后重试'), findsOneWidget);

    fail = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(service.configCalls, 2);
    expect(find.text('恢复后的诉求'), findsOneWidget);
    expect(find.text('全部分类'), findsOneWidget);
  });

  testWidgets('提诉求入口受默认受理部门、分类与连接状态门控', (tester) async {
    final noDept = Service()
      ..loadConfig = () async => const ReadResult(
        data: IhomeConfig(
          supportEnabled: false,
          supportLabel: '支持',
          appealTitle: '我要提诉求',
          appealPrompt: '请描述',
          openToUsersEnabled: false,
          anonymousEnabled: false,
          distributionDepartment: null,
          categories: [IhomeCategory(id: 7, name: '生活服务', desc: '')],
        ),
        resolvedRoute: ConnectionMode.webVpn,
      );
    await mount(tester, noDept);
    expect(find.byKey(const ValueKey('ihome-create')), findsNothing);

    final noCategory = Service()
      ..loadConfig = () async => const ReadResult(
        data: IhomeConfig(
          supportEnabled: false,
          supportLabel: '支持',
          appealTitle: '我要提诉求',
          appealPrompt: '请描述',
          openToUsersEnabled: false,
          anonymousEnabled: false,
          distributionDepartment: '接诉中心',
          categories: [],
        ),
        resolvedRoute: ConnectionMode.webVpn,
      );
    await mount(tester, noCategory);
    expect(find.byKey(const ValueKey('ihome-create')), findsNothing);

    final ready = Service();
    await mount(tester, ready);
    final createFinder = find.byKey(const ValueKey('ihome-create'));
    expect(createFinder, findsOneWidget);
    final button = tester.widget<FloatingActionButton>(createFinder);
    expect(button.onPressed, isNotNull);
    expect(button.tooltip, '我要提诉求');
  });

  testWidgets('提诉求按配置控制开关、校验空内容、确认后单次提交并切换至我的诉求', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final service = Service()
      ..loadConfig = () async => const ReadResult(
        data: IhomeConfig(
          supportEnabled: true,
          supportLabel: '支持',
          appealTitle: '我要提诉求',
          appealPrompt: '请输入诉求详情',
          openToUsersEnabled: true,
          anonymousEnabled: true,
          distributionDepartment: '接诉中心',
          categories: [
            IhomeCategory(id: 7, name: '生活服务', desc: '宿管、餐饮、校园卡等'),
            IhomeCategory(id: 8, name: '教学科研', desc: '课程与教务问题'),
          ],
        ),
        resolvedRoute: ConnectionMode.direct,
      );
    await mount(tester, service);
    await tester.tap(find.byKey(const ValueKey('ihome-create')));
    await tester.pumpAndSettle();

    expect(find.text('我要提诉求'), findsOneWidget);
    expect(find.text('宿管、餐饮、校园卡等'), findsOneWidget);
    expect(find.text('公开，其他同学可见'), findsOneWidget);
    expect(find.text('诉求将会被审核，审核通过后显示该诉求（一天限用一次）'), findsOneWidget);

    await tester.tap(find.text('提交诉求'));
    await tester.pumpAndSettle();
    expect(find.text('请输入诉求内容'), findsOneWidget);
    expect(service.createCalls, isEmpty);

    await tester.tap(find.text('教学科研'));
    await tester.pumpAndSettle();
    expect(find.text('课程与教务问题'), findsOneWidget);

    await tester.enterText(
      find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.hintText == '请输入诉求详情',
      ),
      '  希望延长自习室开放时间  ',
    );
    await Scrollable.ensureVisible(
      tester.element(find.text('公开可见')),
      alignment: 0.5,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('公开可见'));
    await tester.pumpAndSettle();
    await Scrollable.ensureVisible(
      tester.element(find.text('匿名发布')),
      alignment: 0.5,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('匿名发布'));
    await tester.pumpAndSettle();
    expect(find.text('仅自己可见'), findsOneWidget);

    await tester.tap(find.text('提交诉求'));
    await tester.pumpAndSettle();
    expect(find.text('确认提交诉求'), findsOneWidget);
    expect(find.textContaining('分类：教学科研'), findsOneWidget);
    expect(find.textContaining('可见性：仅自己可见'), findsOneWidget);
    expect(find.textContaining('匿名：是'), findsOneWidget);

    await tester.tap(find.text('提交'));
    await tester.pumpAndSettle();

    expect(service.createCalls, [
      (
        const IhomeCreateAppealRequest(
          categoryId: 8,
          content: '希望延长自习室开放时间',
          publicVisible: false,
          anonymous: true,
        ),
        ConnectionMode.direct,
      ),
    ]);
    expect(service.queries.last.scope, IhomeScope.mine);
  });

  testWidgets('提诉求隐藏未开启开关且结果未知时锁定表单并返回核对', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final service = Service()
      ..onCreateAppeal = (_, _) async {
        throw const UiError(
          code: UbaaErrorCode.outcomeUnknown,
          title: '结果未知',
          message: '提交结果未确认',
        );
      }
      ..loadConfig = () async => const ReadResult(
        data: IhomeConfig(
          supportEnabled: true,
          supportLabel: '支持',
          appealTitle: '我要提诉求',
          appealPrompt: '请输入诉求',
          openToUsersEnabled: false,
          anonymousEnabled: false,
          distributionDepartment: '接诉中心',
          categories: [IhomeCategory(id: 7, name: '生活服务', desc: '')],
        ),
        resolvedRoute: ConnectionMode.webVpn,
      );
    await mount(tester, service);
    await tester.tap(find.byKey(const ValueKey('ihome-create')));
    await tester.pumpAndSettle();

    expect(find.text('公开可见'), findsNothing);
    expect(find.text('匿名发布'), findsNothing);

    await tester.enterText(
      find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.hintText == '请输入诉求',
      ),
      '测试内容',
    );
    await tester.tap(find.text('提交诉求'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交'));
    await tester.pumpAndSettle();

    expect(service.createCalls, hasLength(1));
    expect(find.text('诉求提交结果未确认，请勿重复提交，返回「我的诉求」核对。'), findsOneWidget);
    expect(find.text('返回列表核对'), findsOneWidget);

    await tester.tap(find.text('返回列表核对'));
    await tester.pumpAndSettle();
    expect(service.queries.last.scope, IhomeScope.mine);
  });

  testWidgets('提诉求非未知错误保留表单可修改重试', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var fail = true;
    final service = Service()
      ..onCreateAppeal = (_, _) async {
        if (fail) {
          fail = false;
          throw const UiError(
            code: UbaaErrorCode.businessRejected,
            title: '提交被拒绝',
            message: '今日匿名次数已用完',
          );
        }
        return const ReadResult<void>(
          data: null,
          resolvedRoute: ConnectionMode.webVpn,
        );
      };
    await mount(tester, service);
    await tester.tap(find.byKey(const ValueKey('ihome-create')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.hintText == '请描述具体问题',
      ),
      '测试诉求',
    );
    await tester.tap(find.text('提交诉求'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交'));
    await tester.pumpAndSettle();

    expect(find.text('今日匿名次数已用完'), findsOneWidget);
    expect(find.text('提交诉求'), findsOneWidget);
    await tester.tap(find.text('提交诉求'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交'));
    await tester.pumpAndSettle();
    expect(service.createCalls, hasLength(2));
    expect(service.queries.last.scope, IhomeScope.mine);
  });

  testWidgets('去评价按钮仅在我的诉求且可评价时显示，支持多部门连续评价后刷新', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var step = 0;
    final service = Service()
      ..onWaitEvaluationDepartment = (_) async {
        return const ReadResult(
          data: IhomePendingEvaluationDepartment(code: 'dept_a', name: '部门甲'),
          resolvedRoute: ConnectionMode.direct,
        );
      }
      ..onSubmitEvaluation = (_, route) async {
        step++;
        return ReadResult(
          data: step == 1
              ? const IhomePendingEvaluationDepartment(
                  code: 'dept_b',
                  name: '部门乙',
                )
              : null,
          resolvedRoute: route,
        );
      }
      ..load = (q) async => ReadResult(
        data: IhomePage(
          entries: [
            IhomeEntry(
              appeal: appeal(
                42,
                content: '报修反馈',
                isMine: q.scope == IhomeScope.mine,
                canEvaluate: true,
              ),
              evaluation: null,
            ),
          ],
          page: 1,
          lastPage: 1,
          total: 1,
        ),
        resolvedRoute: ConnectionMode.webVpn,
      );
    await mount(tester, service);
    expect(find.text('去评价'), findsNothing);

    await tester.tap(find.text('我的诉求'));
    await tester.pumpAndSettle();
    final queriesBefore = service.queries.length;
    await tester.tap(find.text('去评价'));
    await tester.pumpAndSettle();

    expect(service.waitEvaluationCalls, [42]);
    expect(find.text('部门甲'), findsOneWidget);
    await tester.tap(find.byTooltip('响应时间 5 星'));
    await tester.tap(find.byTooltip('回复满意度 4 星'));
    await tester.tap(find.byTooltip('问题解决程度 5 星'));
    await tester.enterText(
      find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.hintText == '请输入评价内容（选填）',
      ),
      '响应及时',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交评价'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交'));
    await tester.pumpAndSettle();

    expect(find.textContaining('已完成对「部门甲」的评价'), findsOneWidget);
    expect(find.text('部门乙'), findsOneWidget);
    await tester.tap(find.byTooltip('响应时间 3 星'));
    await tester.tap(find.byTooltip('回复满意度 4 星'));
    await tester.tap(find.byTooltip('问题解决程度 4 星'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交评价'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交'));
    await tester.pumpAndSettle();

    expect(service.evaluationCalls, [
      (
        const IhomeSubmitEvaluationRequest(
          appealId: 42,
          departmentCode: 'dept_a',
          speed: 5,
          satisfaction: 4,
          degree: 5,
          content: '响应及时',
        ),
        ConnectionMode.direct,
      ),
      (
        const IhomeSubmitEvaluationRequest(
          appealId: 42,
          departmentCode: 'dept_b',
          speed: 3,
          satisfaction: 4,
          degree: 4,
          content: '',
        ),
        ConnectionMode.direct,
      ),
    ]);
    expect(service.queries.length, queriesBefore + 1);
  });

  testWidgets('评价页在已完成评价和结果未知时提供返回刷新', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var alreadyDone = true;
    final service = Service()
      ..onWaitEvaluationDepartment = (_) async {
        return ReadResult(
          data: alreadyDone
              ? null
              : const IhomePendingEvaluationDepartment(
                  code: 'dept_a',
                  name: '部门甲',
                ),
          resolvedRoute: ConnectionMode.webVpn,
        );
      }
      ..onSubmitEvaluation = (_, _) async {
        throw const UiError(
          code: UbaaErrorCode.outcomeUnknown,
          title: '结果未知',
          message: '评价结果未确认',
        );
      }
      ..load = (q) async => ReadResult(
        data: IhomePage(
          entries: [
            IhomeEntry(
              appeal: appeal(42, isMine: true, canEvaluate: true),
              evaluation: null,
            ),
          ],
          page: 1,
          lastPage: 1,
          total: 1,
        ),
        resolvedRoute: ConnectionMode.webVpn,
      );
    await mount(tester, service);
    await tester.tap(find.text('我的诉求'));
    await tester.pumpAndSettle();
    final queriesBefore = service.queries.length;

    await tester.tap(find.text('去评价'));
    await tester.pumpAndSettle();
    expect(find.text('该诉求已完成评价'), findsOneWidget);
    await tester.tap(find.text('返回并刷新'));
    await tester.pumpAndSettle();
    expect(service.queries.length, queriesBefore + 1);

    alreadyDone = false;
    await tester.tap(find.text('去评价'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('响应时间 5 星'));
    await tester.tap(find.byTooltip('回复满意度 5 星'));
    await tester.tap(find.byTooltip('问题解决程度 5 星'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交评价'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交'));
    await tester.pumpAndSettle();
    expect(find.text('评价提交结果未确认，请返回列表刷新核对，勿重复提交。'), findsOneWidget);
    await tester.tap(find.text('返回并刷新'));
    await tester.pumpAndSettle();
    expect(service.queries.length, queriesBefore + 2);
  });
}

class _ConfigCountingService extends Service {
  _ConfigCountingService({required this.onConfig});
  final VoidCallback onConfig;

  @override
  Future<ReadResult<IhomeConfig>> config() {
    onConfig();
    return super.config();
  }
}

String? Function() _mockClipboard() {
  String? copied;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') {
      copied = (call.arguments as Map)['text'] as String;
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return () => copied;
}

Future<void> _confirmReaction(
  WidgetTester tester,
  String tooltip, {
  VoidCallback? expectNoDetail,
}) async {
  await tester.tap(find.byTooltip(tooltip));
  await tester.pumpAndSettle();
  expectNoDetail?.call();
  await tester.tap(find.text('确认'));
  await tester.pumpAndSettle();
}

IconButton _reactionButton(WidgetTester tester, String tooltip) =>
    tester.widget<IconButton>(
      find.byWidgetPredicate((w) => w is IconButton && w.tooltip == tooltip),
    );
