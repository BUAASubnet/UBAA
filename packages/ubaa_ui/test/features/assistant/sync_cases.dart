part of 'settings_test.dart';

class _Sync implements AiSyncService {
  final actions = <String>[];
  bool enabled = false;
  bool savedKey = false;
  bool unreadable = false;
  String? pending;
  @override
  Future<AiSyncState> state() async {
    if (enabled && unreadable) throw const AiException('无法核实本机同步密钥');
    return (enabled: enabled, hasKey: enabled || savedKey, pendingId: pending);
  }

  @override
  Future<void> enableConfirmed({String? recoveryCode}) async {
    enabled = true;
    actions.add(recoveryCode == null ? '启用' : '恢复');
  }

  @override
  Future<String> recoveryCode() async => 'a' * 64;
  @override
  Future<void> disable() async {
    actions.add('停用');
    enabled = false;
  }

  @override
  Future<String> checkPending(String id) async {
    expect(id, pending);
    actions.add('核对');
    throw const AiException('结果未知');
  }

  @override
  Future<void> dismissPending(String id) async {
    expect(id, pending);
    pending = null;
    actions.add('解除');
  }

  @override
  Future<String> run({bool clearConfirmed = false}) async {
    actions.add(clearConfirmed ? '两端' : '同步');
    if (pending != null) throw const AiException('结果未知');
    return '已处理';
  }
}

void _syncTests() {
  testWidgets('并发首次同步冲突提供隔离指引，保留旧恢复码前不能换钥', (tester) async {
    final service = _Service();
    service.sync.savedKey = true;
    await _mount(tester, service);
    await _tap(tester, find.text('助手加密同步'));
    await _tap(tester, find.text('两台设备首次同步冲突怎么办？'));
    expect(find.textContaining('UBAA/ai_snapshots'), findsOneWidget);
    expect(find.textContaining('不要删除'), findsOneWidget);
    await _tap(tester, find.text('用恢复码启用'));
    await _fill(tester, '恢复码', 'a' * 64);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '同意并启用'))
          .onPressed,
      isNull,
    );
    await _tap(tester, find.text('我已保管原恢复码和快照'));
    await _tap(tester, find.text('同意并启用'));
    expect(service.sync.actions, ['恢复']);
  });
  testWidgets('本机密钥失效时仍能离线停用，再用恢复码启用', (tester) async {
    final service = _Service();
    service.sync
      ..enabled = true
      ..unreadable = true;
    await _mount(tester, service);
    await _tap(tester, find.text('助手加密同步'));
    expect(find.text('手动同步'), findsNothing);
    await _tap(tester, find.text('停用同步'));
    expect(service.sync.actions, ['停用']);
    expect(find.text('用恢复码启用'), findsOneWidget);
  });
  testWidgets('停用状态可仅清本机，不需要访问云盘或另行启用', (tester) async {
    final service = _Service()..items.add(_first);
    await _mount(tester, service);
    await _tap(tester, find.text('助手加密同步'));
    await _tap(tester, find.text('仅清除本机'));
    expect(find.textContaining('不改动云盘和其他设备'), findsOneWidget);
    await _tap(tester, find.text('确认仅清除本机'));
    expect(service.sync.actions, ['本机']);
    expect(service.items, isEmpty);
  });
  testWidgets('恢复码遮挡，启用不上传，手动同步和清除两端要分别操作', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _tap(tester, find.text('助手加密同步'));
    await _tap(tester, find.text('用恢复码启用'));
    expect(tester.widget<TextField>(_field('恢复码')).obscureText, isTrue);
    await _fill(tester, '恢复码', 'a' * 64);
    await _tap(tester, find.text('同意并启用'));
    expect(service.sync.actions, ['恢复']);
    await _tap(tester, find.text('手动同步'));
    await _tap(tester, find.text('清除本机和云端'));
    await _tap(tester, find.text('取消'));
    expect(service.sync.actions, ['恢复', '同步']);
    await _tap(tester, find.text('清除本机和云端'));
    await _tap(tester, find.text('确认清除两端'));
    await _tap(tester, find.text('仅清除本机'));
    await _tap(tester, find.text('确认仅清除本机'));
    expect(service.sync.actions, ['恢复', '同步', '两端', '本机']);
    expect(find.text('启用同步'), findsOneWidget);
  });
  testWidgets('未知只核对，人工解除需确认，不跟随同步操作', (tester) async {
    final service = _Service();
    service.sync
      ..enabled = true
      ..pending = '待查';
    await _mount(tester, service);
    await _tap(tester, find.text('助手加密同步'));
    expect(find.text('清除本机和云端'), findsNothing);
    await _tap(tester, find.text('核对上次操作'));
    expect(find.text('结果未知'), findsOneWidget);
    await _tap(tester, find.text('人工核对后解除'));
    await _tap(tester, find.text('已核对，解除'));
    expect(find.text('手动同步'), findsOneWidget);
    await _tap(tester, find.text('停用同步'));
    expect(service.sync.actions, ['核对', '解除', '停用']);
  });
  testWidgets('换号关闭原账号恢复码', (tester) async {
    final service = _Service();
    service.sync.enabled = true;
    await _mount(tester, service);
    await _tap(tester, find.text('助手加密同步'));
    await _tap(tester, find.text('查看恢复码'));
    await _tap(tester, find.text('查看'));
    expect(find.byType(SelectableText), findsOneWidget);
    expect(find.byTooltip('复制恢复码'), findsOneWidget);
    expect(find.text('a' * 64), findsOneWidget);
    await _mount(tester, _Service());
    expect(find.text('a' * 64), findsNothing);
  });
}
