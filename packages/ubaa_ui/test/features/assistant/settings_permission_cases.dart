part of 'settings_test.dart';

Future<void> _edit(WidgetTester tester, _Service service) async {
  await _mount(tester, service);
  await _tap(tester, find.byTooltip('编辑服务').first);
}

void _permissionTests() {
  testWidgets('编辑旧档不再提供旧权限，展示两层资料分组且不沿用旧开关', (tester) async {
    final service = _Service()
      ..items.add(
        const AiModelProfile(
          id: 'legacy',
          name: '原服务',
          baseUrl: 'https://api.deepseek.com',
          model: 'deepseek-flash',
          fullAccess: true,
          campusAccess: true,
        ),
      );
    await _edit(tester, service);
    await _tap(tester, find.text('资料与办理权限'));
    expect(find.text('日常校园资料'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('敏感个人资料'),
      300,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('敏感个人资料'), findsOneWidget);
    expect(find.text('自动续借单本图书'), findsNothing);
    expect(find.text('旧版单笔办理'), findsNothing);
    expect(find.text('旧版校园查询摘要'), findsNothing);
    await _tap(tester, find.text('完成'));
    await _tap(tester, find.text('保存'));
    final revoked = service.saves.single.$1;
    expect(revoked.campusAccess || revoked.fullAccess, isFalse);
    expect(revoked.permissions!.categories, isEmpty);
  });

  testWidgets('新建默认勾选全部日常校园资料且关闭敏感资料，可逐项调整并一起确认', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _tap(tester, find.text('添加服务'));
    await _preset(tester, AiProviderPreset.deepSeek);
    await _fill(tester, 'API 密钥', '合成输入');
    await _tap(tester, find.text('资料与办理权限'));
    expect(find.text('自动续借单本图书'), findsNothing);
    await _tap(tester, find.text('课表与考试'));
    await tester.scrollUntilVisible(
      find.text('财务收入'),
      300,
      scrollable: find.byType(Scrollable).last,
    );
    await _tap(tester, find.text('财务收入'));
    await _tap(tester, find.text('完成'));
    await _tap(tester, find.text('保存'));
    final dialog = find.byType(AlertDialog);
    expect(
      find.descendant(of: dialog, matching: find.textContaining('逐笔确认')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.textContaining('财务收入')),
      findsOneWidget,
    );
    expect(service.saves, isEmpty);
    await _tap(tester, find.text('同意并保存'));
    final saved = service.saves.single.$1;
    expect(saved.allows(AiDataCategory.calendar), isFalse);
    expect(saved.allows(AiDataCategory.loans), isTrue);
    expect(saved.allows(AiDataCategory.finance), isTrue);
    expect(saved.allows(AiDataCategory.health), isFalse);
    expect(saved.fullAccess, isFalse);
    await _tap(tester, find.byTooltip('编辑服务'));
    await _fill(tester, '模型名称', 'another-model');
    await _tap(tester, find.text('资料与办理权限'));
    expect(find.text('自动续借单本图书'), findsNothing);
    await _tap(tester, find.text('完成'));
    await _tap(tester, find.text('保存'));
    expect(
      service.saves.last.$1.permissions!.categories,
      saved.permissions!.categories,
    );
  });

  _editAccessTests();
}

void _editAccessTests() {
  testWidgets('同址换模型和缩小范围直接保存，再扩权只确认一次且不影响另一档', (tester) async {
    final original = _second.copyWith(
      permissions: AiProfilePermissions(
        categories: [AiDataCategory.loans, AiDataCategory.calendar],
      ),
    );
    final service = _Service()..items.addAll([original, _first]);
    await _edit(tester, service);
    expect(
      tester.widget<TextField>(_field('API 密钥')).controller!.text,
      isEmpty,
    );
    await _fill(tester, '服务地址', 'https://two.example.org/v1/');
    await _fill(tester, '模型名称', 'model-new');
    await _tap(tester, find.text('资料与办理权限'));
    expect(find.text('自动续借单本图书'), findsNothing);
    expect(find.text('旧版单笔办理'), findsNothing);
    await _tap(tester, find.text('课表与考试'));
    await _tap(tester, find.text('完成'));
    await _tap(tester, find.text('保存'));
    final (saved, key) = service.saves.single;
    expect(key, isNull);
    expect(saved.permissions!.categories, {AiDataCategory.loans});
    await _tap(tester, find.byTooltip('编辑服务').first);
    await _tap(tester, find.text('资料与办理权限'));
    await _tap(tester, find.text('本机日程与待办'));
    await _tap(tester, find.text('完成'));
    await _tap(tester, find.text('保存'));
    expect(service.saves, hasLength(1));
    await _tap(tester, find.text('同意并保存'));
    expect(service.saves.last.$1.permissions!.categories, {
      AiDataCategory.loans,
      AiDataCategory.agenda,
    });
    expect(service.items.last, same(_first));
  });

  testWidgets('改地址不带走已填密钥或原授权，测试、列表、保存均检查新密钥', (tester) async {
    final service = _Service()
      ..items.add(
        _first.copyWith(
          permissions: AiProfilePermissions(categories: aiTaskCategories),
        ),
      );
    await _edit(tester, service);
    await _fill(tester, 'API 密钥', '原地址输入');
    await _fill(tester, '服务地址', 'https://other.example.org/v1');
    await _tap(tester, find.text('获取模型列表'));
    await _tap(tester, find.text('测试连接'));
    await _tap(tester, find.text('保存'));
    expect(service.tests, isEmpty);
    expect(service.lists, isEmpty);
    expect(service.saves, isEmpty);
    await _fill(tester, 'API 密钥', '新地址输入');
    await _tap(tester, find.text('测试连接'));
    expect(service.tests.single.$1.fullAccess, isFalse);
    expect(service.tests.single.$2, '新地址输入');
    await _tap(tester, find.text('保存'));
    expect(find.textContaining('保留本机历史对话'), findsOneWidget);
    await _tap(tester, find.text('同意并保存'));
    final (saved, key) = service.saves.single;
    expect(saved.id, _first.id);
    expect(saved.permissions, isNull);
    expect(saved.fullAccess || saved.campusAccess, isFalse);
    expect(saved.probe, isNull);
    expect(key, '新地址输入');
  });
}
