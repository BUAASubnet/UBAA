import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/host/coordinators/schedule_widgets.dart';
import 'package:ubaa_app/src/host/session_bindings.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_test_support/lifecycle.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/recovery.dart' as startup;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_app/ui.dart';

import '../../support/host_harness.dart';

void main() {
  test('组件在日程打开和变更后发布本地待办，按来源读取周索引并在账号失效时撤销', () async {
    final agenda = _WidgetAgenda();
    final client = FakeBridgeSessionClient()..fakeAgendaBackend = agenda;
    final session = AppSession(
      configDir: '/tmp/ubaa-widget-publish',
      bridge: FakeBridgeAdapter(
        openClientFactory: () => FakeBridgeSessionClient(),
        accountClientFactory: (_, _) => client,
      ),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(
          id: 'owner',
          username: 'fixture-user',
        ),
      ),
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    final bindings = HostSessionBindings(session: session);
    addTearDown(bindings.dispose);
    final reminder =
        ValueNotifier<({String? owner, YgdkReminderSettings settings})>((
          owner: 'owner',
          settings: const YgdkReminderSettings(),
        ));
    addTearDown(reminder.dispose);
    final gateway = _Gateway();
    final coordinator = ScheduleWidgetCoordinator(
      session: session,
      gateway: gateway,
      launch: null,
      shellKey: GlobalKey<WidgetNavigationState>(),
      isDisposed: () => false,
      agendaRevision: bindings.agendaRevision,
      reminder: reminder,
    );
    session.current.clearPlatformState = coordinator.revoke;
    addTearDown(coordinator.dispose);

    final today = agendaDay(campusDate(DateTime.now()));
    final monday = today.subtract(Duration(days: today.weekday - 1));
    FeatureResult weeks(String term, {bool complete = true}) =>
        FeatureResult.success(
          evidence: DataEvidence(
            origin: DataOrigin.persisted,
            fetchedAt: today,
            complete: complete,
            savedForOffline: true,
            accountId: 'owner',
          ),
          details: [
            FeatureDetail(
              title: '第一周',
              presentation: WeekPresentation(
                number: 1,
                current: true,
                requestTerm: term,
                responseTerm: term,
                startDate: agendaDate(monday),
                endDate: agendaDate(monday.add(const Duration(days: 6))),
              ),
            ),
          ],
        );
    final store = session.store;
    store.scheduleWeeks.seed(weeks('current'), updatedAt: today);
    store.scheduleTerms.seed(
      const FeatureResult.success(
        details: [
          FeatureDetail(
            title: '本学期',
            presentation: TermPresentation(
              code: 'current',
              selected: true,
              index: 0,
            ),
          ),
          FeatureDetail(
            title: '跨学期',
            presentation: TermPresentation(
              code: 'other',
              selected: false,
              index: 1,
            ),
          ),
          FeatureDetail(
            title: '不完整',
            presentation: TermPresentation(
              code: 'partial',
              selected: false,
              index: 2,
            ),
          ),
        ],
      ),
      updatedAt: today,
    );
    client.localDynamicData.addAll({
      const ScheduleWeeksKey('other'): weeks('other'),
      const ScheduleWeeksKey('partial'): weeks('partial', complete: false),
      for (final term in ['current', 'other', 'partial'])
        ScheduleWeekKey(term: term, week: 1): const FeatureResult.empty(),
    });
    store.ygdk.seed(
      const ReadResult<YgdkOverview>(
        data: YgdkOverview(
          complete: true,
          retainedCounts: false,
          summary: YgdkTermSummary(
            termCount: 16,
            termCountUnobserved: false,
            weekCount: 4,
          ),
          classifyId: 1,
          classifyName: '',
          defaultItemId: 1,
          defaultItemName: '',
          items: <YgdkItem>[],
        ),
        resolvedRoute: ConnectionMode.direct,
      ),
      updatedAt: today,
    );
    await Future<void>.delayed(Duration.zero);
    final beforeOpen = gateway.snapshots.length;
    expect(gateway.snapshots.last.todo, isNull);

    final service = AgendaService(agenda);
    await service.openAccount('owner');
    bindings.onAgendaStoreOpened(service);
    await Future<void>.delayed(Duration.zero);
    expect(gateway.snapshots.length, greaterThan(beforeOpen));
    expect(
      gateway.snapshots.last.semesters.map((row) => row['term']),
      unorderedEquals(['current', 'other']),
    );
    expect(agenda.queries.last.ygdkEnabled, isTrue);
    expect(agenda.queries.last.ygdkWeekDone, isTrue);
    expect(agenda.queries.last.ygdkTermDone, isTrue);
    final beforeChange = gateway.snapshots.length;

    final due = agendaTime(today.add(const Duration(days: 1, hours: 12)));
    agenda.entries.add(
      AgendaEntry(
        local: AgendaOccurrence(
          itemId: 'task',
          recurrenceId: 'once',
          overridden: false,
          content: AgendaContent(
            kind: AgendaKind.task,
            title: '合成本机待办',
            allDay: false,
            due: due,
          ),
        ),
        timing: AgendaTiming(kind: AgendaTimingKind.deadline, due: due),
        soon: true,
        completed: false,
        hidden: false,
      ),
    );
    bindings.notifyAgendaChanged();
    await Future<void>.delayed(Duration.zero);
    expect(gateway.snapshots.length, greaterThan(beforeChange));
    expect(gateway.snapshots.last.todo.toString(), contains('合成本机待办'));

    reminder.value = (
      owner: 'owner',
      settings: const YgdkReminderSettings(enabled: false),
    );
    await Future<void>.delayed(Duration.zero);
    expect(agenda.queries.last.ygdkEnabled, isFalse);
    final beforeTodos = gateway.snapshots.length;
    store.homeTodos.seed(
      const [],
      updatedAt: today.add(const Duration(seconds: 1)),
    );
    await Future<void>.delayed(Duration.zero);
    expect(gateway.snapshots.length, greaterThan(beforeTodos));

    client.emitEvent(const AccountInvalidatedEvent(reason: '合成失效'));
    await Future<void>.delayed(Duration.zero);
    expect(gateway.owners.last, isNull);
    await service.dispose();
  });

  testWidgets('退出后返回前台不取组件暂存链接', (tester) async {
    var takes = 0;
    _mockTake(tester, () async {
      takes++;
      return null;
    });
    final (accounts, _) = await _mountLaunchHost(tester);
    expect(takes, 1);
    await _logout(tester, accounts);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(takes, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(takes, 1);
  });

  testWidgets('取组件链接异常只丢弃本次，返回前台仍可再取', (tester) async {
    var takes = 0;
    _mockTake(tester, () async {
      if (++takes == 1) throw PlatformException(code: 'synthetic');
      return null;
    });
    await _mountLaunchHost(tester);
    expect(takes, 1);
    expect(tester.takeException(), isNull);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(takes, 2);
  });

  testWidgets('日期链接等待正在读取的周次，随后打开对应周课表', (tester) async {
    final weekLoading = Completer<void>();
    addTearDown(() {
      if (!weekLoading.isCompleted) weekLoading.complete();
    });
    const week = ScheduleWeekKey(term: '2050-1', week: 4);
    late FakeBridgeSessionClient client;
    var takes = 0;
    _mockTake(tester, () async {
      takes++;
      return 'ubaa://widget/open?owner=${client.accountId}'
          '&target=schedule&date=2050-02-20';
    });
    await _mountLaunchHost(
      tester,
      accountClient: (id) => client = FakeBridgeSessionClient(accountId: id)
        ..savedSession = true
        ..onFetchCoreSlot = (id, _, _) async {
          if (id != CoreSlotId.scheduleWeeks) return null;
          await weekLoading.future;
          return const FeatureResult.success(
            details: [
              FeatureDetail(
                title: '目标周',
                presentation: WeekPresentation(
                  number: 4,
                  current: false,
                  requestTerm: '2050-1',
                  responseTerm: '2050-1',
                  startDate: '2050-02-14',
                  endDate: '2050-02-20',
                ),
              ),
            ],
          );
        },
    );
    expect(takes, 1);
    expect(
      client.fetchedCoreSlots.where((id) => id == CoreSlotId.scheduleWeeks),
      hasLength(1),
    );
    expect(client.fetchedDynamicSlots, isNot(contains(week)));
    weekLoading.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      client.fetchedDynamicSlots.where((key) => key == week),
      hasLength(1),
    );
    expect(
      client.fetchedCoreSlots.where((id) => id == CoreSlotId.scheduleWeeks),
      hasLength(1),
    );
  });

  testWidgets('组件日期超出内存周次时优先水合当前账号的 SQLite 周次', (tester) async {
    const week = ScheduleWeekKey(term: '2050-1', week: 4);
    late FakeBridgeSessionClient client;
    _mockTake(tester, () async => null);
    await _mountLaunchHost(
      tester,
      accountClient: (id) => client = FakeBridgeSessionClient(accountId: id)
        ..savedSession = true
        ..remoteCoreData[CoreSlotId.scheduleWeeks] =
            const FeatureResult.success(
              details: [
                FeatureDetail(
                  title: '第 1 周',
                  presentation: WeekPresentation(
                    number: 1,
                    current: true,
                    requestTerm: '2050-1',
                    responseTerm: '2050-1',
                    startDate: '2050-02-01',
                    endDate: '2050-02-07',
                  ),
                ),
              ],
            ),
    );
    client.localReadCoreSlots.clear();
    client.fetchedCoreSlots.clear();
    client.fetchedDynamicSlots.clear();
    client.localCoreData[CoreSlotId.scheduleWeeks] =
        const FeatureResult.success(
          details: [
            FeatureDetail(
              title: '第 1 周',
              presentation: WeekPresentation(
                number: 1,
                current: true,
                requestTerm: '2050-1',
                responseTerm: '2050-1',
                startDate: '2050-02-01',
                endDate: '2050-02-07',
              ),
            ),
            FeatureDetail(
              title: '第 4 周',
              presentation: WeekPresentation(
                number: 4,
                current: false,
                requestTerm: '2050-1',
                responseTerm: '2050-1',
                startDate: '2050-02-14',
                endDate: '2050-02-20',
              ),
            ),
          ],
        );
    final raw = Uri(
      scheme: 'ubaa',
      host: 'widget',
      path: '/open',
      queryParameters: {
        'owner': client.accountId,
        'target': 'schedule',
        'date': '2050-02-20',
      },
    );
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      _launchChannel.name,
      _launchChannel.codec.encodeMethodCall(MethodCall('launch', '$raw')),
      null,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(client.localReadCoreSlots, contains(CoreSlotId.scheduleWeeks));
    expect(client.fetchedCoreSlots, isNot(contains(CoreSlotId.scheduleWeeks)));
    expect(client.fetchedDynamicSlots, contains(week));
  });

  testWidgets('同一宿主退出换号后，新首页首帧重新取组件链接', (tester) async {
    var takes = 0;
    _mockTake(tester, () async {
      takes++;
      return null;
    });
    final (accounts, _) = await _mountLaunchHost(tester);
    expect(takes, 1);
    await _logout(tester, accounts);
    await _login(tester, accounts, 'fixture-other');
    expect(takes, 2);
  });

  testWidgets('主界面未挂载时收到的组件链接，首帧只派发最新一条', (tester) async {
    _mockTake(tester, () async => null);
    final (accounts, _) = await _mountLaunchHost(tester, signedIn: false);
    expect(find.byType(UbaaMainShell), findsNothing);
    for (final date in ['2050-02-20', '2050-03-21']) {
      final raw = Uri(
        scheme: 'ubaa',
        host: 'widget',
        path: '/open',
        queryParameters: {
          'owner': 'fixture-user',
          'target': 'agenda',
          'date': date,
        },
      );
      final reply = await tester.binding.defaultBinaryMessenger
          .handlePlatformMessage(
            _launchChannel.name,
            _launchChannel.codec.encodeMethodCall(MethodCall('launch', '$raw')),
            null,
          );
      expect(_launchChannel.codec.decodeEnvelope(reply!), isNull);
    }
    await _login(tester, accounts, 'fixture-user');
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      UiDestination.agenda.index,
    );
    expect(find.text('2050年3月').hitTestable(), findsOneWidget);
  });

  testWidgets('宿主从本地账号发布组件且退出立即撤销，不等待线上请求', (tester) async {
    final pause = AsyncPause();
    var released = false;
    void releasePause() {
      if (released) return;
      released = true;
      pause.release();
    }

    addTearDown(releasePause);
    final client = FakeBridgeSessionClient()
      ..savedSession = true
      ..corePauseFor = (id) => id == CoreSlotId.scheduleToday ? pause : null;
    final gateway = _Gateway();
    final accounts = await startup.widgetAccounts(tester);
    final expectedOwner = (await tester.runAsync(accounts.read))!.account!.id;
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
        ),
        localAccountStore: accounts,
        preferenceValues: acceptedPrivacyPreferences(),
        scheduleWidgetGateway: gateway,
      ),
    );
    await accounts.settle(tester);
    await tester.pump();
    expect(gateway.owners, contains(expectedOwner));
    expect(gateway.owners, isNot(contains('fixture-user')));
    await tester.pump(const Duration(milliseconds: 1500));
    await accounts.settle(tester);
    expect(gateway.published, contains(expectedOwner));
    expect(gateway.published.toSet(), {expectedOwner});
    expect(gateway.published, isNot(contains('fixture-user')));
    await tester.pump();

    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    tester.hideApp();
    await tester.pump();
    await accounts.settle(tester);
    expect(gateway.published.length, greaterThan(1));
    expect(gateway.owners.last, expectedOwner);

    await pumpHostLogout(tester, shell.host.logout);
    await tester.pump();
    expect(gateway.owners.last, isNull);
    releasePause();
    await accounts.settle(tester);
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    tester.showApp();
  });
}

