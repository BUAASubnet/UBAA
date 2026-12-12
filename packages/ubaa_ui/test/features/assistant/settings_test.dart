import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/assistant/settings.dart';
import 'package:ubaa_ui/src/theme.dart';

part 'memory_cases.dart';
part 'sync_cases.dart';
part 'study_cases.dart';

const _first = AiModelProfile(
  id: 'one',
  name: '常用服务',
  baseUrl: 'https://one.example.org/v1',
  model: 'model-a',
  fullAccess: true,
);
const _second = AiModelProfile(
  id: 'two',
  name: '备用服务',
  baseUrl: 'https://two.example.org',
  model: 'model-b',
);

class _Service implements AiService {
  @override
  bool sensitiveInput(String text) => text.contains('演示凭据值');
  @override
  final _Sync sync = _Sync();
  @override
  final _Memories memories = _Memories();
  final items = <AiModelProfile>[];
  final saves = <(AiModelProfile, String?)>[];
  final tests = <(AiModelProfile, String?)>[];
  AiCapabilities result = (
    streaming: true,
    tools: true,
    streamIssue: null,
    toolIssue: null,
  );
  final selections = <String>[];
  final deletions = <String>[];
  Object? loadError, testError, saveError;
  Completer<void>? pending;

  @override
  Future<List<AiModelProfile>> profiles() async {
    if (loadError case final error?) throw error;
    return List.of(items);
  }

  @override
  Future<void> save(AiModelProfile profile, String? apiKey) async {
    saves.add((profile, apiKey));
    if (saveError case final error?) throw error;
    items.removeWhere((item) => item.id == profile.id);
    items.insert(0, profile);
  }

  @override
  Future<AiCapabilities> test(AiModelProfile profile, String? apiKey) async {
    tests.add((profile, apiKey));
    if (testError case final error?) throw error;
    await pending?.future;
    return result;
  }

  @override
  Future<void> select(String id) async {
    selections.add(id);
    items.insert(0, items.removeAt(items.indexWhere((item) => item.id == id)));
  }

  @override
  Future<void> delete(String id) async {
    deletions.add(id);
    items.removeWhere((item) => item.id == id);
  }

  @override
  Future<AgendaContent> draft(
    String notice, {
    required AiModelProfile expectedProfile,
  }) => throw UnimplementedError();
  @override
  Stream<String> chat(
    String prompt, {
    required AiModelProfile expectedProfile,
    String? conversationId,
    int? authorizedRevision,
    AiTurnTools? tools,
  }) => throw UnimplementedError();
  @override
  Future<List<AiConversation>> conversations() => throw UnimplementedError();
  @override
  Future<String> createConversation(
    String title, {
    required String serviceId,
  }) => throw UnimplementedError();
  @override
  Future<List<String>> searchMessages(String query) =>
      throw UnimplementedError();
  @override
  Future<AiPreview> messages(String id) => throw UnimplementedError();
  @override
  Future<void> renameConversation(String id, String title) =>
      throw UnimplementedError();
  @override
  Future<void> deleteConversation(String id) => throw UnimplementedError();
  @override
  Future<void> clearConversations() => throw UnimplementedError();
  int localClears = 0;
  Object? clearError;
  @override
  Future<void> clearLocalData() async {
    localClears++;
    if (clearError case final error?) throw error;
    sync.actions.add('本机');
    sync.enabled = false;
    items.clear();
    await memories.setEnabled(false);
    await memories.clear();
  }

  @override
  void resetTemporary() => throw UnimplementedError();
}

Future<void> _mount(WidgetTester tester, _Service service) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: AiSettingsPage(service: service),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Finder _field(String label) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.decoration?.labelText == label,
);

Future<void> _fill(WidgetTester tester, String label, String value) async {
  final target = _field(label);
  await tester.ensureVisible(target);
  await tester.enterText(target, value);
  await tester.pumpAndSettle();
}

