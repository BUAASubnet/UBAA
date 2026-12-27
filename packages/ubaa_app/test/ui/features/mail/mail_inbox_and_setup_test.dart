import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/host.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_app/ui.dart';

class _FakeWebViewController implements PlatformWebViewController {
  _FakeWebViewController({
    required this.initialUrl,
    this.onPageStarted,
    this.onPageFinished,
    this.onUrlChanged,
    this.onProgress,
    this.onWebResourceError,
    required this.onRunJs,
  }) : _url = initialUrl.toString();

  final Uri initialUrl;
  final ValueChanged<String>? onPageStarted;
  final ValueChanged<String>? onPageFinished;
  final ValueChanged<String>? onUrlChanged;
  final ValueChanged<int>? onProgress;
  final ValueChanged<String>? onWebResourceError;
  final Future<Object?> Function(String js, bool returningResult) onRunJs;

  String _url;
  int clearCacheCalls = 0;
  int clearLocalStorageCalls = 0;
  int disposeCalls = 0;
  final List<String> executedJs = [];

  void simulateNavigation(String nextUrl) {
    _url = nextUrl;
    onUrlChanged?.call(nextUrl);
    onPageFinished?.call(nextUrl);
  }

  @override
  Widget buildView({Key? key}) => SizedBox(key: key, child: const Text('WV'));

  @override
  Future<void> loadRequest(Uri uri) async {
    _url = uri.toString();
  }

  @override
  Future<String?> currentUrl() async => _url;

  @override
  Future<void> runJavaScript(String javaScript) async {
    executedJs.add(javaScript);
    await onRunJs(javaScript, false);
  }

  @override
  Future<Object?> runJavaScriptReturningResult(String javaScript) =>
      onRunJs(javaScript, true);

  @override
  Future<void> clearCache() async => clearCacheCalls++;

  @override
  Future<void> clearLocalStorage() async => clearLocalStorageCalls++;

  @override
  Future<void> dispose() async => disposeCalls++;
}

class _FakeWebViewCapability implements PlatformWebViewCapability {
  _FakeWebViewCapability({this.available = true, this.onRunJs});

  final bool available;
  final Future<Object?> Function(String js, bool returningResult)? onRunJs;
  _FakeWebViewController? lastController;
  int clearAllDataCalls = 0;

  @override
  bool get isAvailable => available;

  @override
  PlatformWebViewController createController({
    required Uri initialUrl,
    ValueChanged<String>? onPageStarted,
    ValueChanged<String>? onPageFinished,
    ValueChanged<String>? onUrlChanged,
    ValueChanged<int>? onProgress,
    ValueChanged<String>? onWebResourceError,
  }) {
    final controller = _FakeWebViewController(
      initialUrl: initialUrl,
      onPageStarted: onPageStarted,
      onPageFinished: onPageFinished,
      onUrlChanged: onUrlChanged,
      onProgress: onProgress,
      onWebResourceError: onWebResourceError,
      onRunJs: onRunJs ?? (_, _) async => null,
    );
    lastController = controller;
    return controller;
  }

  @override
  Future<void> clearAllData() async {
    clearAllDataCalls++;
  }
}

class _InboxMailService implements MailService {
  _InboxMailService({this.cachedSnapshot, required this.liveSnapshots});

  final ReadResult<MailInboxSnapshot>? cachedSnapshot;
  final Map<String, MailInboxSnapshot> liveSnapshots;
  final List<MailFolder> folders = const [
    MailFolder(
      name: 'INBOX',
      displayName: 'INBOX',
      kind: MailFolderKind.inbox,
      unreadCount: 1,
      totalCount: 2,
    ),
    MailFolder(
      name: 'Trash',
      displayName: 'Trash',
      kind: MailFolderKind.trash,
      unreadCount: 0,
      totalCount: 1,
    ),
  ];
  final List<MailQuery> fetchedQueries = [];
  MailTrashStatus trashStatus = MailTrashStatus.moved;
  Object? fetchListError;
  Future<ReadResult<MailInboxSnapshot>> Function(MailQuery query)?
  onFetchListOverride;
  MailBindingStatus status = const MailBindingStatus(
    bound: true,
    email: 'student@buaa.edu.cn',
    bindingEpoch: 1,
  );

