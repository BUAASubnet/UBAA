import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_app/src/ui/app/home.dart';
import 'package:ubaa_app/src/ui/app/navigation/shell_utility.dart'
    show ShellUtility;
import 'package:ubaa_app/src/ui/common/resource_page_scaffold.dart';
import 'package:ubaa_app/src/ui/features/exam/page.dart';
import 'package:ubaa_app/src/ui/features/home/shortcuts.dart'
    show buildHomeShortcutOptions;
import 'package:ubaa_app/src/ui/shared/refresh.dart';
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import '../../support/home_shell_harness.dart';

Future<void> mount(
  WidgetTester tester,
  String account,
  Future<List<FeatureId>> Function() load,
  Future<void> Function(List<FeatureId>) save, {
  ValueChanged<String>? onOpened,
  ReadHealthCloud? healthCloudRead,
  Map<String, String> placePreferences = const {},
  Future<void> Function(String, String)? onSavePlacePreference,
  AccountScope? scope,
}) async {
  final store = ResourceStore(client: FakeBridgeSessionClient());
  addTearDown(store.dispose);
  final shell = ShellFixture(
    user: UserSummary(username: account),
    store: store,
    onLoadRecentFeatures: load,
    onSaveRecentFeatures: save,
    onFeatureOpened: onOpened,
    healthCloudRead: healthCloudRead,
    placePreferences: placePreferences,
    onSavePlacePreference: onSavePlacePreference,
  ).build();
  await tester.pumpWidget(
    MaterialApp(
      home: scope == null
          ? shell
          : AccountScopeScope(
              controls: AccountScopeControls(scope: scope),
              child: shell,
            ),
    ),
  );
  await tester.pumpAndSettle();
}

HomeView home(WidgetTester tester) =>
    tester.widget<HomeView>(find.byType(HomeView, skipOffstage: false));

