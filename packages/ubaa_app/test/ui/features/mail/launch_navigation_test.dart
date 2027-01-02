import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_app/src/ui/features/dormitory/view.dart'
    show DormitoryView;
import 'package:ubaa_app/src/ui/features/libbook/bookings_view.dart'
    show LibbookBookingsView;
import 'package:ubaa_app/src/ui/features/mail/compose_page.dart'
    show MailComposePage;
import 'package:ubaa_test_support/ubaa_test_support.dart'
    show FakeBridgeSessionClient;

import '../../support/home_shell_harness.dart';

final class _FakeMailService implements MailService {
  List<MailEnvelope> inbox = [
    const MailEnvelope(
      target: MailTarget(folder: 'INBOX', uidValidity: 1, uid: 10),
      subject: '第一封通知邮件',
      from: [MailAddress(name: '教务处', address: 'jwc@buaa.edu.cn')],
      to: [],
      dateUnixSecs: 1763251200,
      seen: true,
      flagged: false,
      hasAttachments: false,
      sizeBytes: 1024,
    ),
  ];
  List<MailEnvelope> inboxPage2 = const [];
  List<MailEnvelope> sent = const [];
  int? inboxNextBeforeUid;
  int fetchListCalls = 0;
  final List<MailTarget> openedDetailTargets = [];
  final List<MailTarget> setSeenTargets = [];
  List<int> get openedDetailUids =>
      openedDetailTargets.map((t) => t.uid).toList();

  @override
  Future<MailBindingStatus> bindingStatus() async => const MailBindingStatus(
    email: '23000001@buaa.edu.cn',
    aliases: [],
    bound: true,
    bindingEpoch: 1,
  );

  @override
  Future<ReadResult<List<MailFolder>>?> cachedFolders(int bindingEpoch) async =>
      null;

  @override
  Future<ReadResult<List<MailFolder>>> fetchFolders(int bindingEpoch) async =>
      ReadResult(
        data: [
          MailFolder(
            name: 'INBOX',
            displayName: '收件箱',
            kind: MailFolderKind.inbox,
            unreadCount: 1,
            totalCount: inbox.length + inboxPage2.length,
          ),
          MailFolder(
            name: 'Sent',
            displayName: '已发送',
            kind: MailFolderKind.sent,
            unreadCount: 0,
            totalCount: sent.length,
          ),
        ],
      );

  @override
  Future<ReadResult<MailInboxSnapshot>?> cachedList(
    int bindingEpoch,
    MailQuery query,
  ) async => null;

  @override
  Future<ReadResult<MailInboxSnapshot>> fetchList(
    int bindingEpoch,
    MailQuery query,
  ) async {
    fetchListCalls++;
    if (query.folder == 'Sent') {
      return ReadResult(
        data: MailInboxSnapshot(
          folder: query.folder,
          uidValidity: 2,
          totalCount: sent.length,
          unreadCount: 0,
          items: List.of(sent),
        ),
      );
    }
    if (query.beforeUid != null) {
      return ReadResult(
        data: MailInboxSnapshot(
          folder: query.folder,
          uidValidity: 1,
          totalCount: inbox.length + inboxPage2.length,
          unreadCount: inboxPage2.where((e) => !e.seen).length,
          items: List.of(inboxPage2),
          nextBeforeUid: null,
        ),
      );
    }
    return ReadResult(
      data: MailInboxSnapshot(
        folder: query.folder,
        uidValidity: 1,
        totalCount: inbox.length + inboxPage2.length,
        unreadCount: inbox.where((e) => !e.seen).length,
        items: List.of(inbox),
        nextBeforeUid: inboxNextBeforeUid,
      ),
    );
  }