  @override
  Future<MailBindingStatus> bindingStatus() async => status;

  @override
  Future<MailBindingStatus> clearCredential() async =>
      status = const MailBindingStatus(bound: false, bindingEpoch: 2);

  @override
  Future<MailBindingStatus> setCredential({
    required String email,
    required String password,
  }) async => status = MailBindingStatus(
    bound: true,
    email: email,
    bindingEpoch: status.bindingEpoch + 1,
  );

  @override
  Future<MailBindingStatus> verifyAndBind({
    required String email,
    required String password,
  }) async => setCredential(email: email, password: password);

  @override
  Future<ReadResult<List<MailFolder>>?> cachedFolders(int bindingEpoch) async =>
      ReadResult(data: folders);

  @override
  Future<ReadResult<List<MailFolder>>> fetchFolders(int bindingEpoch) async =>
      ReadResult(data: folders);

  @override
  Future<ReadResult<MailInboxSnapshot>?> cachedList(
    int bindingEpoch,
    MailQuery query,
  ) async => cachedSnapshot;

  @override
  Future<ReadResult<MailInboxSnapshot>> fetchList(
    int bindingEpoch,
    MailQuery query,
  ) async {
    fetchedQueries.add(query);
    if (onFetchListOverride case final override?) {
      return override(query);
    }
    if (fetchListError != null) throw fetchListError!;
    final key =
        '${query.folder}:${query.beforeUid ?? 'head'}:${query.keyword ?? ''}';
    final snap =
        liveSnapshots[key] ??
        liveSnapshots[query.folder] ??
        MailInboxSnapshot(
          folder: query.folder,
          uidValidity: 100,
          totalCount: 0,
          unreadCount: 0,
          items: const [],
        );
    return ReadResult(data: snap);
  }

  @override
  Future<MailDetail> detail({
    required int bindingEpoch,
    required MailTarget target,
    bool allowLarge = false,
  }) async => throw UnimplementedError();

  @override
  Future<MailReplyTemplate> replyTemplate({
    required int bindingEpoch,
    required MailTarget target,
    bool replyAll = false,
  }) async => throw UnimplementedError();

  @override
  Future<void> downloadAttachment({
    required int bindingEpoch,
    required MailTarget target,
    required int index,
    required String path,
  }) async {}

  @override
  Future<void> setSeen({
    required int bindingEpoch,
    required MailTarget target,
    required bool value,
  }) async {}

  @override
  Future<void> setFlagged({
    required int bindingEpoch,
    required MailTarget target,
    required bool value,
  }) async {}

  @override
  Future<MailTrashOutcome> moveToTrash({
    required int bindingEpoch,
    required MailTarget target,
  }) async => MailTrashOutcome(status: trashStatus);

  @override
  Future<MailSendOutcome> send({
    required int bindingEpoch,
    required MailComposeRequest request,
  }) async => const MailSendOutcome(
    status: MailSendStatus.sent,
    messageId: 'fixture-id',
  );

  @override
  Future<MailDraftSaved> saveDraft({
    required int bindingEpoch,
    required MailComposeRequest request,
  }) async => const MailDraftSaved(folder: 'Drafts');
}

