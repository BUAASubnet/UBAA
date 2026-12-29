import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_app/src/store/resource_slot.dart';
import 'package:ubaa_app/src/ui/common/error_card.dart';
import 'package:ubaa_app/src/ui/common/resource_page_scaffold.dart';
import 'package:ubaa_app/src/ui/common/slot_visibility_scope.dart';
import 'package:ubaa_app/src/ui/common/state_panel.dart';
import 'package:ubaa_app/src/ui/shared/loading.dart';
import 'package:ubaa_app/src/ui/theme.dart';

class _StatefulScrollProbe extends StatefulWidget {
  const _StatefulScrollProbe({
    required this.items,
    required this.writesEnabled,
    required this.scrollController,
  });

  final List<String> items;
  final bool writesEnabled;
  final ScrollController scrollController;

  @override
  State<_StatefulScrollProbe> createState() => _StatefulScrollProbeState();
}

class _StatefulScrollProbeState extends State<_StatefulScrollProbe> {
  int _counter = 0;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Text('writes:${widget.writesEnabled} counter:$_counter'),
      TextButton(
        onPressed: () => setState(() => _counter++),
        child: const Text('increment'),
      ),
      Expanded(
        child: ListView.builder(
          controller: widget.scrollController,
          itemCount: widget.items.length,
          itemBuilder: (_, index) => SizedBox(
            height: 80,
            child: ListTile(title: Text(widget.items[index])),
          ),
        ),
      ),
    ],
  );
}

DataEvidence _evidence({
  DataOrigin origin = DataOrigin.online,
  bool complete = true,
  CacheError? cacheFailure,
}) => DataEvidence(
  accountId: 'acc-1',
  origin: origin,
  fetchedAt: DateTime(2026, 4, 1, 10),
  complete: complete,
  savedForOffline: origin == DataOrigin.persisted,
  cacheFailure: cacheFailure,
);

Widget _wrap(Widget child) => MaterialApp(
  theme: UbaaTheme.light(),
  home: Scaffold(body: child),
);

