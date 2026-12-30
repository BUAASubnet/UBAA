import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/agenda/format.dart'
    show SystemCalendarSyncAccess;
import 'package:ubaa_app/src/ui/features/agenda/page/data_sheet.dart';

import '../flow_test.dart' show app, opened;
import '../support.dart';

void main() {
  Widget wrap(Widget child) => MaterialApp(
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );

  testWidgets('桌面端未提供系统日历入口时数据面板不展示系统日历卡片', (tester) async {
    await tester.pumpWidget(
      wrap(
        AgendaDataSheet(
          data: null,
          now: agendaTime(DateTime.utc(2026, 11, 2, 10)),
          available: true,
          schoolRefreshing: false,
          onRefreshSchool: () async {},
          onImportSchedule: () {},
        ),
      ),
    );
    expect(
      find.byKey(const ValueKey('agenda-system-calendar-card')),
      findsNothing,
    );
  });

  testWidgets('移动端数据面板支持开启同步、切换来源、立即同步与权限引导', (tester) async {
    final notifier = ValueNotifier(const SystemCalendarSyncState());
    addTearDown(notifier.dispose);
    var syncNowCount = 0;
    var openSettingsCount = 0;

    final access = SystemCalendarSyncAccess(
      state: notifier,
      setEnabled: (enabled) async {
        notifier.value = notifier.value.copyWith(
          settings: notifier.value.settings.copyWith(enabled: enabled),
          phase: enabled
              ? SystemCalendarSyncPhase.synced
              : SystemCalendarSyncPhase.idle,
          syncedCount: enabled ? 12 : 0,
        );
      },
      updateSources: (sources) async {
        notifier.value = notifier.value.copyWith(
          settings: notifier.value.settings.copyWith(sources: sources),
        );
      },
      setIncludeCompleted: (include) async {
        notifier.value = notifier.value.copyWith(
          settings: notifier.value.settings.copyWith(includeCompleted: include),
        );
      },
      syncNow: () async => syncNowCount++,
      openAppSettings: () async => openSettingsCount++,
    );

    await tester.pumpWidget(
      wrap(
        AgendaDataSheet(
          data: null,
          now: agendaTime(DateTime.utc(2026, 11, 2, 10)),
          available: true,
          schoolRefreshing: false,
          onRefreshSchool: () async {},
          onImportSchedule: () {},
          systemCalendar: access,
        ),
      ),
    );

    expect(
      find.byKey(const ValueKey('agenda-system-calendar-card')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('system-calendar-sync-now')),
      findsNothing,
    );

    await tester.tap(find.byKey(const ValueKey('system-calendar-toggle')));
    await tester.pumpAndSettle();
    expect(find.textContaining('已同步 12 项'), findsOneWidget);
    expect(
      notifier.value.settings.sources,
      SystemCalendarSource.values.toSet(),
    );

    await tester.tap(
      find.byKey(const ValueKey('system-calendar-source-coursework')),
    );
    await tester.pumpAndSettle();
    expect(
      notifier.value.settings.sources.contains(SystemCalendarSource.coursework),
      isFalse,
    );

    await tester.tap(
      find.byKey(const ValueKey('system-calendar-include-completed')),
    );
    await tester.pumpAndSettle();
    expect(notifier.value.settings.includeCompleted, isTrue);

    await tester.tap(find.byKey(const ValueKey('system-calendar-sync-now')));
    await tester.pumpAndSettle();
    expect(syncNowCount, 1);

    notifier.value = notifier.value.copyWith(
      phase: SystemCalendarSyncPhase.permissionDenied,
      errorMessage: '未获得系统日历完整访问权限，请在系统设置中开启',
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('system-calendar-open-settings')),
    );
    await tester.pumpAndSettle();
    expect(openSettingsCount, 1);
  });

  testWidgets('更多日程操作菜单移除冗余项，并用单选框直接切换系统日历同步', (tester) async {
    final notifier = ValueNotifier(const SystemCalendarSyncState());
    addTearDown(notifier.dispose);
    final toggled = <bool>[];
    final access = SystemCalendarSyncAccess(
      state: notifier,
      setEnabled: (enabled) async {
        toggled.add(enabled);
        notifier.value = notifier.value.copyWith(
          settings: notifier.value.settings.copyWith(enabled: enabled),
        );
      },
      updateSources: (_) async {},
      setIncludeCompleted: (_) async {},
      syncNow: () async {},
      openAppSettings: () async {},
    );
    final service = await opened(MemoryAgenda());
    await tester.pumpWidget(app(service, systemCalendar: access));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('更多日程操作'));
    await tester.pumpAndSettle();

    expect(find.text('数据与同步'), findsOneWidget);
    expect(find.text('导出日历'), findsOneWidget);
    expect(find.text('同步到系统日历'), findsOneWidget);
    expect(find.byIcon(Icons.radio_button_unchecked), findsOneWidget);
    expect(find.text('刷新学校日程'), findsNothing);
    expect(find.text('刷新课表'), findsNothing);
    expect(find.text('重新加载'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('agenda-system-calendar-menu')));
    await tester.pumpAndSettle();
    expect(toggled, [true]);

    await tester.tap(find.byTooltip('更多日程操作'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.radio_button_checked), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('agenda-system-calendar-menu')));
    await tester.pumpAndSettle();
    expect(toggled, [true, false]);
  });
}