void main() {
  test('Coremail RPC 信封解析：校验 S_OK、拒绝状态码误当密码、校验 !altpwd 明确数量', () {
    expect(
      extractCoremailGeneratedPassword({
        'code': 'S_OK',
        'var': {'pwd': 'secret-app-pwd'},
      }),
      'secret-app-pwd',
    );
    expect(
      extractCoremailGeneratedPassword({'code': 'S_OK', 'var': 'direct-pwd'}),
      'direct-pwd',
    );
    expect(extractCoremailGeneratedPassword({'code': 'S_OK'}), isNull);
    expect(
      extractCoremailGeneratedPassword({
        'code': 'S_OK',
        'var': {'pwd': 'S_OK'},
      }),
      isNull,
    );
    expect(
      extractCoremailGeneratedPassword({
        'code': 'S_OK',
        'var': {'pwd': 'FA_LIMIT'},
      }),
      isNull,
    );
    expect(extractCoremailGeneratedPassword({'code': 'FA_ERROR'}), isNull);
    expect(
      extractCoremailGeneratedPassword({
        'code': 'FA_ERROR',
        'var': {'pwd': 'secret-app-pwd'},
      }),
      isNull,
    );

    expect(
      extractCoremailPasswordCount({
        'code': 'S_OK',
        'var': [
          {'id': 1},
          {'id': 2},
        ],
      }),
      2,
    );
    expect(
      extractCoremailPasswordCount({'code': 'FA_ERROR', 'var': const []}),
      isNull,
    );
    expect(
      extractCoremailPasswordCount({
        'var': [
          {'id': 1},
        ],
      }),
      isNull,
    );
    expect(
      extractCoremailPasswordCount({
        'code': 'S_OK',
        'var': {'unexpected': true},
      }),
      isNull,
    );
  });

  test('UiErrorMapper 为 mail_authentication_failed 映射精准提示文案', () {
    final diagnostic = ErrorDiagnostic.parse(
      '{"source":"crates/ubaa_core/src/facade/mail.rs:120","stage":"mail","reason":"mail_authentication_failed"}',
    );
    final error = const UiErrorMapper().fromCore(
      CoreErrorPayload(
        code: UbaaErrorCode.businessRejected,
        diagnostic: diagnostic,
      ),
    );
    expect(error.code, UbaaErrorCode.businessRejected);
    expect(error.diagnostic?.reason, 'mail_authentication_failed');
    expect(error.message, '邮箱专用密码无效或已失效，请确认输入的是客户端专用密码并重新绑定');
  });

  test('defaultMailAddressForUser 优先 @buaa.edu.cn 邮箱，否则拼接学号', () {
    expect(
      defaultMailAddressForUser(
        const UserSummary(
          username: '20260001',
          schoolId: '20260001',
          email: 'alice@buaa.edu.cn',
        ),
      ),
      'alice@buaa.edu.cn',
    );
    expect(
      defaultMailAddressForUser(
        const UserSummary(
          username: '20260001',
          schoolId: '20260001',
          email: 'alice@gmail.com',
        ),
      ),
      '20260001@buaa.edu.cn',
    );
  });

  testWidgets('MailSetupPage 在无 WebView 平台展示 3 步浏览器引导并支持手动绑定', (tester) async {
    final service = _InboxMailService(liveSnapshots: const {});
    final opened = <Uri>[];
    MailBindingStatus? bound;
    final access = MailAccess(
      service: service,
      ensureRestored: () async =>
          const MailBindingStatus(bound: false, bindingEpoch: 0),
      bind: (email, password) =>
          service.verifyAndBind(email: email, password: password),
      unbind: () async {},
      openExternalUrl: (uri) async {
        opened.add(uri);
        return true;
      },
      defaultEmail: '20260001@buaa.edu.cn',
    );

    await tester.pumpWidget(
      UbaaHostMediaScope(
        media: const UbaaHostMedia(webView: UnavailableWebViewCapability()),
        child: MaterialApp(
          theme: UbaaTheme.light(),
          home: Scaffold(
            body: MailSetupPage(
              access: access,
              onBound: (status) => bound = status,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('最多同时保留 6 个专用密码'), findsOneWidget);
    expect(find.byKey(const ValueKey('mail-setup-webview-btn')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('mail-setup-open-browser')));
    expect(opened, [Uri.parse('https://mail.buaa.edu.cn/')]);

    await tester.enterText(
      find.byKey(const ValueKey('mail-setup-password')),
      'fixture-app-pwd',
    );
    await tester.tap(find.byKey(const ValueKey('mail-setup-submit')));
    await tester.pumpAndSettle();

    expect(bound?.bound, isTrue);
    expect(bound?.email, '20260001@buaa.edu.cn');
  });

  testWidgets(
    'MailWebViewAuthPage !altpwd 结构不明或满 6 个密码时阻断 addAppPwd；发起 addAppPwd 异常后禁止重试且必清 WebView',
    (tester) async {
      int? listCount;
      var addCalls = 0;
      String? lastSlot;
      String? lastFunc;

      final capability = _FakeWebViewCapability(
        available: true,
        onRunJs: (js, returning) async {
          if (!returning) {
            expect(js, isNot(contains('ret !== undefined')));
            final slotMatch = RegExp(
              r'window\.(__ubaaMailCall_\d+)\s*=',
            ).firstMatch(js);
            if (slotMatch != null) {
              lastSlot = slotMatch.group(1);
              if (js.contains('"!altpwd"')) {
                lastFunc = '!altpwd';
              } else if (js.contains('"user:addAppPwd"')) {
                lastFunc = 'user:addAppPwd';
                addCalls++;
              }
            }
            return null;
          }
          if (lastSlot != null && js.contains(lastSlot!)) {
            if (lastFunc == '!altpwd') {
              return jsonEncode({
                'done': true,
                'result': listCount == null
                    ? {
                        'code': 'S_OK',
                        'var': {'unexpected': true},
                      }
                    : {
                        'code': 'S_OK',
                        'var': List.generate(listCount, (i) => {'id': i}),
                      },
              });
            }
            if (lastFunc == 'user:addAppPwd') {
              // 模拟回传异常/空密码
              return jsonEncode({'done': true, 'error': 'timeout'});
            }
          }
          return 'null';
        },
      );

      final service = _InboxMailService(liveSnapshots: const {});
      final access = MailAccess(
        service: service,
        ensureRestored: () async =>
            const MailBindingStatus(bound: false, bindingEpoch: 0),
        bind: (email, password) =>
            service.verifyAndBind(email: email, password: password),
        unbind: () async {},
        openExternalUrl: (_) async => true,
        defaultEmail: '20260001@buaa.edu.cn',
      );

      await tester.pumpWidget(
        UbaaHostMediaScope(
          media: UbaaHostMedia(webView: capability),
          child: MaterialApp(
            theme: UbaaTheme.light(),
            home: MailWebViewAuthPage(
              access: access,
              initialEmail: '20260001@buaa.edu.cn',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 进入 /coremail/XT/index.jsp 后自动跳 #setting.security.altpwd 并展示一键生成条
      capability.lastController!.simulateNavigation(
        'https://mail.buaa.edu.cn/coremail/XT/index.jsp?sid=abc',
      );
      await tester.pumpAndSettle();
      expect(
        capability.lastController!.executedJs.any(
          (code) => code.contains('#setting.security.altpwd'),
        ),
        isTrue,
      );
      expect(
        find.byKey(const ValueKey('mail-webview-generate')),
        findsOneWidget,
      );

      // !altpwd 结构不明（existingCount == null）：阻断 addAppPwd
      await tester.tap(find.byKey(const ValueKey('mail-webview-generate')));
      await tester.pumpAndSettle();
      expect(addCalls, 0);
      expect(find.textContaining('无法确认当前已有客户端专用密码数量'), findsOneWidget);

      // 已有 6 个专用密码：阻断 addAppPwd
      listCount = 6;
      await tester.tap(find.byKey(const ValueKey('mail-webview-generate')));
      await tester.pumpAndSettle();
      expect(addCalls, 0);
      expect(find.textContaining('已达北航邮箱 6 个上限'), findsOneWidget);

      // 释放到 5 个后触发 addAppPwd 返回异常 -> 禁止再调用 addAppPwd，转为只读核对
      listCount = 5;
      await tester.tap(find.byKey(const ValueKey('mail-webview-generate')));
      await tester.pumpAndSettle();
      expect(addCalls, 1);
      expect(find.byKey(const ValueKey('mail-webview-generate')), findsNothing);
      expect(
        find.byKey(const ValueKey('mail-webview-recheck')),
        findsOneWidget,
      );
      expect(find.textContaining('请勿重复生成'), findsOneWidget);

      // 页面销毁时必清理 WebView 数据
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(capability.clearAllDataCalls, greaterThanOrEqualTo(1));
    },
  );

  testWidgets('MailInboxPage 展示离线快照、加载更多与回收站内隐藏移回收站、认证失效提示重绑', (tester) async {
    final env1 = const MailEnvelope(
      target: MailTarget(folder: 'INBOX', uidValidity: 100, uid: 20),
      subject: '第一封通知',
      from: [MailAddress(name: '学院', address: 'cs@buaa.edu.cn')],
      to: [MailAddress(address: 'student@buaa.edu.cn')],
      dateUnixSecs: 1735260000,
      seen: false,
      flagged: false,
      hasAttachments: true,
      sizeBytes: 1024,
    );
    final env2 = const MailEnvelope(
      target: MailTarget(folder: 'INBOX', uidValidity: 100, uid: 10),
      subject: '更早一封邮件',
      from: [MailAddress(name: '图书馆', address: 'lib@buaa.edu.cn')],
      to: [MailAddress(address: 'student@buaa.edu.cn')],
      dateUnixSecs: 1735160000,
      seen: true,
      flagged: true,
      hasAttachments: false,
      sizeBytes: 512,
    );

    final service = _InboxMailService(
      cachedSnapshot: ReadResult(
        data: MailInboxSnapshot(
          folder: 'INBOX',
          uidValidity: 100,
          totalCount: 2,
          unreadCount: 1,
          items: [env1],
          nextBeforeUid: 20,
        ),
        evidence: DataEvidence(
          accountId: 'acc',
          origin: DataOrigin.persisted,
          complete: true,
          fetchedAt: DateTime(2026, 12, 27, 10, 0),
          savedForOffline: true,
        ),
      ),
      liveSnapshots: {
        'INBOX:head:': MailInboxSnapshot(
          folder: 'INBOX',
          uidValidity: 100,
          totalCount: 2,
          unreadCount: 1,
          items: [env1],
          nextBeforeUid: 20,
        ),
        'INBOX:20:': MailInboxSnapshot(
          folder: 'INBOX',
          uidValidity: 100,
          totalCount: 2,
          unreadCount: 1,
          items: [env2],
          nextBeforeUid: null,
        ),
      },
    );

    var clearedStoredCredentials = 0;
    final access = MailAccess(
      service: service,
      ensureRestored: () async => service.status,
      bind: (email, password) =>
          service.verifyAndBind(email: email, password: password),
      unbind: () async {},
      clearStoredCredential: () async => clearedStoredCredentials++,
      openExternalUrl: (_) async => true,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: MailInboxPage(
          access: access,
          binding: service.status,
          onRebind: () {},
          onUnbind: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('第一封通知'), findsOneWidget);
    expect(find.textContaining('客户端收取天数'), findsOneWidget);

    // 点击加载更多使用 nextBeforeUid=20
    await tester.tap(find.byKey(const ValueKey('mail-load-more')));
    await tester.pumpAndSettle();
    expect(find.text('更早一封邮件'), findsOneWidget);

    // 模拟真实邮箱认证失效（BusinessRejected + mail_authentication_failed）
    // -> 必须清理本机失效凭据并展示重绑横幅（不触发学校 SSO 重登）
    service.status = const MailBindingStatus(bound: false, bindingEpoch: 2);
    service.fetchListError = const UiErrorMapper().fromCore(
      CoreErrorPayload(
        code: UbaaErrorCode.businessRejected,
        diagnostic: ErrorDiagnostic.parse(
          '{"source":"crates/ubaa_core/src/facade/mail.rs:120","stage":"mail","reason":"mail_authentication_failed"}',
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('mail-refresh')));
    await tester.pumpAndSettle();
    expect(clearedStoredCredentials, 1);
    expect(find.byKey(const ValueKey('mail-rebind-banner')), findsOneWidget);
    expect(find.textContaining('不会影响学校账号登录'), findsOneWidget);
  });

  testWidgets('MailFeatureView 解绑时安全存储删除失败不假装成功且明确报错', (tester) async {
    final service = _InboxMailService(liveSnapshots: const {});
    final access = MailAccess(
      service: service,
      ensureRestored: () async => service.status,
      bind: (email, password) =>
          service.verifyAndBind(email: email, password: password),
      unbind: () async {
        throw const UiError(
          code: UbaaErrorCode.internalError,
          title: '解绑校园邮箱失败',
          message: '无法从本机安全存储清除邮箱专用密码，请稍后重试',
        );
      },
      openExternalUrl: (_) async => true,
    );

    await tester.pumpWidget(
      UbaaHostMediaScope(
        media: const UbaaHostMedia(webView: UnavailableWebViewCapability()),
        child: MaterialApp(
          theme: UbaaTheme.light(),
          home: Scaffold(body: MailFeatureView(access: access)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(MailInboxPage), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('mail-account-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('解绑校园邮箱'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认解绑'));
    await tester.pumpAndSettle();

    // 不得切回引导页或显示「已解绑校园邮箱」，必须留在收件箱并展示错误提示
    expect(find.byType(MailInboxPage), findsOneWidget);
    expect(find.byType(MailSetupPage), findsNothing);
    expect(find.text('已解绑校园邮箱'), findsNothing);
    expect(find.textContaining('无法从本机安全存储清除邮箱专用密码'), findsOneWidget);
  });

  testWidgets('MailInboxPage 在加载更多途中刷新时复位 _loadingMore 不永久卡死', (tester) async {
    final env1 = const MailEnvelope(
      target: MailTarget(folder: 'INBOX', uidValidity: 100, uid: 20),
      subject: '第一页邮件',
      from: [MailAddress(name: '学院', address: 'cs@buaa.edu.cn')],
      to: [MailAddress(address: 'student@buaa.edu.cn')],
      dateUnixSecs: 1735260000,
      seen: true,
      flagged: false,
      hasAttachments: false,
      sizeBytes: 512,
    );
    final env2 = const MailEnvelope(
      target: MailTarget(folder: 'INBOX', uidValidity: 100, uid: 10),
      subject: '第二页邮件',
      from: [MailAddress(name: '教务处', address: 'jwc@buaa.edu.cn')],
      to: [MailAddress(address: 'student@buaa.edu.cn')],
      dateUnixSecs: 1735160000,
      seen: true,
      flagged: false,
      hasAttachments: false,
      sizeBytes: 512,
    );

    final pendingPage = Completer<ReadResult<MailInboxSnapshot>>();
    var loadMoreCalls = 0;
    final service = _InboxMailService(liveSnapshots: const {});
    service.onFetchListOverride = (query) async {
      if (query.beforeUid != null) {
        loadMoreCalls++;
        if (loadMoreCalls == 1) {
          return pendingPage.future;
        }
        return ReadResult(
          data: MailInboxSnapshot(
            folder: 'INBOX',
            uidValidity: 100,
            totalCount: 2,
            unreadCount: 0,
            items: [env2],
            nextBeforeUid: null,
          ),
        );
      }
      return ReadResult(
        data: MailInboxSnapshot(
          folder: 'INBOX',
          uidValidity: 100,
          totalCount: 2,
          unreadCount: 0,
          items: [env1],
          nextBeforeUid: 20,
        ),
      );
    };

    final access = MailAccess(
      service: service,
      ensureRestored: () async => service.status,
      bind: (email, password) =>
          service.verifyAndBind(email: email, password: password),
      unbind: () async {},
      openExternalUrl: (_) async => true,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: MailInboxPage(
          access: access,
          binding: service.status,
          onRebind: () {},
          onUnbind: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 触发第一次加载更多（挂起）
    await tester.tap(find.byKey(const ValueKey('mail-load-more')));
    await tester.pump();
    expect(find.text('加载中…'), findsOneWidget);

    // 挂起期间触发刷新（开启新 _revision），必须同步复位 _loadingMore
    await tester.tap(find.byKey(const ValueKey('mail-refresh')));
    await tester.pumpAndSettle();

    // 迟到的旧分页请求结束也不得影响新 revision
    pendingPage.complete(
      ReadResult(
        data: MailInboxSnapshot(
          folder: 'INBOX',
          uidValidity: 100,
          totalCount: 2,
          unreadCount: 0,
          items: [env2],
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 按钮必须已恢复可点击，且可成功加载下一页
    expect(find.text('加载更多邮件'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('mail-load-more')));
    await tester.pumpAndSettle();
    expect(loadMoreCalls, 2);
    expect(find.text('第二页邮件'), findsOneWidget);
  });
}