void main() {
  testWidgets('静默重验与只读页面不显示写锁定横幅', (tester) async {
    for (final activity in [
      SyncActivity.silentRevalidating,
      SyncActivity.idle,
    ]) {
      await tester.pumpWidget(
        _wrap(
          ResourcePageScaffold<String>(
            hasWriteActions: activity == SyncActivity.silentRevalidating,
            state: SlotState(
              data: ReadResult(
                data: '缓存',
                evidence: _evidence(origin: DataOrigin.persisted),
              ),
              activity: activity,
              stale: true,
            ),
            isEmpty: (_) => false,
            onRetry: () {},
            builder: (_, data, _) => Text(data),
          ),
        ),
      );
      expect(find.text('缓存'), findsOneWidget);
      expect(find.byKey(const Key('resource-status-banner')), findsNothing);
    }
  });

  group('ResourcePageScaffold', () {
    testWidgets('loading → data → refreshing 保留子组件状态与滚动位置，并正确切分状态', (
      tester,
    ) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final items = List<String>.generate(20, (i) => 'item-$i');

      Widget buildScaffold(SlotState<ReadResult<List<String>>> state) => _wrap(
        ResourcePageScaffold<List<String>>(
          state: state,
          isEmpty: (data) => data.isEmpty,
          onRetry: () {},
          builder: (_, data, writesEnabled) => _StatefulScrollProbe(
            items: data,
            writesEnabled: writesEnabled,
            scrollController: controller,
          ),
        ),
      );

      // 1. 首次加载态显示 LoadingPlaceholder，不提前构建正文。
      await tester.pumpWidget(
        buildScaffold(
          const SlotState<ReadResult<List<String>>>(
            activity: SyncActivity.initialLoading,
          ),
        ),
      );
      expect(find.byType(LoadingPlaceholder), findsOneWidget);
      expect(find.byType(_StatefulScrollProbe), findsNothing);

      // 2. 数据到达后展示正文并允许写入；修改内部状态并滚动列表。
      final onlineResult = ReadResult<List<String>>(
        data: items,
        evidence: _evidence(),
      );
      await tester.pumpWidget(
        buildScaffold(
          SlotState<ReadResult<List<String>>>(
            data: onlineResult,
            updatedAt: DateTime(2026, 4, 1, 10),
          ),
        ),
      );
      expect(find.text('writes:true counter:0'), findsOneWidget);
      await tester.tap(find.text('increment'));
      await tester.pump();
      expect(find.text('writes:true counter:1'), findsOneWidget);

      controller.jumpTo(320);
      await tester.pump();
      expect(controller.offset, 320);

      // 3. 刷新期间保留子树与滚动偏移，writesEnabled 立即变为 false。
      await tester.pumpWidget(
        buildScaffold(
          SlotState<ReadResult<List<String>>>(
            data: onlineResult,
            activity: SyncActivity.userRefreshing,
            updatedAt: DateTime(2026, 4, 1, 10),
          ),
        ),
      );
      expect(find.text('writes:false counter:1'), findsOneWidget);
      expect(controller.offset, 320);

      // 4. 临时回到无数据加载态时，通过 Offstage/TickerMode/ExcludeFocus 冻结但不销毁子树。
      await tester.pumpWidget(
        buildScaffold(
          const SlotState<ReadResult<List<String>>>(
            activity: SyncActivity.initialLoading,
          ),
        ),
      );
      expect(find.byType(LoadingPlaceholder), findsOneWidget);
      final probeFinder = find.byType(
        _StatefulScrollProbe,
        skipOffstage: false,
      );
      final offstage = tester.widget<Offstage>(
        find.ancestor(of: probeFinder, matching: find.byType(Offstage)).first,
      );
      final tickerMode = tester.widget<TickerMode>(
        find.ancestor(of: probeFinder, matching: find.byType(TickerMode)).first,
      );
      final excludeFocus = tester.widget<ExcludeFocus>(
        find
            .ancestor(of: probeFinder, matching: find.byType(ExcludeFocus))
            .first,
      );
      expect(offstage.offstage, isTrue);
      expect(tickerMode.enabled, isFalse);
      expect(excludeFocus.excluding, isTrue);

      // 5. 数据恢复后原状态与滚动位置完整保留。
      await tester.pumpWidget(
        buildScaffold(
          SlotState<ReadResult<List<String>>>(
            data: onlineResult,
            updatedAt: DateTime(2026, 4, 1, 10, 5),
          ),
        ),
      );
      expect(find.text('writes:true counter:1'), findsOneWidget);
      expect(controller.offset, 320);
    });

    testWidgets('区分空数据、无数据失败、有数据过期/部分失败/持久化缓存与写锁定', (tester) async {
      var retryCount = 0;
      bool? latestWritesEnabled;

      Widget buildScaffold(
        SlotState<ReadResult<List<String>>> state, {
        bool writeBusy = false,
      }) => _wrap(
        ResourcePageScaffold<List<String>>(
          state: state,
          isEmpty: (data) => data.isEmpty,
          emptyTitle: '暂无课程',
          emptyMessage: '稍后再试',
          writeBusy: writeBusy,
          hasWriteActions: true,
          onRetry: () => retryCount++,
          builder: (_, data, writesEnabled) {
            latestWritesEnabled = writesEnabled;
            return ListView(children: [for (final item in data) Text(item)]);
          },
        ),
      );

      // 空数据态
      await tester.pumpWidget(
        buildScaffold(
          SlotState<ReadResult<List<String>>>(
            data: ReadResult<List<String>>(
              data: const [],
              evidence: _evidence(),
            ),
          ),
        ),
      );
      expect(find.byType(UiStatePanel), findsOneWidget);
      expect(find.text('暂无课程'), findsOneWidget);
      expect(find.text('稍后再试'), findsOneWidget);

      // 无数据失败态
      const error = UiError(
        code: UbaaErrorCode.networkError,
        title: '网络异常',
        message: '无法连接学校服务',
        retryable: true,
      );
      await tester.pumpWidget(
        buildScaffold(const SlotState<ReadResult<List<String>>>(issue: error)),
      );
      expect(find.byType(FriendlyErrorCard), findsOneWidget);
      expect(find.text('网络异常'), findsOneWidget);

      // 有数据 + 部分失败 + 缓存保存容量不足提示：保留数据、显示横幅、禁止写入
      const partial = UiError(
        code: UbaaErrorCode.networkError,
        title: '部分失败',
        message: '部分课程详情未能更新',
        retryable: true,
      );
      await tester.pumpWidget(
        buildScaffold(
          SlotState<ReadResult<List<String>>>(
            data: ReadResult<List<String>>(
              data: const ['高等数学'],
              evidence: _evidence(cacheFailure: CacheError.capacity),
              partialError: partial,
            ),
          ),
        ),
      );
      expect(find.text('高等数学'), findsOneWidget);
      expect(find.text('部分课程详情未能更新'), findsOneWidget);
      expect(find.text('手机存储空间不足，本次内容未能保存。'), findsOneWidget);
      expect(latestWritesEnabled, isFalse);

      await tester.tap(find.text('重试'));
      await tester.pump();
      expect(retryCount, 1);

      // 持久化缓存数据：保留数据、显示已保存数据横幅、禁止写入
      await tester.pumpWidget(
        buildScaffold(
          SlotState<ReadResult<List<String>>>(
            data: ReadResult<List<String>>(
              data: const ['高等数学'],
              evidence: _evidence(origin: DataOrigin.persisted),
            ),
          ),
        ),
      );
      expect(find.text('高等数学'), findsOneWidget);
      expect(find.byKey(const Key('resource-status-banner')), findsOneWidget);
      expect(latestWritesEnabled, isFalse);

      // 过期数据（stale=true）：保留数据、显示横幅、禁止写入
      await tester.pumpWidget(
        buildScaffold(
          SlotState<ReadResult<List<String>>>(
            data: ReadResult<List<String>>(
              data: const ['高等数学'],
              evidence: _evidence(),
            ),
            stale: true,
          ),
        ),
      );
      expect(find.text('高等数学'), findsOneWidget);
      expect(find.byKey(const Key('resource-status-banner')), findsOneWidget);
      expect(latestWritesEnabled, isFalse);

      // 新鲜在线数据 + writeBusy=true：writesEnabled 立即变为 false
      await tester.pumpWidget(
        buildScaffold(
          SlotState<ReadResult<List<String>>>(
            data: ReadResult<List<String>>(
              data: const ['高等数学'],
              evidence: _evidence(),
            ),
          ),
          writeBusy: true,
        ),
      );
      expect(find.byKey(const Key('resource-status-banner')), findsNothing);
      expect(latestWritesEnabled, isFalse);
    });

    testWidgets('窄屏且 200% 字号下错误横幅堆叠操作按钮且不溢出', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 800);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      const error = UiError(
        code: UbaaErrorCode.authenticationRequired,
        kind: UbaaErrorKind.authentication,
        title: '需要登录',
        message: '登录状态已过期，请重新登录后继续查看课程内容',
        issueId: 'UBAA-banner-narrow-1',
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: UbaaTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(2.0)),
            child: child!,
          ),
          home: UiDiagnosticsScope(
            onLogin: (_) {},
            child: Scaffold(
              body: ResourcePageScaffold<List<String>>(
                state: SlotState<ReadResult<List<String>>>(
                  data: ReadResult<List<String>>(
                    data: const ['高等数学'],
                    evidence: _evidence(),
                  ),
                  issue: error,
                ),
                isEmpty: (data) => data.isEmpty,
                onRetry: () {},
                builder: (_, data, _) =>
                    ListView(children: [for (final item in data) Text(item)]),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final banner = find.byKey(const Key('resource-status-banner'));
      expect(banner, findsOneWidget);
      expect(find.text('登录状态已过期，请重新登录后继续查看课程内容'), findsOneWidget);
      expect(
        find.descendant(of: banner, matching: find.text('错误详情')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: banner, matching: find.text('重新登录')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('PageSearchMemoryScope 与筛选按钮、概览区协同工作', (tester) async {
      final memory = <String, String>{'bykc': '量子'};
      final changed = <String>[];
      var filterOpened = 0;

      await tester.pumpWidget(
        _wrap(
          PageSearchMemoryScope.map(
            storage: memory,
            child: ResourcePageScaffold<List<String>>(
              state: SlotState<ReadResult<List<String>>>(
                data: ReadResult<List<String>>(
                  data: const ['量子力学'],
                  evidence: _evidence(),
                ),
              ),
              isEmpty: (data) => data.isEmpty,
              onRetry: () {},
              searchHint: '搜索课程',
              searchMemoryKey: 'bykc',
              onSearchChanged: changed.add,
              onOpenFilter: () => filterOpened++,
              hasActiveFilter: true,
              overviewBuilder: (_, data) => Text('共 ${data.length} 门'),
              builder: (_, data, _) =>
                  ListView(children: [for (final item in data) Text(item)]),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('共 1 门'), findsOneWidget);
      expect(changed, ['量子']);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller?.text,
        '量子',
      );

      await tester.enterText(find.byType(TextField), '物理');
      await tester.pump();
      expect(memory['bykc'], '物理');
      expect(changed.last, '物理');

      await tester.tap(find.byIcon(Icons.tune));
      await tester.pump();
      expect(filterOpened, 1);
    });
  });

  group('SlotVisibilityScope', () {
    ResourceSlot<int> createSlot() => ResourceSlot<int>(
      staleTime: const Duration(minutes: 5),
      backing: ResourceBacking.memoryOnly,
    );

    testWidgets('活跃时持有可见性，TickerMode 关闭、槽位替换或销毁时释放', (tester) async {
      final slotA = createSlot();
      final slotB = createSlot();
      addTearDown(() {
        slotA.dispose();
        slotB.dispose();
      });

      await tester.pumpWidget(
        _wrap(
          TickerMode(
            enabled: true,
            child: SlotVisibilityScope(
              slots: [slotA],
              child: const SizedBox.shrink(),
            ),
          ),
        ),
      );
      expect(slotA.isVisible, isTrue);
      expect(slotB.isVisible, isFalse);

      // 切换 TickerMode 为关闭，立即释放可见性。
      await tester.pumpWidget(
        _wrap(
          TickerMode(
            enabled: false,
            child: SlotVisibilityScope(
              slots: [slotA],
              child: const SizedBox.shrink(),
            ),
          ),
        ),
      );
      expect(slotA.isVisible, isFalse);

      // 恢复 TickerMode 并替换槽位集合。
      await tester.pumpWidget(
        _wrap(
          TickerMode(
            enabled: true,
            child: SlotVisibilityScope(
              slots: [slotB],
              child: const SizedBox.shrink(),
            ),
          ),
        ),
      );
      expect(slotA.isVisible, isFalse);
      expect(slotB.isVisible, isTrue);

      // 销毁后全部释放。
      await tester.pumpWidget(_wrap(const SizedBox.shrink()));
      expect(slotB.isVisible, isFalse);
    });
  });
}