void main() {
  testWidgets('恢复首页和切换分组不计打开，快捷入口、待办和校园服务每次打开各计一次', (tester) async {
    final opened = <String>[];
    await mount(
      tester,
      'fixture',
      () async => [FeatureId.exam],
      (_) async {},
      onOpened: opened.add,
      placePreferences: const {UiPlaceKeys.homeShortcuts: 'exam'},
    );
    final entry = find.byKey(const ValueKey('recent-exam'));
    expect(opened, isEmpty);
    for (var visits = 1; visits <= 2; visits++) {
      await tester.ensureVisible(entry);
      await tester.tap(entry);
      await tester.pumpAndSettle();
      final page = find.byType(ExamPage);
      await tester
          .widget<PullToRefresh>(
            find
                .descendant(of: page, matching: find.byType(PullToRefresh))
                .last,
          )
          .onRefresh();
      tester
          .widget<ResourcePageScaffold<ExamArrangement>>(
            find.descendant(
              of: page,
              matching: find.byType(ResourcePageScaffold<ExamArrangement>),
            ),
          )
          .onRetry();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(opened, List.filled(visits, 'exam'));
    }
    home(tester).onTodoTap(
      HomeTodo(
        id: 'fixture',
        title: '考试',
        subtitle: '',
        timeLabel: '',
        statusLabel: '',
        sortTime: DateTime(2026),
        feature: FeatureId.exam,
        navigation: const OpenFeatureRootTarget(feature: FeatureId.exam),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(UiDestination.campus.icon).hitTestable());
    await tester.pumpAndSettle();
    expect(opened, ['exam', 'exam', 'exam']);
    final drive = find.text('云盘').last;
    await tester.ensureVisible(drive);
    await tester.tap(drive);
    await tester.pumpAndSettle();
    expect(opened.last, 'bhpan');
    expect(opened, hasLength(4));
  });

  testWidgets('同一本机账号资料更新保留常用功能，不重新读取偏好', (tester) async {
    var reads = 0;
    final profile = ValueNotifier(
      const UserSummary(
        username: 'f***r',
        schoolId: 'T***1',
        accountScope: 'local-fixture',
      ),
    );
    addTearDown(profile.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: ValueListenableBuilder<UserSummary>(
          valueListenable: profile,
          builder: (_, user, _) => ShellFixture(
            user: user,
            onLoadRecentFeatures: () async {
              reads++;
              return [FeatureId.grades, FeatureId.exam];
            },
          ).build(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    profile.value = const UserSummary(
      username: 'fixture-user',
      schoolId: 'TEST-0001',
      accountScope: 'local-fixture',
    );
    await tester.pump();
    expect(home(tester).recentFeatures, [FeatureId.grades, FeatureId.exam]);
    expect(reads, 1);
  });

  testWidgets('迟到恢复合并到本轮访问之后，重复入口只保留最近位置', (tester) async {
    final pending = Completer<List<FeatureId>>();
    final saved = <List<FeatureId>>[];
    await mount(
      tester,
      'a',
      () => pending.future,
      (value) async => saved.add(value),
    );
    home(tester).onFeatureTap(FeatureId.exam);
    await tester.pumpAndSettle();
    pending.complete([FeatureId.grades, FeatureId.exam, FeatureId.spoc]);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(home(tester).recentFeatures, [
      FeatureId.exam,
      FeatureId.grades,
      FeatureId.spoc,
    ]);
    expect(saved.last, [FeatureId.exam, FeatureId.grades, FeatureId.spoc]);
  });
  testWidgets('切换账号拒绝旧账号迟到记录，保存失败仍可导航', (tester) async {
    final first = Completer<List<FeatureId>>();
    await mount(tester, 'a', () => first.future, (_) async {});
    await mount(
      tester,
      'b',
      () async => [FeatureId.spoc],
      (_) async => throw StateError('合成失败'),
    );
    first.complete([FeatureId.exam]);
    await tester.pumpAndSettle();
    expect(home(tester).recentFeatures, [FeatureId.spoc]);
    home(tester).onFeatureTap(FeatureId.grades);
    await tester.pumpAndSettle();
    expect(home(tester).recentFeatures, [FeatureId.grades, FeatureId.spoc]);
    expect(find.byTooltip('返回'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('首页默认展示按学生类别固定的 4 项高频快捷入口且不随访问漂移', (tester) async {
    Future<List<String>> shortcutKeys() async => tester
        .widgetList<InkWell>(
          find.descendant(
            of: find.byType(HomeView),
            matching: find.byType(InkWell),
          ),
        )
        .map((w) => w.key)
        .whereType<ValueKey<String>>()
        .map((k) => k.value)
        .where((v) => v.startsWith('recent-'))
        .toList();

    await mount(
      tester,
      'undergrad',
      () async => [FeatureId.exam, FeatureId.spoc],
      (_) async {},
      scope: const AccountScope(
        academic: StudentKind.undergraduate,
        campusPreference: CampusPreference.auto,
      ),
    );
    expect(await shortcutKeys(), [
      'recent-schedule',
      'recent-bykc',
      'recent-classroom',
      'recent-grades',
    ]);

    home(tester).onFeatureTap(FeatureId.exam);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(await shortcutKeys(), [
      'recent-schedule',
      'recent-bykc',
      'recent-classroom',
      'recent-grades',
    ]);

    await mount(
      tester,
      'grad',
      () async => const [],
      (_) async {},
      scope: const AccountScope(
        academic: StudentKind.graduate,
        campusPreference: CampusPreference.auto,
      ),
    );
    expect(await shortcutKeys(), [
      'recent-schedule',
      'recent-classroom',
      'recent-grades',
      'recent-exam',
    ]);
  });

  testWidgets('首页支持从全量功能与校园服务中自定义最多 4 个快捷入口，保存与恢复默认均持久化', (tester) async {
    final saved = <(String, String)>[];
    final opened = <String>[];
    await mount(
      tester,
      'custom',
      () async => const [],
      (_) async {},
      onOpened: opened.add,
      onSavePlacePreference: (key, value) async => saved.add((key, value)),
    );

    await tester.tap(find.byTooltip('自定义快捷入口'));
    await tester.pumpAndSettle();
    expect(find.text('自定义快捷入口'), findsOneWidget);

    for (final id in ['schedule', 'bykc', 'classroom', 'grades']) {
      final option = find.byKey(ValueKey('shortcut-option-$id'));
      await tester.ensureVisible(option);
      await tester.tap(option);
      await tester.pumpAndSettle();
    }
    for (final id in ['ihome', 'bhpan', 'grades', 'exam']) {
      final option = find.byKey(ValueKey('shortcut-option-$id'));
      await tester.ensureVisible(option);
      await tester.tap(option);
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(saved.last, (UiPlaceKeys.homeShortcuts, 'ihome,bhpan,grades,exam'));
    expect(find.byKey(const ValueKey('recent-ihome')), findsOneWidget);
    expect(find.byKey(const ValueKey('recent-bhpan')), findsOneWidget);
    expect(find.byKey(const ValueKey('recent-grades')), findsOneWidget);
    expect(find.byKey(const ValueKey('recent-exam')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('recent-bhpan')));
    await tester.pumpAndSettle();
    expect(opened, ['bhpan']);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('自定义快捷入口'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('恢复默认'));
    await tester.pumpAndSettle();
    expect(saved.last, (UiPlaceKeys.homeShortcuts, ''));
    expect(find.byKey(const ValueKey('recent-schedule')), findsOneWidget);
    expect(find.byKey(const ValueKey('recent-bykc')), findsOneWidget);
  });

  testWidgets('ShellUtility 校园服务元数据与学段过滤在校园页与首页快捷入口保持一致', (tester) async {
    const allServices = (
      cloudPrint: true,
      dormitory: true,
      finance: true,
      healthCloud: true,
      repair: true,
    );
    const undergrad = AccountScope(
      academic: StudentKind.undergraduate,
      campusPreference: CampusPreference.auto,
    );
    const grad = AccountScope(
      academic: StudentKind.graduate,
      campusPreference: CampusPreference.auto,
    );

    final undergradShortcuts = buildHomeShortcutOptions(
      scope: undergrad,
      onFeatureTap: (_) {},
      onOpenUtility: (_) {},
      hasCloudPrint: allServices.cloudPrint,
      hasDormitory: allServices.dormitory,
      hasFinance: allServices.finance,
      hasHealthCloud: allServices.healthCloud,
      hasRepair: allServices.repair,
    );
    final gradShortcuts = buildHomeShortcutOptions(
      scope: grad,
      onFeatureTap: (_) {},
      onOpenUtility: (_) {},
      hasCloudPrint: allServices.cloudPrint,
      hasDormitory: allServices.dormitory,
      hasFinance: allServices.finance,
      hasHealthCloud: allServices.healthCloud,
      hasRepair: allServices.repair,
    );

    for (final utility in ShellUtility.campusServices) {
      final entry = utility.campusEntry;
      expect(entry, isNotNull, reason: utility.name);
      expect(utility.wireName, isNotNull, reason: utility.name);
      final shortcut = undergradShortcuts.singleWhere(
        (item) => item.id == utility.wireName,
      );
      expect(shortcut.title, utility.title);
      expect(shortcut.shortTitle, utility.shortTitle);
      expect(shortcut.icon, entry!.icon);
    }
    expect(
      gradShortcuts.any((item) => item.id == ShellUtility.healthCloud.wireName),
      isFalse,
    );
    expect(
      gradShortcuts
          .where(
            (item) => ShellUtility.campusServices.any(
              (utility) => utility.wireName == item.id,
            ),
          )
          .map((item) => item.id)
          .toList(),
      const [
        'mail',
        'ihome',
        'repair',
        'bhpan',
        'cloud_print',
        'dormitory',
        'finance',
      ],
    );

    ShellUtility? opened;
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: uiBuildCampusTab(
            scope: undergrad,
            homeState: null,
            onFeatureTap: (_) {},
            onOpenUtility: (utility) => opened = utility,
            services: allServices,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final utility in ShellUtility.campusServices) {
      expect(find.text(utility.title), findsOneWidget, reason: utility.name);
      expect(
        find.text(utility.campusEntry!.description),
        findsOneWidget,
        reason: utility.name,
      );
    }
    await tester.ensureVisible(find.text(ShellUtility.healthCloud.title));
    await tester.pumpAndSettle();
    await tester.tap(find.text(ShellUtility.healthCloud.title));
    await tester.pump();
    expect(opened, ShellUtility.healthCloud);

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: uiBuildCampusTab(
            scope: grad,
            homeState: null,
            onFeatureTap: (_) {},
            onOpenUtility: (_) {},
            services: allServices,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(ShellUtility.healthCloud.title), findsNothing);
    for (final utility in ShellUtility.campusServices.where(
      (u) => u != ShellUtility.healthCloud,
    )) {
      expect(find.text(utility.title), findsOneWidget, reason: utility.name);
    }
  });
}
