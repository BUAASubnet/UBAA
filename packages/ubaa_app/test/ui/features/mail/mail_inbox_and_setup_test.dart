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
    this.userAgent,
    this.onPageStarted,
    this.onPageFinished,
    this.onUrlChanged,
    this.onProgress,
    this.onWebResourceError,
    required this.onRunJs,
  }) : _url = initialUrl.toString();

  final Uri initialUrl;
  final String? userAgent;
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
    String? userAgent,
    ValueChanged<String>? onPageStarted,
    ValueChanged<String>? onPageFinished,
    ValueChanged<String>? onUrlChanged,
    ValueChanged<int>? onProgress,
    ValueChanged<String>? onWebResourceError,
  }) {
    final controller = _FakeWebViewController(
      initialUrl: initialUrl,
      userAgent: userAgent,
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
    aliases: [],
    bound: true,
    email: 'student@buaa.edu.cn',
    bindingEpoch: 1,
  );
  Object? addAliasError;
  final List<String> addedAliases = [];
  final List<String> removedAliases = [];

  @override
  Future<MailBindingStatus> bindingStatus() async => status;

  @override
  Future<MailBindingStatus> clearCredential() async => status =
      const MailBindingStatus(aliases: [], bound: false, bindingEpoch: 2);

  @override
  Future<MailBindingStatus> setCredential({
    required String email,
    required String password,
    List<String> aliases = const [],
  }) async => status = MailBindingStatus(
    aliases: List<String>.of(aliases),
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
  Future<MailBindingStatus> addAlias({
    required int bindingEpoch,
    required String alias,
  }) async {
    if (addAliasError != null) throw addAliasError!;
    addedAliases.add(alias);
    final next = <String>[
      ...status.aliases,
      if (!status.aliases.any(
        (item) => item.toLowerCase() == alias.toLowerCase(),
      ))
        alias,
    ];
    return status = MailBindingStatus(
      aliases: next,
      bound: status.bound,
      email: status.email,
      bindingEpoch: status.bindingEpoch,
    );
  }

  @override
  Future<MailBindingStatus> removeAlias({
    required int bindingEpoch,
    required String alias,
  }) async {
    removedAliases.add(alias);
    final next = status.aliases
        .where((item) => item.toLowerCase() != alias.toLowerCase())
        .toList(growable: false);
    return status = MailBindingStatus(
      aliases: next,
      bound: status.bound,
      email: status.email,
      bindingEpoch: status.bindingEpoch,
    );
  }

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
  test('Coremail RPC 解析：支持官方裸数组/裸对象与信封格式、拒绝状态码误当密码、自动防重名 UBAA-2', () {
    // 官方解包后的裸对象与带信封格式
    expect(
      extractCoremailGeneratedPassword({'pwd': 'unwrapped-app-pwd'}),
      'unwrapped-app-pwd',
    );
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
    expect(extractCoremailGeneratedPassword({'pwd': 'FA_LIMIT'}), isNull);
    expect(extractCoremailGeneratedPassword({'code': 'FA_ERROR'}), isNull);
    expect(
      extractCoremailGeneratedPassword({
        'code': 'FA_ERROR',
        'var': {'pwd': 'secret-app-pwd'},
      }),
      isNull,
    );
    expect(
      extractCoremailGeneratedPassword({'ok': false, 'pwd': 'secret-app-pwd'}),
      isNull,
    );

    // 官方解包后的裸数组与信封计数
    expect(extractCoremailPasswordCount(const []), 0);
    expect(
      extractCoremailPasswordCount(const [
        {'name': 'UBAA'},
        {'name': 'Mail'},
      ]),
      2,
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
      extractCoremailPasswordCount({'ok': false, 'items': const []}),
      isNull,
    );
    expect(
      extractCoremailPasswordCount({'success': false, 'list': const []}),
      isNull,
    );
    expect(extractCoremailPasswordCount({'unexpected': true}), isNull);
    expect(
      extractCoremailPasswordCount({
        'code': 'S_OK',
        'var': {'unexpected': true},
      }),
      isNull,
    );

    // 自动防重名：UBAA -> UBAA-2 -> UBAA-3
    expect(pickNextUbaaAppPasswordName(const []), 'UBAA');
    expect(
      pickNextUbaaAppPasswordName(const [
        {'name': 'ubaa'},
      ]),
      'UBAA-2',
    );
    expect(
      pickNextUbaaAppPasswordName(const [
        {'name': 'UBAA'},
        {'name': 'UBAA-2'},
      ]),
      'UBAA-3',
    );
    expect(
      pickNextUbaaAppPasswordName(const [
        {'name': 'UBAA'},
        {'name': 'UBAA-3'},
      ]),
      'UBAA-2',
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

  test('defaultMailAddressForUser 不读取 UC 个人邮箱，直接按学号（回退用户名）生成北航邮箱', () {
    expect(
      defaultMailAddressForUser(
        const UserSummary(
          username: '20260001',
          schoolId: '20260001',
          email: 'alice@buaa.edu.cn',
        ),
      ),
      '20260001@buaa.edu.cn',
    );
    expect(
      defaultMailAddressForUser(
        const UserSummary(
          username: '20260001',
          schoolId: 'SY2600001',
          email: 'alice@gmail.com',
        ),
      ),
      'SY2600001@buaa.edu.cn',
    );
    expect(
      defaultMailAddressForUser(
        const UserSummary(
          username: '20260002',
          schoolId: '',
          email: 'personal@qq.com',
        ),
      ),
      '20260002@buaa.edu.cn',
    );
  });

  test('normalizeBuaaMailAddress 自动补全、规范化域名并拒绝非法输入', () {
    expect(normalizeBuaaMailAddress(' 20260001 '), '20260001@buaa.edu.cn');
    expect(normalizeBuaaMailAddress('alice.wang'), 'alice.wang@buaa.edu.cn');
    expect(normalizeBuaaMailAddress('Alice@BUAA.EDU.CN'), 'Alice@buaa.edu.cn');
    expect(normalizeBuaaMailAddress(''), isNull);
    expect(normalizeBuaaMailAddress('   '), isNull);
    expect(normalizeBuaaMailAddress('@buaa.edu.cn'), isNull);
    expect(normalizeBuaaMailAddress('a@b@buaa.edu.cn'), isNull);
    expect(normalizeBuaaMailAddress('alice@gmail.com'), isNull);
    expect(normalizeBuaaMailAddress('alice bob'), isNull);
    expect(normalizeBuaaMailAddress('alice\n@buaa.edu.cn'), isNull);
  });

  testWidgets('MailSetupPage 在无 WebView 平台展示 3 步浏览器引导并支持省略域名直接绑定', (
    tester,
  ) async {
    final service = _InboxMailService(liveSnapshots: const {});
    final opened = <Uri>[];
    MailBindingStatus? bound;
    final access = MailAccess(
      service: service,
      ensureRestored: () async =>
          const MailBindingStatus(aliases: [], bound: false, bindingEpoch: 0),
      bind: (email, password) =>
          service.verifyAndBind(email: email, password: password),
      unbind: () async {},
      addAlias: (alias) => service.addAlias(bindingEpoch: 1, alias: alias),
      removeAlias: (alias) =>
          service.removeAlias(bindingEpoch: 1, alias: alias),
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

    // 直接输入不含域名的学号/别名，提交时自动规范化补全 @buaa.edu.cn
    final emailField = find.byKey(const ValueKey('mail-setup-email'));
    await tester.ensureVisible(emailField);
    await tester.enterText(emailField, 'alice_alias');
    final pwdField = find.byKey(const ValueKey('mail-setup-password'));
    await tester.ensureVisible(pwdField);
    await tester.enterText(pwdField, 'fixture-app-pwd');
    final submitBtn = find.byKey(const ValueKey('mail-setup-submit'));
    await tester.ensureVisible(submitBtn);
    await tester.tap(submitBtn);
    await tester.pumpAndSettle();

    expect(bound?.bound, isTrue);
    expect(bound?.email, 'alice_alias@buaa.edu.cn');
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
            const MailBindingStatus(aliases: [], bound: false, bindingEpoch: 0),
        bind: (email, password) =>
            service.verifyAndBind(email: email, password: password),
        unbind: () async {},
        addAlias: (alias) => service.addAlias(bindingEpoch: 1, alias: alias),
        removeAlias: (alias) =>
            service.removeAlias(bindingEpoch: 1, alias: alias),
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

  testWidgets(
    'MailWebViewAuthPage 传桌面 UA、登录页仅预填 #uid 不碰密码、按官方 wmCall 签名防重名并静默保存别名',
    (tester) async {
      String? lastSlot;
      String? lastFunc;
      String? capturedAddJs;
      MailBindingStatus? poppedStatus;

      final capability = _FakeWebViewCapability(
        available: true,
        onRunJs: (js, returning) async {
          if (!returning) {
            // 严禁把回调作为第 2 参数传给 X.wmCall
            expect(js, isNot(contains(', finish)')));
            final slotMatch = RegExp(
              r'window\.(__ubaaMailCall_\d+)\s*=',
            ).firstMatch(js);
            if (slotMatch != null) {
              lastSlot = slotMatch.group(1);
              if (js.contains('"!altpwd"')) {
                expect(js, contains('window.X.wmCall("!altpwd")'));
                lastFunc = '!altpwd';
              } else if (js.contains('"user:addAppPwd"')) {
                expect(
                  js,
                  contains('window.X.wmCall("user:addAppPwd", params)'),
                );
                lastFunc = 'user:addAppPwd';
                capturedAddJs = js;
              }
            }
            return null;
          }
          if (lastSlot != null && js.contains(lastSlot!)) {
            if (lastFunc == '!altpwd') {
              // 模拟北航官方解包后的裸数组，且已存在 UBAA
              return jsonEncode({
                'done': true,
                'result': [
                  {'name': 'UBAA'},
                ],
                'email': '20260001@buaa.edu.cn',
                'aliases': ['alice@buaa.edu.cn'],
              });
            }
            if (lastFunc == 'user:addAppPwd') {
              // 模拟北航官方解包后的裸对象 { pwd }
              return jsonEncode({
                'done': true,
                'result': {'pwd': 'gen-app-pwd-2'},
                'email': '20260001@buaa.edu.cn',
                'aliases': ['alice@buaa.edu.cn', 'broken@buaa.edu.cn'],
              });
            }
          }
          return 'null';
        },
      );

      final service = _InboxMailService(liveSnapshots: const {});
      final access = MailAccess(
        service: service,
        ensureRestored: () async =>
            const MailBindingStatus(aliases: [], bound: false, bindingEpoch: 0),
        bind: (email, password) =>
            service.verifyAndBind(email: email, password: password),
        unbind: () async {},
        addAlias: (alias) async {
          if (alias == 'broken@buaa.edu.cn') {
            throw StateError('simulated single alias failure');
          }
          return service.addAlias(
            bindingEpoch: service.status.bindingEpoch,
            alias: alias,
          );
        },
        removeAlias: (alias) => service.removeAlias(
          bindingEpoch: service.status.bindingEpoch,
          alias: alias,
        ),
        openExternalUrl: (_) async => true,
        defaultEmail: '20260001@buaa.edu.cn',
      );

      await tester.pumpWidget(
        UbaaHostMediaScope(
          media: UbaaHostMedia(webView: capability),
          child: MaterialApp(
            theme: UbaaTheme.light(),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () async {
                    poppedStatus = await Navigator.of(context)
                        .push<MailBindingStatus>(
                          MaterialPageRoute(
                            builder: (_) => MailWebViewAuthPage(
                              access: access,
                              initialEmail: '20260001@buaa.edu.cn',
                            ),
                          ),
                        );
                  },
                  child: const Text('打开网页引导'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开网页引导'));
      await tester.pumpAndSettle();

      // 1. 传入桌面浏览器 UA
      final controller = capability.lastController!;
      expect(controller.userAgent, mailDesktopUserAgent);

      // 2. 登录页加载完成自动预填 #uid，且不触碰密码框/勾选框/登录按钮，且只预填一次
      controller.simulateNavigation('https://mail.buaa.edu.cn/');
      await tester.pumpAndSettle();
      final prefillScripts = controller.executedJs
          .where((s) => s.contains("querySelector('#uid')"))
          .toList();
      expect(prefillScripts, hasLength(1));
      final prefill = prefillScripts.single;
      expect(
        prefill,
        contains("window.location.origin !== 'https://mail.buaa.edu.cn'"),
      );
      expect(prefill, contains('input[name="uid"]'));
      expect(prefill, contains("input.value.trim() !== ''"));
      expect(prefill, contains('"20260001"'));
      expect(prefill, contains("new Event('input'"));
      expect(prefill, contains("new Event('change'"));
      expect(prefill, contains('MutationObserver'));
      expect(prefill, contains('e.isTrusted'));
      expect(prefill.toLowerCase(), isNot(contains('password')));
      expect(prefill.toLowerCase(), isNot(contains('submit')));
      expect(prefill.toLowerCase(), isNot(contains('click')));

      // 再次触发同一登录页 finished 不重复预填
      controller.simulateNavigation('https://mail.buaa.edu.cn/');
      await tester.pumpAndSettle();
      expect(
        controller.executedJs.where((s) => s.contains("querySelector('#uid')")),
        hasLength(1),
      );

      // 重定向至 /coremail/index.jsp 新登录页文档时应再次注入预填脚本
      controller.simulateNavigation(
        'https://mail.buaa.edu.cn/coremail/index.jsp',
      );
      await tester.pumpAndSettle();
      expect(
        controller.executedJs.where((s) => s.contains("querySelector('#uid')")),
        hasLength(2),
      );

      // 3. 进入门户页后一键生成：防重名选 UBAA-2，官方裸对象解包，静默保存 alice 别名且忽略 broken 失败
      controller.simulateNavigation(
        'https://mail.buaa.edu.cn/coremail/XT/index.jsp?sid=xyz',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('mail-webview-generate')));
      await tester.pumpAndSettle();

      expect(capturedAddJs, isNotNull);
      expect(capturedAddJs, contains('"name":"UBAA-2"'));
      expect(capturedAddJs, contains('ret.then(finish, fail)'));
      expect(poppedStatus?.bound, isTrue);
      expect(poppedStatus?.email, '20260001@buaa.edu.cn');
      expect(poppedStatus?.aliases, ['alice@buaa.edu.cn']);
      expect(service.addedAliases, ['alice@buaa.edu.cn']);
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
      addAlias: (alias) => service.addAlias(
        bindingEpoch: service.status.bindingEpoch,
        alias: alias,
      ),
      removeAlias: (alias) => service.removeAlias(
        bindingEpoch: service.status.bindingEpoch,
        alias: alias,
      ),
      clearStoredCredential: ({int? failedBindingEpoch}) async =>
          clearedStoredCredentials++,
      openExternalUrl: (_) async => true,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: MailInboxPage(
            access: access,
            binding: service.status,
            onRebind: () {},
            onUnbind: () {},
          ),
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
    service.status = const MailBindingStatus(
      aliases: [],
      bound: false,
      bindingEpoch: 2,
    );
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
      addAlias: (alias) => service.addAlias(
        bindingEpoch: service.status.bindingEpoch,
        alias: alias,
      ),
      removeAlias: (alias) => service.removeAlias(
        bindingEpoch: service.status.bindingEpoch,
        alias: alias,
      ),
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
      addAlias: (alias) => service.addAlias(
        bindingEpoch: service.status.bindingEpoch,
        alias: alias,
      ),
      removeAlias: (alias) => service.removeAlias(
        bindingEpoch: service.status.bindingEpoch,
        alias: alias,
      ),
      openExternalUrl: (_) async => true,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: MailInboxPage(
            access: access,
            binding: service.status,
            onRebind: () {},
            onUnbind: () {},
          ),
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

  testWidgets('MailFeatureView 管理发件邮箱弹窗支持验证添加别名、报错不解绑主邮箱及移除别名', (tester) async {
    final service = _InboxMailService(liveSnapshots: const {});
    service.status = const MailBindingStatus(
      aliases: [],
      bound: true,
      email: '20260001@buaa.edu.cn',
      bindingEpoch: 1,
    );
    final access = MailAccess(
      service: service,
      ensureRestored: () async => service.status,
      bind: (email, password) =>
          service.verifyAndBind(email: email, password: password),
      unbind: () async {},
      addAlias: (alias) => service.addAlias(
        bindingEpoch: service.status.bindingEpoch,
        alias: alias,
      ),
      removeAlias: (alias) => service.removeAlias(
        bindingEpoch: service.status.bindingEpoch,
        alias: alias,
      ),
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

    await tester.tap(find.byKey(const ValueKey('mail-account-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('管理发件邮箱（学号 / 别名）'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('mail-alias-dialog')), findsOneWidget);
    expect(find.text('20260001@buaa.edu.cn'), findsOneWidget);
    expect(find.text('主邮箱'), findsOneWidget);

    // 验证失败时明确报错且绝不解绑主邮箱
    service.addAliasError = const UiError(
      code: UbaaErrorCode.businessRejected,
      title: '别名验证失败',
      message: '该别名不属于当前邮箱账号',
    );
    await tester.enterText(
      find.byKey(const ValueKey('mail-alias-input')),
      'other_user',
    );
    await tester.tap(find.byKey(const ValueKey('mail-alias-add')));
    await tester.pumpAndSettle();
    expect(find.text('该别名不属于当前邮箱账号'), findsOneWidget);
    expect(service.status.bound, isTrue);

    // 清除错误后输入不含域名的别名 -> 自动补全 @buaa.edu.cn 并添加成功
    service.addAliasError = null;
    await tester.enterText(
      find.byKey(const ValueKey('mail-alias-input')),
      'alice_alias',
    );
    await tester.tap(find.byKey(const ValueKey('mail-alias-add')));
    await tester.pumpAndSettle();

    expect(service.addedAliases, ['alice_alias@buaa.edu.cn']);
    expect(find.text('alice_alias@buaa.edu.cn'), findsOneWidget);

    // 移除别名
    await tester.tap(
      find.byKey(const ValueKey('mail-alias-remove-alice_alias@buaa.edu.cn')),
    );
    await tester.pumpAndSettle();
    expect(service.removedAliases, ['alice_alias@buaa.edu.cn']);
    expect(find.text('alice_alias@buaa.edu.cn'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('mail-alias-done')));
    await tester.pumpAndSettle();
    expect(find.byType(MailInboxPage), findsOneWidget);
  });
}
