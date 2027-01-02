import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ui.dart';

// 1x1 有效透明 PNG 字节（用于内联 cid: 图片测试）
final Uint8List _transparentPng = Uint8List.fromList(const [
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0A,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0D,
  0x0A,
  0x2D,
  0xB4,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
]);

MailEnvelope _sampleEnvelope({
  String folder = 'INBOX',
  int uid = 42,
  String subject = '关于期末考核安排的通知',
  bool seen = false,
  bool hasAttachments = false,
}) => MailEnvelope(
  target: MailTarget(folder: folder, uidValidity: 100, uid: uid),
  subject: subject,
  from: const [MailAddress(name: '教务处', address: 'jwc@buaa.edu.cn')],
  to: const [MailAddress(address: 'student@buaa.edu.cn')],
  dateUnixSecs: 1735260000,
  seen: seen,
  flagged: false,
  hasAttachments: hasAttachments,
  sizeBytes: 2048,
);

const _boundStatus = MailBindingStatus(
  aliases: [],
  bound: true,
  email: 'student@buaa.edu.cn',
  bindingEpoch: 3,
);

class _FakeMailService implements MailService {
  _FakeMailService({
    required this.detailBuilder,
    this.status = _boundStatus,
    this.suggestedReplyFrom,
    this.sendOutcome = const MailSendOutcome(
      status: MailSendStatus.sent,
      messageId: 'fixture-msg-id',
    ),
    this.trashOutcome = const MailTrashOutcome(status: MailTrashStatus.moved),
  });

  final MailDetail Function(MailTarget target, bool allowLarge) detailBuilder;
  MailBindingStatus status;
  String? suggestedReplyFrom;
  MailSendOutcome sendOutcome;
  MailTrashOutcome trashOutcome;
  Completer<MailTrashOutcome>? trashGate;
  final List<({MailTarget target, bool value})> seenCalls = [];
  final List<({MailTarget target, int index, String path})> downloadCalls = [];
  final List<MailComposeRequest> sentRequests = [];
  final List<MailComposeRequest> savedDrafts = [];
  final List<bool> detailAllowLargeCalls = [];
  final List<MailQuery> fetchListQueries = [];
  List<MailEnvelope> inboxItems = const [];

  @override
  Future<MailBindingStatus> bindingStatus() async => status;

  @override
  Future<MailBindingStatus> clearCredential() async => status =
      const MailBindingStatus(aliases: [], bound: false, bindingEpoch: 4);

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
  }) async => status = MailBindingStatus(
    aliases: [...status.aliases, alias],
    bound: status.bound,
    email: status.email,
    bindingEpoch: status.bindingEpoch,
  );

  @override
  Future<MailBindingStatus> removeAlias({
    required int bindingEpoch,
    required String alias,
  }) async => status = MailBindingStatus(
    aliases: status.aliases
        .where((item) => item.toLowerCase() != alias.toLowerCase())
        .toList(growable: false),
    bound: status.bound,
    email: status.email,
    bindingEpoch: status.bindingEpoch,
  );

  @override
  Future<ReadResult<List<MailFolder>>?> cachedFolders(int bindingEpoch) async =>
      null;

  @override
  Future<ReadResult<List<MailFolder>>> fetchFolders(int bindingEpoch) async =>
      const ReadResult(data: []);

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
    fetchListQueries.add(query);
    return ReadResult(
      data: MailInboxSnapshot(
        folder: query.folder,
        uidValidity: 100,
        totalCount: inboxItems.length,
        unreadCount: 0,
        items: inboxItems,
      ),
    );
  }

  @override
  Future<MailDetail> detail({
    required int bindingEpoch,
    required MailTarget target,
    bool allowLarge = false,
  }) async {
    detailAllowLargeCalls.add(allowLarge);
    return detailBuilder(target, allowLarge);
  }

  @override
  Future<MailReplyTemplate> replyTemplate({
    required int bindingEpoch,
    required MailTarget target,
    bool replyAll = false,
  }) async => MailReplyTemplate(
    suggestedFrom: suggestedReplyFrom,
    to: const ['jwc@buaa.edu.cn'],
    cc: const [],
    subject: 'Re: 关于期末考核安排的通知',
    references: const [],
    quotedHeader: '在 2026-12-27，教务处 写道：',
  );

  @override
  Future<void> downloadAttachment({
    required int bindingEpoch,
    required MailTarget target,
    required int index,
    required String path,
  }) async {
    downloadCalls.add((target: target, index: index, path: path));
    await File(path).writeAsBytes(const [1, 2, 3, 4]);
  }

  @override
  Future<void> setSeen({
    required int bindingEpoch,
    required MailTarget target,
    required bool value,
  }) async {
    seenCalls.add((target: target, value: value));
  }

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
  }) async => trashGate?.future ?? trashOutcome;

  @override
  Future<MailSendOutcome> send({
    required int bindingEpoch,
    required MailComposeRequest request,
  }) async {
    sentRequests.add(request);
    return sendOutcome;
  }

  @override
  Future<MailDraftSaved> saveDraft({
    required int bindingEpoch,
    required MailComposeRequest request,
  }) async {
    savedDrafts.add(request);
    return const MailDraftSaved(folder: '草稿箱');
  }
}