void main() {
  _memoryTests();
  _studyTests();
  _syncTests();
  testWidgets('启用前说明同步范围，取消不访问云盘', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _tap(tester, find.text('助手加密同步'));
    await _tap(tester, find.text('启用同步'));
    expect(find.textContaining('临时对话'), findsWidgets);
    expect(find.textContaining('目标进度'), findsOneWidget);
    await _tap(tester, find.text('取消'));
    expect(find.text('手动同步'), findsNothing);
    expect(service.sync.actions, isEmpty);
  });
  testWidgets('没有模型服务也能管理个人记忆，初次打开默认关闭', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _tap(tester, find.text('个人记忆'));
    expect(find.text('使用个人记忆'), findsOneWidget);
    expect(find.text('添加记忆'), findsNothing);
    expect(service.tests, isEmpty);
  });

  _serviceListTests();
  _permissionTests();
  _connectionTests();
}

void _serviceListTests() {
  testWidgets('新建默认逐条确认，测试仅由用户触发，告知并确认后才保存', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final service = _Service();
    await _mount(tester, service);
    await _tap(tester, find.text('添加服务'));
    await _fill(tester, '服务名称', '新服务');
    await _fill(tester, '服务地址', 'https://new.example.org/v1');
    await _fill(tester, '模型名称', 'model-c');
    final key = tester.widget<TextField>(_field('API 密钥'));
    expect(key.obscureText, isTrue);
    expect(key.enableSuggestions, isFalse);
    expect(key.autocorrect, isFalse);
    await _tap(tester, find.text('测试连接'));
    expect(service.tests, isEmpty);
    await _fill(tester, 'API 密钥', '合成输入');
    expect(find.textContaining('合成文本'), findsOneWidget);
    expect(service.tests, isEmpty);
    await _tap(tester, find.text('测试连接'));
    expect(service.tests.single.$2, '合成输入');
    expect(find.text('连接成功'), findsOneWidget);
    expect(find.textContaining('已收到多段文本'), findsOneWidget);
    expect(find.textContaining('已执行本机测试工具'), findsOneWidget);
    await _tap(tester, find.text('保存'));
    expect(find.textContaining('所需的上下文'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.textContaining('new.example.org'),
      ),
      findsOneWidget,
    );
    await _tap(tester, find.text('取消'));
    expect(service.saves, isEmpty);
    await _tap(tester, find.text('保存'));
    await _tap(tester, find.text('同意并保存'));
    final (profile, secret) = service.saves.single;
    expect(profile.id, isEmpty);
    expect(profile.fullAccess, isFalse);
    expect(profile.model, 'model-c');
    expect(secret, '合成输入');
    expect(service.tests, hasLength(1));
    expect(find.text('新服务'), findsOneWidget);
    expect(find.text('合成输入'), findsNothing);
  });

  testWidgets('按首项标记当前服务，切换与删除后重新读取列表', (tester) async {
    final service = _Service()..items.addAll([_first, _second]);
    await _mount(tester, service);
    expect(
      tester.widget<ListTile>(find.widgetWithText(ListTile, '常用服务')).selected,
      isTrue,
    );
    await _tap(tester, find.text('备用服务'));
    expect(service.selections, ['two']);
    expect(
      tester.widget<ListTile>(find.widgetWithText(ListTile, '备用服务')).selected,
      isTrue,
    );
    await _tap(tester, find.byTooltip('编辑服务').first);
    await tester.scrollUntilVisible(
      find.text('删除服务'),
      240,
      scrollable: find
          .descendant(
            of: find.byType(Dialog),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await _tap(tester, find.text('删除服务'));
    await _tap(tester, find.text('取消'));
    expect(service.deletions, isEmpty);
    await _tap(tester, find.text('删除服务'));
    expect(find.textContaining('保留本机历史对话'), findsOneWidget);
    await _tap(tester, find.text('确认删除'));
    expect(service.deletions, ['two']);
    expect(find.text('备用服务'), findsNothing);
    expect(service.tests, isEmpty);
  });
}

Future<void> _scrollEditor(
  WidgetTester tester,
  Finder target,
  double step,
) async {
  await tester.scrollUntilVisible(
    target,
    step,
    scrollable: find
        .descendant(of: find.byType(Dialog), matching: find.byType(Scrollable))
        .first,
  );
}

void _permissionTests() {
  testWidgets('全部权限不自动允许校园外发，持续允许须核对接收方，关闭可直接保存', (tester) async {
    final service = _Service()..items.add(_first);
    await _mount(tester, service);
    await _tap(tester, find.byTooltip('编辑服务'));
    await _scrollEditor(tester, find.text('持续允许校园查询'), 240);
    await _tap(tester, find.text('持续允许校园查询'));
    await _tap(tester, find.text('保存'));
    expect(service.saves, isEmpty);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.textContaining('one.example.org'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.textContaining('地点'),
      ),
      findsOneWidget,
    );
    await _tap(tester, find.text('同意并保存'));
    expect(service.saves.single.$1.campusAccess, isTrue);
    await _tap(tester, find.byTooltip('编辑服务'));
    await _scrollEditor(tester, find.text('持续允许校园查询'), 240);
    await _tap(tester, find.text('持续允许校园查询'));
    await _tap(tester, find.text('保存'));
    expect(service.saves.last.$1.campusAccess, isFalse);
  });
  testWidgets('编辑不回填密钥，原地址留空时沿用密钥，可撤销全部权限', (tester) async {
    final service = _Service()..items.add(_first);
    await _mount(tester, service);
    await _tap(tester, find.byTooltip('编辑服务'));
    expect(
      tester.widget<TextField>(_field('API 密钥')).controller!.text,
      isEmpty,
    );
    await _tap(tester, find.text('测试连接'));
    expect(service.tests.single.$2, isNull);
    await _tap(tester, find.text('逐条确认'));
    await _scrollEditor(tester, _field('服务名称'), -240);
    await _fill(tester, '服务名称', '新名称');
    await _tap(tester, find.text('保存'));
    final (profile, secret) = service.saves.single;
    expect(profile.id, 'one');
    expect(profile.fullAccess, isFalse);
    expect(secret, isNull);
    expect(find.text('新名称'), findsOneWidget);
  });

  testWidgets('更换地址清除先前输入，禁止复用密钥测试或保存，并重置权限', (tester) async {
    final service = _Service()..items.add(_first);
    await _mount(tester, service);
    await _tap(tester, find.byTooltip('编辑服务'));
    await _fill(tester, 'API 密钥', '旧地址输入');
    await _fill(tester, '服务地址', 'https://other.example.org/v1');
    expect(
      tester.widget<TextField>(_field('API 密钥')).controller!.text,
      isEmpty,
    );
    await _tap(tester, find.text('测试连接'));
    await _tap(tester, find.text('保存'));
    expect(service.tests, isEmpty);
    expect(service.saves, isEmpty);
    await _tap(tester, find.text('全部权限'));
    await _scrollEditor(tester, _field('API 密钥'), -240);
    await _fill(tester, 'API 密钥', '新地址输入');
    await _tap(tester, find.text('测试连接'));
    expect(service.tests.single.$1.fullAccess, isFalse);
    expect(service.tests.single.$2, '新地址输入');
    await _tap(tester, find.text('保存'));
    expect(find.textContaining('保留本机历史对话'), findsOneWidget);
    await _tap(tester, find.text('同意并保存'));
    final (profile, secret) = service.saves.single;
    expect(profile.id, 'one');
    expect(profile.baseUrl, 'https://other.example.org/v1');
    expect(profile.fullAccess, isFalse);
    expect(secret, '新地址输入');
  });

  testWidgets('授予全部权限前明确说明自动执行范围、有效期和撤销方式', (tester) async {
    final service = _Service()..items.add(_second);
    await _mount(tester, service);
    await _tap(tester, find.byTooltip('编辑服务'));
    await _scrollEditor(tester, find.text('全部权限'), 240);
    await _tap(tester, find.text('全部权限'));
    await _tap(tester, find.text('保存'));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 560);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    for (final phrase in [
      '明确委托',
      '自主选择目标',
      '自动执行',
      '选择文件后',
      '提交作业',
      '永久删除',
      '无法恢复',
      '扫码',
      '有歧义',
      '从通知导入',
      '持续有效',
      '撤销',
      '校园查询',
      'two.example.org',
    ]) {
      expect(
        find.descendant(of: dialog, matching: find.textContaining(phrase)),
        findsOneWidget,
      );
    }
    final scroll = find.descendant(
      of: dialog,
      matching: find.byType(Scrollable),
    );
    expect(scroll, findsOneWidget);
    final position = tester.state<ScrollableState>(scroll).position;
    expect(position.maxScrollExtent, greaterThan(0));
    await tester.drag(scroll, const Offset(0, -540));
    await tester.pumpAndSettle();
    expect(position.pixels, greaterThan(0));
    expect(service.saves, isEmpty);
    expect(find.textContaining('重要操作仍需确认'), findsNothing);
    expect(find.textContaining('办理学校业务仍需选择目标'), findsNothing);
    await _tap(tester, find.text('取消'));
    expect(service.saves, isEmpty);
    await _tap(tester, find.text('保存'));
    await _tap(tester, find.text('开启全部权限并保存'));
    expect(service.saves.single.$1.fullAccess, isTrue);
    expect(service.tests, isEmpty);
  });
}

