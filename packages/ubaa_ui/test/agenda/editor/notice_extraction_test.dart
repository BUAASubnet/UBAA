import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/agenda/view.dart';
import 'package:ubaa_ui/ubaa_ui.dart' show UbaaTheme;

import '../flow_test.dart' show app, opened;
import '../support.dart';
import '../view/adaptive_test.dart' show viewport;
import '../view/view_modes_test.dart' show at, course;
import 'pickers_support.dart';

final _create = find.byKey(const ValueKey('agenda-create'));
final _title = find.byKey(const ValueKey('agenda-title'));
final _input = find.byKey(const ValueKey('agenda-notice-input'));
final _entry = find.text('从通知提取');
const _notice = '周四 10:15 到实验室开组会，11:15 结束。';

AgendaContent _meeting() => AgendaContent(
  kind: AgendaKind.event,
  title: '组会',
  location: '实验室',
  start: at(5, 10, 15),
  end: at(5, 11, 15),
  allDay: false,
);

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.tap(target);
  await tester.pumpAndSettle();
}

// 与主界面一样，作用域只包住日程页，不包住 Navigator 推入的编辑页。
Widget _scopedApp(AgendaService service, AgendaNoticeExtractor extract) =>
    MaterialApp(
      theme: UbaaTheme.light(),
      home: Scaffold(
        body: AgendaNoticeScope(
          extractNotice: (
            profile: const AiModelProfile(
              consentConfirmed: true,
              id: 'sample',
              name: '课表助手',
              baseUrl: 'https://notice.example.org/v1',
              model: 'demo',
            ),
            extract: extract,
          ),
          child: AgendaView(
            service: service,
            scopeKey: service.accountId!,
            term: 'synthetic',
            display: AgendaDisplayOptions(now: DateTime(2026, 11, 5, 9)),
            onOpenSchool: (_) {},
          ),
        ),
      ),
    );

Future<void> _open(
  WidgetTester tester,
  AgendaService service,
  AgendaNoticeExtractor extract,
) async {
  await tester.pumpWidget(_scopedApp(service, extract));
  await tester.pumpAndSettle();
  await _tap(tester, _create);
  await _tap(tester, _entry);
}

Future<void> _send(WidgetTester tester, String text) async {
  await tester.enterText(_input, text);
  await tester.pump();
  await _tap(tester, find.text('提取'));
}