MailAccess _makeAccess(
  _FakeMailService service, {
  List<Uri>? openedUrls,
  String? defaultSenderName,
  bool Function()? canMuteSenders,
  bool Function(String address)? isSenderMuted,
  Future<bool> Function(String address, {required bool muted})? setSenderMuted,
}) => MailAccess(
  service: service,
  ensureRestored: () async => service.status,
  bind: (email, password) =>
      service.verifyAndBind(email: email, password: password),
  unbind: () async {},
  addAlias: (alias) =>
      service.addAlias(bindingEpoch: service.status.bindingEpoch, alias: alias),
  removeAlias: (alias) => service.removeAlias(
    bindingEpoch: service.status.bindingEpoch,
    alias: alias,
  ),
  canMuteSenders: canMuteSenders,
  isSenderMuted: isSenderMuted,
  setSenderMuted: setSenderMuted,
  openExternalUrl: (uri) async {
    openedUrls?.add(uri);
    return true;
  },
  defaultSenderName: defaultSenderName,
);

void main() {
  testWidgets('MailDetailPage 默认阻断远程图片并展示横幅、cid 内联图正常渲染、点击显示后放行', (
    tester,
  ) async {
    final env = _sampleEnvelope(seen: false);
    final service = _FakeMailService(
      detailBuilder: (_, _) => MailDetail(
        envelope: env,
        cc: const [],
        replyTo: const [],
        plainText: '正文',
        textBody: null,
        htmlBody:
            '<p>请查看附件图片</p>'
            '<img src="cid:logo@buaa" alt="校徽" />'
            '<img src="https://tracker.example.com/pixel.png" alt="远程图" />',
        inlineAssets: [
          MailInlineAsset(
            contentId: '<logo@buaa>',
            contentType: 'image/png',
            bytes: _transparentPng,
          ),
        ],
        attachments: const [],
        truncatedDueToSize: false,
        rawSizeBytes: 1024,
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: MailDetailPage(
          access: _makeAccess(service),
          binding: _boundStatus,
          envelope: env,
          folderKind: MailFolderKind.inbox,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 进入未读详情页应显式标为已读
    expect(service.seenCalls, hasLength(1));
    expect(service.seenCalls.single.value, isTrue);

    // cid: 内联图已渲染为 Image.memory
    expect(find.byKey(const ValueKey('mail-cid-logo@buaa')), findsOneWidget);

    // 远程图片默认被阻断，且顶部出现提示横幅
    expect(
      find.byKey(const ValueKey('mail-remote-image-banner')),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate(
        (widget) => widget is Image && widget.image is NetworkImage,
      ),
      findsNothing,
    );

    // 点击「点击显示」后隐藏横幅并允许加载远程图片
    await tester.tap(find.byKey(const ValueKey('mail-show-remote-images')));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('mail-remote-image-banner')),
      findsNothing,
    );
  });

  testWidgets('MailDetailPage 纯文本邮件直接展示原文，不经 Markdown 解析', (tester) async {
    final env = _sampleEnvelope(seen: true);
    const rawPlain = '# 不是标题\n**不是加粗**\n- 保持原样';
    final service = _FakeMailService(
      detailBuilder: (_, _) => MailDetail(
        envelope: env,
        cc: const [],
        replyTo: const [],
        plainText: rawPlain,
        textBody: rawPlain,
        htmlBody: null,
        inlineAssets: const [],
        attachments: const [],
        truncatedDueToSize: false,
        rawSizeBytes: 256,
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: MailDetailPage(
          access: _makeAccess(service),
          binding: _boundStatus,
          envelope: env,
          folderKind: MailFolderKind.inbox,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final body = tester.widget<SelectableText>(
      find.byKey(const ValueKey('mail-plain-body')),
    );
    expect(body.data, rawPlain);
  });

  testWidgets('MailDetailPage 转发默认下载原附件并预填到写信页且支持移除', (tester) async {
    final root = Directory.systemTemp.createTempSync('ubaa-forward-');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => root.path);
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      root.deleteSync(recursive: true);
    });

    final env = _sampleEnvelope(seen: true, hasAttachments: true);
    final service = _FakeMailService(
      detailBuilder: (_, _) => MailDetail(
        envelope: env,
        cc: const [],
        replyTo: const [],
        plainText: '请查收课件',
        textBody: '请查收课件',
        htmlBody: null,
        inlineAssets: const [],
        attachments: const [
          MailAttachmentMeta(
            index: 0,
            filename: 'lecture.pdf',
            contentType: 'application/pdf',
            sizeBytes: 4096,
            isInline: false,
          ),
          MailAttachmentMeta(
            index: 1,
            filename: 'inline.png',
            contentType: 'image/png',
            sizeBytes: 512,
            contentId: 'img1',
            isInline: true,
          ),
        ],
        truncatedDueToSize: false,
        rawSizeBytes: 5000,
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: MailDetailPage(
          access: _makeAccess(service),
          binding: _boundStatus,
          envelope: env,
          folderKind: MailFolderKind.inbox,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('mail-forward')));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();

    // 只下载非内联附件并预填到写信页
    expect(service.downloadCalls, hasLength(1));
    expect(service.downloadCalls.single.index, 0);
    expect(
      service.downloadCalls.single.path,
      startsWith('${root.path}/ubaa-mail/'),
    );

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('mail-remove-attachment-0')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('lecture.pdf'), findsOneWidget);
    expect(find.text('inline.png'), findsNothing);

    // 用户可手动移除预填的原附件
    await tester.tap(find.byKey(const ValueKey('mail-remove-attachment-0')));
    await tester.pumpAndSettle();
    expect(find.text('lecture.pdf'), findsNothing);
  });

  testWidgets('MailDetailPage 草稿箱提供继续编辑并提示另存新草稿，回收站隐藏移回收站按钮', (tester) async {
    final draftEnv = _sampleEnvelope(
      folder: 'Drafts',
      seen: true,
      subject: '未完成的请假申请',
    );
    final service = _FakeMailService(
      detailBuilder: (_, _) => MailDetail(
        envelope: draftEnv,
        cc: const [MailAddress(address: 'counselor@buaa.edu.cn')],
        replyTo: const [],
        plainText: '老师您好，申请请假一天。',
        textBody: '老师您好，申请请假一天。',
        htmlBody: null,
        inlineAssets: const [],
        attachments: const [],
        truncatedDueToSize: false,
        rawSizeBytes: 512,
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: MailDetailPage(
          access: _makeAccess(service),
          binding: _boundStatus,
          envelope: draftEnv,
          folderKind: MailFolderKind.drafts,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('mail-continue-draft')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('mail-continue-draft')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('mail-draft-continue-notice')),
      findsOneWidget,
    );
    expect(find.textContaining('另存为新草稿'), findsOneWidget);
    expect(find.text('未完成的请假申请'), findsOneWidget);
    expect(find.text('counselor@buaa.edu.cn'), findsOneWidget);

    // 回收站内隐藏移至回收站按钮
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: MailDetailPage(
          access: _makeAccess(service),
          binding: _boundStatus,
          envelope: draftEnv,
          folderKind: MailFolderKind.trash,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('mail-detail-trash')), findsNothing);
  });

  testWidgets('MailComposePage 正确展示 4 种发信终态且 OutcomeUnknown 明确提示核对', (
    tester,
  ) async {
    final cases = <(MailSendStatus, String)>[
      (MailSendStatus.sent, '已发送并保存至已发送箱'),
      (MailSendStatus.sentWithoutSavedCopy, '已发送但未保存副本'),
      (MailSendStatus.sentCopyUncertain, '已发送箱保存状态不确定'),
      (MailSendStatus.outcomeUnknown, '发送结果未知'),
    ];
    for (final (status, expectedText) in cases) {
      final service = _FakeMailService(
        detailBuilder: (_, _) => throw UnimplementedError(),
        sendOutcome: MailSendOutcome(status: status, messageId: 'id'),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: UbaaTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<bool>(
                    builder: (_) => MailComposePage(
                      access: _makeAccess(service),
                      bindingEpoch: 3,
                      initialRequest: const MailComposeRequest(
                        to: ['teacher@buaa.edu.cn'],
                        cc: [],
                        subject: '测试主题',
                        body: '测试正文',
                        replyAll: false,
                        attachments: [],
                      ),
                    ),
                  ),
                ),
                child: const Text('打开写信'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开写信'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('mail-send')));
      await tester.pumpAndSettle();
      expect(find.textContaining('发送后不可撤回'), findsOneWidget);

      await tester.tap(find.text('确认发送'));
      await tester.pumpAndSettle();

      expect(service.sentRequests, hasLength(1));
      expect(find.textContaining(expectedText), findsOneWidget);
      if (status == MailSendStatus.outcomeUnknown) {
        expect(find.textContaining('北航邮箱默认未开启自动存件'), findsOneWidget);
        expect(find.textContaining('切勿重复发送'), findsOneWidget);
        expect(find.text('去已发送箱核对'), findsNothing);
        await tester.tap(find.text('知道了'));
        await tester.pumpAndSettle();
      } else if (status != MailSendStatus.sent) {
        await tester.tap(find.text('知道了'));
        await tester.pumpAndSettle();
      }
    }
  });

  testWidgets(
    'MailDetailPage CSS background-image 远程图默认阻断并显示横幅，且畸形 cid 图片不抛未捕获异常',
    (tester) async {
      final env = _sampleEnvelope(seen: true);
      final service = _FakeMailService(
        detailBuilder: (_, _) => MailDetail(
          envelope: env,
          cc: const [],
          replyTo: const [],
          plainText: '背景图邮件',
          textBody: null,
          htmlBody:
              '<div style="background-image: url(https://example.com/pixel.png)">CSS 追踪像素</div>'
              '<div style="background-image: url(file:///etc/passwd)">本地文件拦截</div>'
              '<img src="cid:broken@buaa" alt="损坏内联图" />',
          inlineAssets: [
            MailInlineAsset(
              contentId: '<broken@buaa>',
              contentType: 'image/png',
              bytes: Uint8List.fromList(const [0x00, 0x01, 0x02, 0x03]),
            ),
          ],
          attachments: const [],
          truncatedDueToSize: false,
          rawSizeBytes: 512,
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: UbaaTheme.light(),
          home: MailDetailPage(
            access: _makeAccess(service),
            binding: _boundStatus,
            envelope: env,
            folderKind: MailFolderKind.inbox,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('mail-remote-image-banner')),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate((widget) {
          if (widget is Image && widget.image is NetworkImage) return true;
          if (widget is DecoratedBox) {
            final deco = widget.decoration;
            if (deco is BoxDecoration && deco.image?.image is NetworkImage) {
              return true;
            }
          }
          if (widget is Container) {
            final deco = widget.decoration;
            if (deco is BoxDecoration && deco.image?.image is NetworkImage) {
              return true;
            }
          }
          return false;
        }),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('mail-cid-error-broken@buaa')),
        findsOneWidget,
      );
    },
  );

  testWidgets('MailDetailPage 大邮件截断态禁止静默转发与续编草稿', (tester) async {
    final draftEnv = _sampleEnvelope(
      folder: 'Drafts',
      seen: true,
      subject: '超大草稿邮件',
    );
    final service = _FakeMailService(
      detailBuilder: (_, _) => MailDetail(
        envelope: draftEnv,
        cc: const [],
        replyTo: const [],
        plainText: '仅摘要',
        textBody: '仅摘要',
        htmlBody: null,
        inlineAssets: const [],
        attachments: const [],
        truncatedDueToSize: true,
        rawSizeBytes: 8 * 1024 * 1024,
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: MailDetailPage(
          access: _makeAccess(service),
          binding: _boundStatus,
          envelope: draftEnv,
          folderKind: MailFolderKind.drafts,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('mail-forward')));
    await tester.pumpAndSettle();
    expect(find.byType(MailComposePage), findsNothing);
    expect(find.textContaining('请先点击「加载完整邮件」后再转发'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('mail-continue-draft')));
    await tester.pumpAndSettle();
    expect(find.byType(MailComposePage), findsNothing);
    expect(find.textContaining('请先点击「加载完整邮件」后再继续编辑草稿'), findsOneWidget);
  });

  testWidgets('MailDetailPage 移回收站返回 PartialOrUnknown 时触发刷新而不误隐藏原邮件', (
    tester,
  ) async {
    final env = _sampleEnvelope(seen: true);
    var removedCalls = 0;
    var refreshCalls = 0;
    final service = _FakeMailService(
      detailBuilder: (_, _) => MailDetail(
        envelope: env,
        cc: const [],
        replyTo: const [],
        plainText: '正文',
        textBody: '正文',
        htmlBody: null,
        inlineAssets: const [],
        attachments: const [],
        truncatedDueToSize: false,
        rawSizeBytes: 128,
      ),
      trashOutcome: const MailTrashOutcome(
        status: MailTrashStatus.partialOrUnknown,
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: MailDetailPage(
          access: _makeAccess(service),
          binding: _boundStatus,
          envelope: env,
          folderKind: MailFolderKind.inbox,
          onRemoved: () => removedCalls++,
          onRefreshRequested: () => refreshCalls++,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('mail-detail-trash')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移至回收站'));
    await tester.pumpAndSettle();

    expect(find.text('移至回收站状态不确定'), findsOneWidget);
    await tester.tap(find.text('知道了'));
    await tester.pumpAndSettle();

    expect(removedCalls, 0);
    expect(refreshCalls, 1);
  });

  testWidgets('MailComposePage 支持一键切换学号/别名发件人并透传 MailComposeRequest.from', (
    tester,
  ) async {
    const multiStatus = MailBindingStatus(
      aliases: ['alice@buaa.edu.cn'],
      bound: true,
      email: '20260001@buaa.edu.cn',
      bindingEpoch: 5,
    );
    final service = _FakeMailService(
      status: multiStatus,
      detailBuilder: (_, _) => throw UnimplementedError(),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: MailComposePage(
          access: _makeAccess(service),
          bindingEpoch: multiStatus.bindingEpoch,
          binding: multiStatus,
          initialRequest: const MailComposeRequest(
            to: ['teacher@buaa.edu.cn'],
            cc: [],
            subject: '切换发件人测试',
            body: '正文内容',
            replyAll: false,
            attachments: [],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 默认选中主邮箱，提供一键切换 ChoiceChip
    final primaryChip = tester.widget<ChoiceChip>(
      find.byKey(const ValueKey('mail-sender-chip-20260001@buaa.edu.cn')),
    );
    final aliasChip = tester.widget<ChoiceChip>(
      find.byKey(const ValueKey('mail-sender-chip-alice@buaa.edu.cn')),
    );
    expect(primaryChip.selected, isTrue);
    expect(aliasChip.selected, isFalse);

    // 点击别名 Chip 切换发件人
    await tester.tap(
      find.byKey(const ValueKey('mail-sender-chip-alice@buaa.edu.cn')),
    );
    await tester.pumpAndSettle();

    // 存草稿应带上所选别名 from
    await tester.tap(find.byKey(const ValueKey('mail-save-draft')));
    await tester.pumpAndSettle();
    expect(service.savedDrafts, hasLength(1));
    expect(service.savedDrafts.single.from, 'alice@buaa.edu.cn');

    // 发送二次确认弹窗应展示所选发件人，确认发送后透传 from
    await tester.tap(find.byKey(const ValueKey('mail-send')));
    await tester.pumpAndSettle();
    expect(find.text('发件人：alice@buaa.edu.cn'), findsOneWidget);
    await tester.tap(find.text('确认发送'));
    await tester.pumpAndSettle();
    expect(service.sentRequests, hasLength(1));
    expect(service.sentRequests.single.from, 'alice@buaa.edu.cn');
  });

  testWidgets('MailDetailPage 回复默认沿用 template.suggestedFrom 并支持写信页切换与管理别名', (
    tester,
  ) async {
    const multiStatus = MailBindingStatus(
      aliases: ['alice@buaa.edu.cn'],
      bound: true,
      email: '20260001@buaa.edu.cn',
      bindingEpoch: 5,
    );
    final env = _sampleEnvelope(seen: true);
    final service = _FakeMailService(
      status: multiStatus,
      suggestedReplyFrom: 'alice@buaa.edu.cn',
      detailBuilder: (_, _) => MailDetail(
        envelope: env,
        cc: const [],
        replyTo: const [],
        plainText: '请查收通知',
        textBody: '请查收通知',
        htmlBody: null,
        inlineAssets: const [],
        attachments: const [],
        truncatedDueToSize: false,
        rawSizeBytes: 256,
      ),
    );

    MailBindingStatus? updatedInParent;
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: MailDetailPage(
          access: _makeAccess(service),
          binding: multiStatus,
          envelope: env,
          folderKind: MailFolderKind.inbox,
          onBindingUpdated: (status) => updatedInParent = status,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 点击回复 -> 自动预选 suggestedFrom (alice@buaa.edu.cn)
    await tester.tap(find.byKey(const ValueKey('mail-reply')));
    await tester.pumpAndSettle();

    expect(find.byType(MailComposePage), findsOneWidget);
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('mail-sender-chip-alice@buaa.edu.cn')),
          )
          .selected,
      isTrue,
    );

    // 可在写信页直接打开管理别名弹窗新增第二个别名并通知上层刷新
    await tester.tap(find.byKey(const ValueKey('mail-compose-manage-aliases')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('mail-alias-input')),
      'lab_alias',
    );
    await tester.tap(find.byKey(const ValueKey('mail-alias-add')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mail-alias-done')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('mail-sender-chip-lab_alias@buaa.edu.cn')),
      findsOneWidget,
    );
    expect(updatedInParent?.aliases, [
      'alice@buaa.edu.cn',
      'lab_alias@buaa.edu.cn',
    ]);
  });

  testWidgets('MailComposePage 默认带 defaultSenderName，清空传 null、改名传新名并在确认弹窗展示', (
    tester,
  ) async {
    final service = _FakeMailService(
      detailBuilder: (_, _) => throw UnimplementedError(),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: MailComposePage(
          access: _makeAccess(service, defaultSenderName: '张三'),
          bindingEpoch: _boundStatus.bindingEpoch,
          binding: _boundStatus,
          initialRequest: const MailComposeRequest(
            to: ['teacher@buaa.edu.cn'],
            cc: [],
            subject: '发件人名称测试',
            body: '正文内容',
            replyAll: false,
            attachments: [],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 默认预填 defaultSenderName
    final nameField = tester.widget<TextField>(
      find.byKey(const ValueKey('mail-compose-from-name')),
    );
    expect(nameField.controller?.text, '张三');

    // 存草稿应带上默认发件人显示名
    await tester.tap(find.byKey(const ValueKey('mail-save-draft')));
    await tester.pumpAndSettle();
    expect(service.savedDrafts, hasLength(1));
    expect(service.savedDrafts.last.fromName, '张三');

    // 发送前确认弹窗展示「显示名 <addr>」
    await tester.tap(find.byKey(const ValueKey('mail-send')));
    await tester.pumpAndSettle();
    expect(find.text('发件人：张三 <student@buaa.edu.cn>'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    // 点击一键清空后存草稿传 null，且确认弹窗仅展示裸地址
    await tester.tap(
      find.byKey(const ValueKey('mail-compose-from-name-clear')),
    );
    await tester.pumpAndSettle();
    expect(nameField.controller?.text, isEmpty);
    expect(
      find.byKey(const ValueKey('mail-compose-from-name-clear')),
      findsNothing,
    );

    await tester.tap(find.byKey(const ValueKey('mail-save-draft')));
    await tester.pumpAndSettle();
    expect(service.savedDrafts, hasLength(2));
    expect(service.savedDrafts.last.fromName, isNull);

    await tester.tap(find.byKey(const ValueKey('mail-send')));
    await tester.pumpAndSettle();
    expect(find.text('发件人：student@buaa.edu.cn'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    // 改名（含首尾空白）后发送应去空白并透传新名
    await tester.enterText(
      find.byKey(const ValueKey('mail-compose-from-name')),
      '  Alice Zhang  ',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('mail-send')));
    await tester.pumpAndSettle();
    expect(find.text('发件人：Alice Zhang <student@buaa.edu.cn>'), findsOneWidget);
    await tester.tap(find.text('确认发送'));
    await tester.pumpAndSettle();
    expect(service.sentRequests, hasLength(1));
    expect(service.sentRequests.single.from, 'student@buaa.edu.cn');
    expect(service.sentRequests.single.fromName, 'Alice Zhang');
  });

  testWidgets('MailDetailPage 渲染可点击联系人名牌与名片弹窗，支持复制地址、给 TA 写信、查看往来邮件', (
    tester,
  ) async {
    String? copiedText;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedText = (call.arguments as Map?)?['text'] as String?;
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );

    final env = _sampleEnvelope(seen: true);
    final service = _FakeMailService(
      detailBuilder: (_, _) => MailDetail(
        envelope: env,
        cc: const [MailAddress(name: '辅导员', address: 'counselor@buaa.edu.cn')],
        replyTo: const [],
        plainText: '请查收通知',
        textBody: '请查收通知',
        htmlBody: null,
        inlineAssets: const [],
        attachments: const [],
        truncatedDueToSize: false,
        rawSizeBytes: 256,
      ),
    );

    String? searchedAddress;
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => MailDetailPage(
                    access: _makeAccess(service, defaultSenderName: '李四'),
                    binding: _boundStatus,
                    envelope: env,
                    folderKind: MailFolderKind.inbox,
                    onSearchAddress: (addr) => searchedAddress = addr,
                  ),
                ),
              ),
              child: const Text('打开详情'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开详情'));
    await tester.pumpAndSettle();

    // 顶部联系人名牌展示短名而非冗长的「名称 <地址>」
    expect(
      find.byKey(const ValueKey('mail-contact-chip-from-0')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('mail-contact-chip-to-0')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('mail-contact-chip-cc-0')),
      findsOneWidget,
    );
    expect(find.text('教务处'), findsOneWidget);
    expect(find.text('student@buaa.edu.cn'), findsOneWidget);
    expect(find.text('辅导员'), findsOneWidget);
    expect(find.text('jwc@buaa.edu.cn'), findsNothing);

    // 1. 点击发件人名牌 -> 弹出联系人名片（首字头像 + 名称 + 完整地址），验证「复制地址」
    await tester.tap(find.byKey(const ValueKey('mail-contact-chip-from-0')));
    await tester.pumpAndSettle();
    expect(find.byType(CircleAvatar), findsOneWidget);
    expect(
      find.descendant(of: find.byType(CircleAvatar), matching: find.text('教')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('mail-contact-card-address')),
      findsOneWidget,
    );
    expect(find.text('jwc@buaa.edu.cn'), findsOneWidget);
    expect(find.byKey(const ValueKey('mail-contact-copy')), findsOneWidget);
    expect(find.byKey(const ValueKey('mail-contact-compose')), findsOneWidget);
    expect(find.byKey(const ValueKey('mail-contact-search')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('mail-contact-copy')));
    await tester.pumpAndSettle();
    expect(copiedText, 'jwc@buaa.edu.cn');

    // 2. 点击抄送人名牌 -> 验证「给 TA 写信」打开预填收件人的 MailComposePage
    await tester.tap(find.byKey(const ValueKey('mail-contact-chip-cc-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mail-contact-compose')));
    await tester.pumpAndSettle();

    expect(find.byType(MailComposePage), findsOneWidget);
    final toField = tester.widget<TextField>(
      find.byKey(const ValueKey('mail-compose-to')),
    );
    expect(toField.controller?.text, 'counselor@buaa.edu.cn');
    Navigator.of(tester.element(find.byType(MailComposePage))).pop();
    await tester.pumpAndSettle();

    // 3. 点击发件人名牌 -> 验证「查看往来邮件」退出详情页并回调邮箱地址
    await tester.tap(find.byKey(const ValueKey('mail-contact-chip-from-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mail-contact-search')));
    await tester.pumpAndSettle();

    expect(find.byType(MailDetailPage), findsNothing);
    expect(searchedAddress, 'jwc@buaa.edu.cn');
  });

  testWidgets('MailInboxPage 通过详情页「查看往来邮件」自动填充搜索框并触发服务端检索', (tester) async {
    final env = _sampleEnvelope(seen: true);
    final service = _FakeMailService(
      detailBuilder: (_, _) => MailDetail(
        envelope: env,
        cc: const [],
        replyTo: const [],
        plainText: '请查收通知',
        textBody: '请查收通知',
        htmlBody: null,
        inlineAssets: const [],
        attachments: const [],
        truncatedDueToSize: false,
        rawSizeBytes: 256,
      ),
    )..inboxItems = [env];

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: MailInboxPage(
            access: _makeAccess(service),
            binding: _boundStatus,
            onRebind: () {},
            onUnbind: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 打开邮件详情页
    await tester.tap(find.text('关于期末考核安排的通知'));
    await tester.pumpAndSettle();
    expect(find.byType(MailDetailPage), findsOneWidget);

    // 点击发件人名牌 -> 查看往来邮件
    await tester.tap(find.byKey(const ValueKey('mail-contact-chip-from-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mail-contact-search')));
    await tester.pumpAndSettle();

    // 返回收件箱、搜索框已填充该邮箱地址且触发带 keyword 的服务端检索
    expect(find.byType(MailDetailPage), findsNothing);
    expect(find.text('jwc@buaa.edu.cn'), findsOneWidget);
    expect(service.fetchListQueries.last.keyword, 'jwc@buaa.edu.cn');
  });

  testWidgets('MailDetailPage 顶栏使用简洁标题，删除期间禁用联系人名片且不误关上层写信页', (tester) async {
    final env = _sampleEnvelope(seen: true);
    final trashGate = Completer<MailTrashOutcome>();
    final service = _FakeMailService(
      detailBuilder: (_, _) => MailDetail(
        envelope: env,
        cc: const [],
        replyTo: const [],
        plainText: '正文内容',
        textBody: '正文内容',
        htmlBody: null,
        inlineAssets: const [],
        attachments: const [],
        truncatedDueToSize: false,
        rawSizeBytes: 256,
      ),
    )..trashGate = trashGate;

    late BuildContext detailContext;
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push<void>(
                MaterialPageRoute<void>(
                  builder: (ctx) {
                    detailContext = ctx;
                    return MailDetailPage(
                      access: _makeAccess(service),
                      binding: _boundStatus,
                      envelope: env,
                      folderKind: MailFolderKind.inbox,
                    );
                  },
                ),
              ),
              child: const Text('进入详情'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('进入详情'));
    await tester.pumpAndSettle();

    // AppBar 使用简洁「邮件详情」，长主题仅在正文展示一次。
    expect(find.widgetWithText(AppBar, '邮件详情'), findsOneWidget);
    expect(find.text('关于期末考核安排的通知'), findsOneWidget);

    // 触发移至回收站并在挂起期间点击联系人名牌：应被禁用，不弹出名片。
    await tester.tap(find.byKey(const ValueKey('mail-detail-trash')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移至回收站'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('mail-contact-chip-from-0')));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('mail-contact-card-address')),
      findsNothing,
    );

    // 若此时有上层写信页覆盖，移至回收站完成时仅移除底层详情页，不误关上层写信页。
    unawaited(
      Navigator.of(detailContext).push<bool>(
        MaterialPageRoute<bool>(
          builder: (_) => MailComposePage(
            access: _makeAccess(service),
            bindingEpoch: _boundStatus.bindingEpoch,
            binding: _boundStatus,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(MailComposePage), findsOneWidget);

    trashGate.complete(const MailTrashOutcome(status: MailTrashStatus.moved));
    await tester.pumpAndSettle();
    expect(find.byType(MailComposePage), findsOneWidget);
    expect(find.byType(MailDetailPage, skipOffstage: false), findsNothing);
  });

  testWidgets('邮件详情页顶栏更多菜单支持一键静音/取消静音发件人，已发送/草稿/回收站不显示', (tester) async {
    final env = _sampleEnvelope();
    final service = _FakeMailService(
      detailBuilder: (target, _) => MailDetail(
        envelope: env,
        cc: const [],
        replyTo: const [],
        plainText: '正文内容',
        textBody: '正文内容',
        htmlBody: null,
        inlineAssets: const [],
        attachments: const [],
        truncatedDueToSize: false,
        rawSizeBytes: 256,
      ),
    );
    final mutedSenders = <String>{};
    final access = _makeAccess(
      service,
      isSenderMuted: (addr) => mutedSenders.contains(addr.trim().toLowerCase()),
      setSenderMuted: (addr, {required muted}) async {
        final key = addr.trim().toLowerCase();
        if (muted) {
          mutedSenders.add(key);
        } else {
          mutedSenders.remove(key);
        }
        return true;
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: MailDetailPage(
          access: access,
          binding: _boundStatus,
          envelope: env,
          folderKind: MailFolderKind.inbox,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 首次点击：显示「静音此发件人提醒」
    await tester.tap(find.byKey(const ValueKey('mail-detail-more-menu')));
    await tester.pumpAndSettle();
    expect(find.text('静音此发件人提醒'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('mail-detail-toggle-mute')));
    await tester.pumpAndSettle();
    expect(mutedSenders, {'jwc@buaa.edu.cn'});
    expect(find.text('已静音来自 jwc@buaa.edu.cn 的提醒'), findsOneWidget);

    // 再次打开：动态切换为「取消静音此发件人提醒」
    await tester.tap(find.byKey(const ValueKey('mail-detail-more-menu')));
    await tester.pumpAndSettle();
    expect(find.text('取消静音此发件人提醒'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('mail-detail-toggle-mute')));
    await tester.pumpAndSettle();
    expect(mutedSenders, isEmpty);
    expect(find.text('已恢复来自 jwc@buaa.edu.cn 的提醒'), findsOneWidget);

    // 已发送、草稿、回收站隐藏该菜单
    for (final kind in const [
      MailFolderKind.sent,
      MailFolderKind.drafts,
      MailFolderKind.trash,
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: UbaaTheme.light(),
          home: MailDetailPage(
            key: ValueKey('detail-${kind.name}'),
            access: access,
            binding: _boundStatus,
            envelope: env,
            folderKind: kind,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('mail-detail-more-menu')),
        findsNothing,
        reason: kind.name,
      );
    }

    // 达到 200 上限时显示警告提示而非成功提示。
    final cappedAccess = _makeAccess(
      service,
      isSenderMuted: (_) => false,
      setSenderMuted: (_, {required muted}) async => false,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: MailDetailPage(
          key: const ValueKey('detail-capped'),
          access: cappedAccess,
          binding: _boundStatus,
          envelope: env,
          folderKind: MailFolderKind.inbox,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mail-detail-more-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mail-detail-toggle-mute')));
    await tester.pumpAndSettle();
    expect(find.text('发件人免打扰最多支持 200 个'), findsOneWidget);
    expect(find.text('已静音来自 jwc@buaa.edu.cn 的提醒'), findsNothing);

    // 临时模式（canMuteSenders == false）隐藏静音菜单。
    final ephemeralAccess = _makeAccess(
      service,
      canMuteSenders: () => false,
      isSenderMuted: (_) => false,
      setSenderMuted: (_, {required muted}) async => false,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: MailDetailPage(
          key: const ValueKey('detail-ephemeral'),
          access: ephemeralAccess,
          binding: _boundStatus,
          envelope: env,
          folderKind: MailFolderKind.inbox,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('mail-detail-more-menu')), findsNothing);
  });
}