const _launchChannel = MethodChannel('cn.edu.buaa.ubaa/widget-launch');

void _mockTake(WidgetTester tester, Future<String?> Function() take) {
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_launchChannel, (call) {
    expect(call.method, 'take');
    return take();
  });
  addTearDown(() => messenger.setMockMethodCallHandler(_launchChannel, null));
}

Future<(startup.WidgetAccounts, String)> _mountLaunchHost(
  WidgetTester tester, {
  bool signedIn = true,
  FakeBridgeSessionClient Function(String)? accountClient,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(402, 874);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final accounts = await startup.widgetAccounts(tester);
  final owner = (await tester.runAsync(accounts.read))!.account!.id;
  if (!signedIn) await tester.runAsync(accounts.signOut);
  await tester.pumpWidget(
    buildTestHost(
      backend: FakeBridgeAdapter(
        openClientFactory: () => FakeBridgeSessionClient(),
        accountClientFactory: (accountId, _) =>
            accountClient?.call(accountId) ??
            FakeBridgeSessionClient(accountId: accountId),
      ),
      localAccountStore: accounts,
      preferenceValues: acceptedPrivacyPreferences(),
      widgetLaunchChannel: WidgetLaunchChannel(),
    ),
  );
  await accounts.settle(tester);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  return (accounts, owner);
}

Future<void> _logout(
  WidgetTester tester,
  startup.WidgetAccounts accounts,
) async {
  await pumpHostLogout(
    tester,
    tester.widget<UbaaMainShell>(find.byType(UbaaMainShell)).host.logout,
  );
  await accounts.settle(tester);
  await tester.pumpAndSettle();
  expect(find.byType(UbaaLoginView), findsOneWidget);
}

Future<void> _login(
  WidgetTester tester,
  startup.WidgetAccounts accounts,
  String username,
) async {
  final view = tester.widget<UbaaLoginView>(find.byType(UbaaLoginView));
  view.onUsernameChanged(username);
  view.onPasswordChanged('synthetic-password');
  view.onSubmit();
  await accounts.settle(tester);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  expect(find.byType(UbaaMainShell), findsOneWidget);
}

class _Gateway implements ScheduleWidgetGateway {
  final owners = <String?>[], published = <String>[];
  final snapshots = <ScheduleWidgetSnapshot>[];
  @override
  Future<String> begin(String? owner) async {
    owners.add(owner);
    return 'scope';
  }

  @override
  Future<void> publish(String scope, ScheduleWidgetSnapshot snapshot) async {
    published.add(snapshot.owner);
    snapshots.add(snapshot);
  }
}

class _WidgetAgenda implements AgendaBackend {
  bool _opened = false;
  final queries = <AgendaQuery>[];
  final entries = <AgendaEntry>[];

  @override
  Future<void> openAccount(String accountId) async => _opened = true;

  @override
  Future<void> deactivate() async => _opened = false;

  @override
  Future<AgendaQueryResult> query(AgendaQuery query) async {
    if (!_opened) throw const AgendaException(AgendaFailure.inactive);
    queries.add(query);
    return AgendaQueryResult(entries: entries, sources: const []);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