void main() {
  testWidgets('未配置时新建无入口，配置后编辑已有事项也无入口', (tester) async {
    final backend = MemoryAgenda();
    final service = await opened(backend);
    await tester.pumpWidget(app(service));
    await tester.pumpAndSettle();
    await _tap(tester, _create);
    expect(_entry, findsNothing);
    await tester.enterText(_title, '已有事项');
    await saveAgendaEditor(tester);
    await tester.pumpWidget(_scopedApp(service, (_) async => _meeting()));
    await tester.pumpAndSettle();
    await _tap(tester, find.text('已有事项'));
    await _tap(tester, find.text('编辑事项'));
    expect(tester.widget<TextFormField>(_title).controller!.text, '已有事项');
    expect(_entry, findsNothing);
    expect(backend.writes, 1);
  });

  testWidgets('手机端明确发送原文才提取，修改草稿并确认课程冲突后才写入', (tester) async {
    viewport(tester, const Size(390, 844));
    final backend = MemoryAgenda()..school.add(course());
    final sent = <String>[];
    await _open(tester, await opened(backend), (notice) async {
      sent.add(notice);
      return _meeting();
    });
    expect(find.textContaining('课表助手'), findsOneWidget);
    expect(find.textContaining('notice.example.org'), findsOneWidget);
    await _send(tester, '  \n ');
    await tester.enterText(_input, _notice);
    await tester.pumpAndSettle();
    expect(sent, isEmpty);
    await _tap(tester, find.text('提取'));
    expect(sent, [_notice]);
    expect(find.text('组会'), findsOneWidget);
    expect(find.text('10:15'), findsOneWidget);
    expect(find.text('11:15'), findsOneWidget);
    expect(backend.writes, 0);
    await tester.enterText(_title, '每周组会');
    await saveAgendaEditor(tester);
    expect(find.text('与课程时间冲突'), findsOneWidget);
    expect(backend.writes, 0);
    await _tap(tester, find.text('仍然保存'));
    expect(backend.writes, 1);
    final saved = backend.items.values.single.content;
    expect(saved.title, '每周组会');
    expect(saved.location, '实验室');
    expect(saved.start!.rfc3339, at(5, 10, 15).rfc3339);
    expect(saved.end!.rfc3339, at(5, 11, 15).rfc3339);
    expect(saved.notes, isEmpty);
  });

  testWidgets('全天提取结果保留次日零点作为结束时间', (tester) async {
    final backend = MemoryAgenda();
    await _open(
      tester,
      await opened(backend),
      (_) async => AgendaContent(
        kind: AgendaKind.event,
        title: '参观',
        allDay: true,
        start: at(6, 0),
        end: at(7, 0),
      ),
    );
    await _send(tester, '6 日全天参观');
    expect(find.text('结束（次日零点）'), findsOneWidget);
    await saveAgendaEditor(tester);
    final saved = backend.items.values.single.content;
    expect(saved.allDay, isTrue);
    expect(saved.start!.rfc3339, at(6, 0).rfc3339);
    expect(saved.end!.rfc3339, at(7, 0).rfc3339);
  });

  for (final dated in [true, false]) {
    testWidgets(dated ? '提取截止待办并保存' : '无日期待办不沿用日程时间', (tester) async {
      final backend = MemoryAgenda();
      final due = dated ? at(6, 16) : null;
      await _open(
        tester,
        await opened(backend),
        (_) async => AgendaContent(
          kind: AgendaKind.task,
          title: '交报告',
          due: due,
          allDay: false,
        ),
      );
      await _send(tester, dated ? '6 日 16 点前交报告' : '记得交报告');
      expect(find.text('无日期待办'), findsOneWidget);
      expect(find.text('截止'), dated ? findsOneWidget : findsNothing);
      expect(backend.writes, 0);
      await saveAgendaEditor(tester);
      final saved = backend.items.values.single.content;
      expect(saved.kind, AgendaKind.task);
      expect(saved.due?.rfc3339, due?.rfc3339);
      expect(saved.start, isNull);
      expect(saved.end, isNull);
    });
  }

  testWidgets('通知接收方失效时提示重新确认，不误报通知内容不足', (tester) async {
    final backend = MemoryAgenda();
    const message = '模型服务已变更，请重新确认接收方';
    await _open(
      tester,
      await opened(backend),
      (_) async => throw const AiException(message),
    );
    await _send(tester, _notice);
    expect(find.text(message), findsOneWidget);
    expect(find.textContaining('补充通知内容'), findsNothing);
    expect(backend.writes, 0);
  });

  testWidgets('提取失败不显示异常原文，返回手动编辑保留草稿', (tester) async {
    final backend = MemoryAgenda();
    await _open(
      tester,
      await opened(backend),
      (_) async => throw StateError('合成服务异常'),
    );
    await _tap(tester, find.text('手动编辑'));
    await tester.enterText(_title, '已有草稿');
    await _tap(tester, _entry);
    await _send(tester, _notice);
    expect(find.textContaining('无法提取'), findsOneWidget);
    expect(find.textContaining('合成服务异常'), findsNothing);
    await _tap(tester, find.text('手动编辑'));
    expect(find.text('已有草稿'), findsOneWidget);
    expect(backend.writes, 0);
  });

  for (final switchAccount in [false, true]) {
    testWidgets(switchAccount ? '切换账号后旧结果不进入新表单' : '主动返回手动编辑后忽略迟到结果', (
      tester,
    ) async {
      final backend = MemoryAgenda();
      final service = await opened(backend);
      final pending = Completer<AgendaContent>();
      var calls = 0;
      Future<AgendaContent> extract(String notice) {
        calls++;
        return pending.future;
      }

      await _open(tester, service, extract);
      await _send(tester, _notice);
      expect(find.text('提取中…'), findsOneWidget);
      await _tap(tester, find.text('提取中…'));
      expect(calls, 1);
      if (switchAccount) {
        await service.openAccount('synthetic-b');
        await tester.pumpWidget(_scopedApp(service, extract));
        await tester.pumpAndSettle();
        expect(_input, findsNothing);
        expect(_title, findsNothing);
        await _tap(tester, _create);
      } else {
        await _tap(tester, find.text('手动编辑'));
      }
      await tester.enterText(_title, '当前草稿');
      pending.complete(_meeting());
      await tester.pumpAndSettle();
      expect(find.text('当前草稿'), findsOneWidget);
      expect(find.text('组会'), findsNothing);
      expect(backend.writes, 0);
      expect(tester.takeException(), isNull);
    });
  }
}