void _connectionTests() {
  testWidgets('文本可用而工具不兼容时，分项提示并允许重测和保存', (tester) async {
    final service = _Service()
      ..items.add(_second)
      ..result = (
        streaming: false,
        tools: false,
        streamIssue: null,
        toolIssue: '请切换支持工具调用的模型',
      );
    await _mount(tester, service);
    await _tap(tester, find.byTooltip('编辑服务'));
    await _tap(tester, find.text('测试连接'));
    expect(find.textContaining('文本回答可用'), findsOneWidget);
    expect(find.textContaining('仅收到一段'), findsOneWidget);
    expect(find.textContaining('请切换支持工具调用的模型'), findsOneWidget);
    expect(service.saves, isEmpty);
    await _tap(tester, find.text('重新测试'));
    expect(service.tests, hasLength(2));
    await _fill(tester, '模型名称', '新模型');
    expect(find.textContaining('文本回答可用'), findsNothing);
    await _tap(tester, find.text('保存'));
    expect(service.saves, hasLength(1));
  });
  testWidgets('检测前拦截模型名和服务名中的密钥，不能保存或反射原文', (tester) async {
    final service = _Service()..items.add(_second);
    await _mount(tester, service);
    await _tap(tester, find.byTooltip('编辑服务'));
    await _fill(tester, '模型名称', '演示凭据值');
    await _tap(tester, find.text('测试连接'));
    expect(service.tests, isEmpty);
    expect(find.textContaining('凭据'), findsWidgets);
    await _tap(tester, find.text('保存'));
    expect(service.saves, isEmpty);
  });
  testWidgets('地址必须使用 HTTPS，不能夹带账号或查询参数', (tester) async {
    final service = _Service()..items.add(_first);
    await _mount(tester, service);
    await _tap(tester, find.byTooltip('编辑服务'));
    for (final url in [
      'http://one.example.org',
      'https://name@one.example.org',
      'https://one.example.org?key=demo',
    ]) {
      await _fill(tester, '服务地址', url);
      await _fill(tester, 'API 密钥', '合成输入');
      await _tap(tester, find.text('测试连接'));
      expect(find.textContaining('请输入 HTTPS'), findsOneWidget);
      await _tap(tester, find.text('保存'));
      expect(find.byType(AlertDialog), findsNothing);
    }
    expect(service.tests, isEmpty);
    expect(service.saves, isEmpty);
  });

  testWidgets('读取可重试，操作不重入，只显示安全的异常提示', (tester) async {
    final service = _Service()
      ..items.add(_second)
      ..loadError = const AiException('读取失败');
    await _mount(tester, service);
    expect(find.text('读取失败'), findsOneWidget);
    service.loadError = null;
    await _tap(tester, find.text('重试'));
    await _tap(tester, find.byTooltip('编辑服务'));
    service.pending = Completer<void>();
    await tester.tap(find.text('测试连接'));
    await tester.pump();
    await tester.tap(find.text('保存'));
    expect(service.saves, isEmpty);
    service.pending!.complete();
    await tester.pumpAndSettle();
    expect(service.tests, hasLength(1));
    service.testError = const AiException('请检查模型名称');
    await _fill(tester, '模型名称', 'model-d');
    expect(find.text('连接成功'), findsNothing);
    await _tap(tester, find.text('测试连接'));
    expect(find.text('请检查模型名称'), findsOneWidget);
    service.saveError = StateError('原始错误内容');
    await _tap(tester, find.text('保存'));
    expect(find.textContaining('原始错误内容'), findsNothing);
    expect(find.text('保存失败，请重试'), findsOneWidget);
    expect(find.byType(AiSettingsPage, skipOffstage: false), findsOneWidget);
  });
}