  @override
  Future<MailDetail> detail({
    required int bindingEpoch,
    required MailTarget target,
    bool allowLarge = false,
  }) async {
    openedDetailTargets.add(target);
    final all = [...inbox, ...inboxPage2, ...sent];
    final env = all.firstWhere(
      (e) => e.target.folder == target.folder && e.target.uid == target.uid,
    );
    return MailDetail(
      envelope: env,
      cc: const [],
      replyTo: const [],
      plainText: '这是 ${target.folder} UID ${target.uid} 的正文内容',
      textBody: '这是 ${target.folder} UID ${target.uid} 的正文内容',
      inlineAssets: const [],
      attachments: const [],
      truncatedDueToSize: false,
      rawSizeBytes: 1024,
    );
  }

  @override
  Future<void> setSeen({
    required int bindingEpoch,
    required MailTarget target,
    required bool value,
  }) async {
    setSeenTargets.add(target);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('ShellUtility 已在栈顶时再次触发深链不空操作，邮箱触发刷新并直达 openUid 详情', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 874);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final mail = _FakeMailService();
    final mailAccess = MailAccess(
      service: mail,
      ensureRestored: mail.bindingStatus,
      bind: (_, _) => mail.bindingStatus(),
      unbind: () async {},
      addAlias: (_) => mail.bindingStatus(),
      removeAlias: (_) => mail.bindingStatus(),
      openExternalUrl: (_) async => true,
    );

    final fixture = ShellFixture(mailAccess: mailAccess);
    await tester.pumpWidget(
      MaterialApp(theme: UbaaTheme.light(), home: fixture.build()),
    );
    await tester.pumpAndSettle();

    final shell = tester.state<WidgetNavigationState>(
      find.byType(UbaaMainShell),
    );

    // 首次打开校园邮箱。
    await shell.openLaunch(
      const UtilityAppLaunch(utility: AppLaunchUtility.mail),
      (_) async => null,
      () => true,
    );
    await tester.pumpAndSettle();
    expect(find.byType(MailInboxPage), findsOneWidget);
    expect(mail.fetchListCalls, 1);

    // 新邮件到达后，用户停留在邮箱栈顶时点击带 forceRefresh=true & openUid=42 的通知。
    mail.inbox = [
      const MailEnvelope(
        target: MailTarget(folder: 'INBOX', uidValidity: 1, uid: 42),
        subject: '重要：奖学金公示',
        from: [MailAddress(name: '学生处', address: 'xsc@buaa.edu.cn')],
        to: [],
        dateUnixSecs: 1763254800,
        seen: false,
        flagged: false,
        hasAttachments: false,
        sizeBytes: 2048,
      ),
      ...mail.inbox,
    ];

    await shell.openLaunch(
      const UtilityAppLaunch(
        utility: AppLaunchUtility.mail,
        forceRefresh: true,
        openUid: '42',
      ),
      (_) async => null,
      () => true,
    );
    await tester.pumpAndSettle();

    expect(mail.fetchListCalls, 2);
    expect(find.byType(MailDetailPage), findsOneWidget);
    expect(mail.openedDetailUids, contains(42));
    expect(find.textContaining('UID 42 的正文内容'), findsOneWidget);
  });

  testWidgets('宿舍页已在栈顶时收到 forceRefresh 深链触发在线重刷', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 874);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    var reads = 0;
    final fixture = ShellFixture(
      dormitoryRead: () async {
        reads++;
        return ReadResult(
          data: DormitorySnapshot(
            dormitory: const DormitoryInfo(
              campus: '沙河校区',
              area: '公寓区',
              building: '1号公寓',
              floor: '3层',
              room: '301',
              bed: '1号床',
              bedCode: 'SH-1-301-1',
            ),
            meters: const [],
          ),
        );
      },
    );
    await tester.pumpWidget(
      MaterialApp(theme: UbaaTheme.light(), home: fixture.build()),
    );
    await tester.pumpAndSettle();

    final shell = tester.state<WidgetNavigationState>(
      find.byType(UbaaMainShell),
    );
    await shell.openLaunch(
      const UtilityAppLaunch(utility: AppLaunchUtility.dormitory),
      (_) async => null,
      () => true,
    );
    await tester.pumpAndSettle();
    expect(find.byType(DormitoryView), findsOneWidget);
    expect(reads, 1);

    await shell.openLaunch(
      const UtilityAppLaunch(
        utility: AppLaunchUtility.dormitory,
        forceRefresh: true,
      ),
      (_) async => null,
      () => true,
    );
    await tester.pumpAndSettle();
    expect(reads, 2);
  });

  testWidgets('写信页未保存编辑受保护：收到邮箱 openUid 深链不弹掉 MailComposePage，关闭写信后再延后打开', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 874);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final mail = _FakeMailService()
      ..inbox = [
        const MailEnvelope(
          target: MailTarget(folder: 'INBOX', uidValidity: 1, uid: 42),
          subject: '新邮件 42',
          from: [MailAddress(name: '学生处', address: 'xsc@buaa.edu.cn')],
          to: [],
          dateUnixSecs: 1763254800,
          seen: false,
          flagged: false,
          hasAttachments: false,
          sizeBytes: 2048,
        ),
      ];
    final mailAccess = MailAccess(
      service: mail,
      ensureRestored: mail.bindingStatus,
      bind: (_, _) => mail.bindingStatus(),
      unbind: () async {},
      addAlias: (_) => mail.bindingStatus(),
      removeAlias: (_) => mail.bindingStatus(),
      openExternalUrl: (_) async => true,
    );

    final fixture = ShellFixture(mailAccess: mailAccess);
    await tester.pumpWidget(
      MaterialApp(theme: UbaaTheme.light(), home: fixture.build()),
    );
    await tester.pumpAndSettle();

    final shell = tester.state<WidgetNavigationState>(
      find.byType(UbaaMainShell),
    );
    await shell.openLaunch(
      const UtilityAppLaunch(utility: AppLaunchUtility.mail),
      (_) async => null,
      () => true,
    );
    await tester.pumpAndSettle();
    expect(find.byType(MailInboxPage), findsOneWidget);

    // 点击写邮件进入 MailComposePage 并输入未保存内容。
    await tester.tap(find.byKey(const ValueKey('mail-compose-fab')));
    await tester.pumpAndSettle();
    expect(find.byType(MailComposePage), findsOneWidget);
    final subjectField = find.byType(TextField).at(1);
    await tester.enterText(subjectField, '未保存的重要草稿');
    await tester.pumpAndSettle();

    // 写信过程中收到带 openUid=42 的深链 -> 绝不能弹掉写信页，也不得在写信页上方压入详情页。
    await shell.openLaunch(
      const UtilityAppLaunch(
        utility: AppLaunchUtility.mail,
        forceRefresh: true,
        openUid: '42',
      ),
      (_) async => null,
      () => true,
    );
    await tester.pumpAndSettle();

    expect(find.byType(MailComposePage), findsOneWidget);
    expect(find.text('未保存的重要草稿'), findsOneWidget);
    expect(find.byType(MailDetailPage), findsNothing);
    expect(mail.openedDetailUids, isEmpty);

    // 手动返回关闭写信页后，延后的 openUid=42 自动打开。
    Navigator.of(tester.element(find.byType(MailComposePage))).pop();
    await tester.pumpAndSettle();
    expect(find.byType(MailDetailPage), findsOneWidget);
    expect(mail.openedDetailUids, [42]);
  });

  testWidgets('邮箱 _pendingOpenUid 严格限定 INBOX，切换到 Sent 绝不误开同 UID 邮件或标为已读', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 874);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final mail = _FakeMailService()
      ..inbox = [
        const MailEnvelope(
          target: MailTarget(folder: 'INBOX', uidValidity: 1, uid: 200),
          subject: '收件箱首屏邮件',
          from: [MailAddress(name: '教务处', address: 'jwc@buaa.edu.cn')],
          to: [],
          dateUnixSecs: 1763251200,
          seen: true,
          flagged: false,
          hasAttachments: false,
          sizeBytes: 1024,
        ),
      ]
      ..inboxNextBeforeUid = 200
      ..sent = [
        const MailEnvelope(
          target: MailTarget(folder: 'Sent', uidValidity: 2, uid: 99),
          subject: '已发送同 UID 邮件',
          from: [MailAddress(name: '我', address: '23000001@buaa.edu.cn')],
          to: [],
          dateUnixSecs: 1763251200,
          seen: false,
          flagged: false,
          hasAttachments: false,
          sizeBytes: 512,
        ),
      ];
    final mailAccess = MailAccess(
      service: mail,
      ensureRestored: mail.bindingStatus,
      bind: (_, _) => mail.bindingStatus(),
      unbind: () async {},
      addAlias: (_) => mail.bindingStatus(),
      removeAlias: (_) => mail.bindingStatus(),
      openExternalUrl: (_) async => true,
    );

    final fixture = ShellFixture(mailAccess: mailAccess);
    await tester.pumpWidget(
      MaterialApp(theme: UbaaTheme.light(), home: fixture.build()),
    );
    await tester.pumpAndSettle();

    final shell = tester.state<WidgetNavigationState>(
      find.byType(UbaaMainShell),
    );
    // 请求打开 INBOX 的 UID 99（不在首屏，但存在于更早页/Sent 文件夹）。
    await shell.openLaunch(
      const UtilityAppLaunch(utility: AppLaunchUtility.mail, openUid: '99'),
      (_) async => null,
      () => true,
    );
    await tester.pumpAndSettle();
    expect(find.byType(MailDetailPage), findsNothing);

    // 切换到「已发送」文件夹（其中有 UID 99）-> 绝不误开 Sent/99，也绝不调用 setSeen！
    await tester.tap(find.text('已发送'));
    await tester.pumpAndSettle();
    expect(find.byType(MailDetailPage), findsNothing);
    expect(mail.openedDetailTargets, isEmpty);
    expect(mail.setSeenTargets, isEmpty);
  });

  testWidgets('UtilityLaunchRequest 一次性消费：退出邮箱后再普通进入不会重放旧 openUid', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 874);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final mail = _FakeMailService()
      ..inbox = [
        const MailEnvelope(
          target: MailTarget(folder: 'INBOX', uidValidity: 1, uid: 42),
          subject: '一次性通知邮件',
          from: [MailAddress(name: '学生处', address: 'xsc@buaa.edu.cn')],
          to: [],
          dateUnixSecs: 1763254800,
          seen: true,
          flagged: false,
          hasAttachments: false,
          sizeBytes: 1024,
        ),
      ];
    final mailAccess = MailAccess(
      service: mail,
      ensureRestored: mail.bindingStatus,
      bind: (_, _) => mail.bindingStatus(),
      unbind: () async {},
      addAlias: (_) => mail.bindingStatus(),
      removeAlias: (_) => mail.bindingStatus(),
      openExternalUrl: (_) async => true,
    );

    final fixture = ShellFixture(mailAccess: mailAccess);
    await tester.pumpWidget(
      MaterialApp(theme: UbaaTheme.light(), home: fixture.build()),
    );
    await tester.pumpAndSettle();

    final shell = tester.state<WidgetNavigationState>(
      find.byType(UbaaMainShell),
    );
    // 1. 通过通知深链打开邮箱并直达 UID 42。
    await shell.openLaunch(
      const UtilityAppLaunch(utility: AppLaunchUtility.mail, openUid: '42'),
      (_) async => null,
      () => true,
    );
    await tester.pumpAndSettle();
    expect(find.byType(MailDetailPage), findsOneWidget);
    expect(mail.openedDetailUids, [42]);

    // 2. 依次退出详情页与邮箱页，返回首页。
    final nav = Navigator.of(tester.element(find.byType(MailDetailPage)));
    nav.pop();
    await tester.pumpAndSettle();
    nav.pop();
    await tester.pumpAndSettle();
    expect(find.byType(MailInboxPage), findsNothing);

    // 3. 普通方式重新打开校园邮箱 -> 绝不重放旧 openUid=42。
    await shell.openLaunch(
      const UtilityAppLaunch(utility: AppLaunchUtility.mail),
      (_) async => null,
      () => true,
    );
    await tester.pumpAndSettle();
    expect(find.byType(MailInboxPage), findsOneWidget);
    expect(find.byType(MailDetailPage), findsNothing);
    expect(mail.openedDetailUids, [42]);
  });

  testWidgets('目标感知 forceRefresh 刷新具体学期考试/杭州研讨室/图书馆我的预约槽位，且座位提醒直达我的预约', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 874);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final forcedKeys = <DynamicResourceKey>[];
    late final FakeBridgeSessionClient client;
    client = FakeBridgeSessionClient(accountId: 'acc-1')
      ..onFetchDynamicSlot = (key, forceRefresh, _) async {
        if (forceRefresh) forcedKeys.add(key);
        return client.defaultDynamicValue(key);
      };
    final store = ResourceStore(client: client, accountId: 'acc-1');
    addTearDown(store.dispose);

    // 预先写入新鲜缓存，确保非 forceRefresh 时会被复用；forceRefresh 必须击穿刷新具体键。
    store
        .dynamicSlot<ReadResult<ExamArrangement>>(
          const ExamArrangementKey('20252'),
        )
        .seed(
          const ReadResult(
            data: ExamArrangement(arranged: [], notArranged: []),
          ),
          updatedAt: DateTime.now(),
          stale: false,
        );
    store
        .dynamicSlot<ReadResult<CgyyOrdersPage>>(
          const CgyyOrdersKey(page: 0, size: 20, hangzhou: true),
        )
        .seed(
          const ReadResult(
            data: CgyyOrdersPage(
              complete: true,
              content: [],
              number: 0,
              size: 20,
              totalElements: 0,
              totalPages: 0,
            ),
          ),
          updatedAt: DateTime.now(),
          stale: false,
        );
    store
        .dynamicSlot<ReadResult<LibBookBookingsPage>>(
          const LibbookBookingsKey(page: 1, limit: 20),
        )
        .seed(
          const ReadResult(
            data: LibBookBookingsPage(
              complete: true,
              bookings: [],
              total: 0,
              page: 1,
              limit: 20,
            ),
          ),
          updatedAt: DateTime.now(),
          stale: false,
        );

    final fixture = ShellFixture(store: store);
    await tester.pumpWidget(
      MaterialApp(theme: UbaaTheme.light(), home: fixture.build()),
    );
    await tester.pumpAndSettle();

    final shell = tester.state<WidgetNavigationState>(
      find.byType(UbaaMainShell),
    );

    // 1. 指定学期考试 forceRefresh -> 刷新 ExamArrangementKey('20252')。
    await shell.openLaunch(
      const FeatureAppLaunch(
        navigation: OpenFeatureRootTarget(
          feature: FeatureId.exam,
          term: '20252',
        ),
        forceRefresh: true,
      ),
      (_) async => null,
      () => true,
    );
    await tester.pumpAndSettle();
    expect(forcedKeys, contains(const ExamArrangementKey('20252')));

    // 2. 杭州研讨室订单 forceRefresh -> 刷新 CgyyOrdersKey(hangzhou: true)。
    await shell.openLaunch(
      const FeatureAppLaunch(
        navigation: OpenCgyyOrdersTarget(feature: FeatureId.hangzhouCgyy),
        forceRefresh: true,
      ),
      (_) async => null,
      () => true,
    );
    await tester.pumpAndSettle();
    expect(
      forcedKeys,
      contains(const CgyyOrdersKey(page: 0, size: 20, hangzhou: true)),
    );

    // 3. 图书馆座位提醒直达「我的预约」页签并强制刷新 LibbookBookingsKey。
    await shell.openLaunch(
      const FeatureAppLaunch(
        navigation: OpenLibbookBookingsTarget(),
        forceRefresh: true,
      ),
      (_) async => null,
      () => true,
    );
    await tester.pumpAndSettle();
    expect(find.byType(LibbookBookingsView), findsOneWidget);
    expect(forcedKeys, contains(const LibbookBookingsKey(page: 1, limit: 20)));
  });
}
