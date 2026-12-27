import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_test_support/navigation.dart';
import '../support/home_shell_harness.dart';

void main() {
  testWidgets('关于版本读取失败可重试且外链失败可复制准确地址', (tester) async {
    var calls = 0;
    String? clipboard;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData')
          clipboard = (call.arguments as Map)['text'] as String;
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await _mount(
      tester,
      version: () async {
        if (++calls == 1) throw StateError('不可输出原始错误');
        return '2.3.4+18';
      },
      open: (_) async => false,
    );
    await _open(tester);
    expect(find.text('版本信息暂不可用'), findsOneWidget);
    expect(find.textContaining('不可输出原始错误'), findsNothing);
    await tester.tap(find.text('重新读取版本'));
    await tester.pumpAndSettle();
    expect(find.text('版本 2.3.4+18'), findsOneWidget);
    await tester.ensureVisible(find.text(AppLink.feedback.label));
    await tester.tap(find.text(AppLink.feedback.label));
    await tester.pumpAndSettle();
    expect(find.text(AppLink.feedback.url), findsOneWidget);
    await tester.tap(find.text('复制地址'));
    await tester.pumpAndSettle();
    expect(clipboard, 'https://github.com/BUAASubnet/UBAA/issues');
  });

  testWidgets('关于离开后迟到外链失败不弹回旧页且在途不重复打开', (tester) async {
    final pending = Completer<bool>();
    var calls = 0;
    await _mount(
      tester,
      open: (_) {
        calls++;
        return pending.future;
      },
    );
    await _open(tester);
    await tester.ensureVisible(find.text(AppLink.project.label));
    await tester.tap(find.text(AppLink.project.label));
    await tester.pump();
    expect(
      tester
          .widget<ListTile>(
            find.widgetWithText(ListTile, AppLink.project.label),
          )
          .enabled,
      isFalse,
    );
    // 宽屏“关于”与侧栏分类同级，没有返回；切到首页离开。
    await tester.tap(find.byIcon(Icons.home_outlined).hitTestable().first);
    await tester.pumpAndSettle();
    pending.complete(false);
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(find.text('链接未能打开'), findsNothing);
    expect(find.text('关于'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('关于页在600px宽窄断点之间对称衔接且不遗留脏栈', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(900, 900);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _mount(tester);
    await _open(tester);
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.widgetWithText(AppBar, '关于'), findsOneWidget);
    expect(find.byTooltip('返回'), findsNothing);
    expect(
      tester
          .widget<IconButton>(
            find.byWidgetPredicate((w) => w is IconButton && w.tooltip == '关于'),
          )
          .isSelected,
      isTrue,
    );

    // 宽 -> 窄：保留关于页并压入「我的」栈顶，带返回按钮。
    tester.view.physicalSize = const Size(402, 900);
    await tester.pumpAndSettle();
    expect(find.byType(NavigationRail), findsNothing);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.widgetWithText(AppBar, '关于'), findsOneWidget);
    expect(find.byTooltip('返回'), findsOneWidget);

    // 窄 -> 宽：弹出「我的」二级关于路由并切回独立关于标签，侧栏高亮且无返回按钮。
    tester.view.physicalSize = const Size(900, 900);
    await tester.pumpAndSettle();
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.widgetWithText(AppBar, '关于'), findsOneWidget);
    expect(find.byTooltip('返回'), findsNothing);
    expect(
      tester
          .widget<IconButton>(
            find.byWidgetPredicate((w) => w is IconButton && w.tooltip == '关于'),
          )
          .isSelected,
      isTrue,
    );

    // 切到「我的」应直接位于根页，不残留关于二级路由。
    await openUtility(tester, '我的');
    expect(find.widgetWithText(AppBar, '我的'), findsOneWidget);
    expect(find.byTooltip('返回'), findsNothing);

    // 再次缩窄并从「我的」进入关于后点返回，回到「我的」底栏根页。
    tester.view.physicalSize = const Size(402, 900);
    await tester.pumpAndSettle();
    await _open(tester);
    expect(find.widgetWithText(AppBar, '关于'), findsOneWidget);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '我的'), findsOneWidget);
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      UiDestination.me.index,
    );
  });
}

Future<void> _mount(
  WidgetTester tester, {
  Future<String?> Function()? version,
  Future<bool> Function(AppLink)? open,
}) => tester.pumpWidget(
  MaterialApp(
    theme: UbaaTheme.light(),
    home: ShellFixture(onLoadAppVersion: version, onOpenAppLink: open).build(),
  ),
);

Future<void> _open(WidgetTester tester) => openUtility(tester, '关于');
