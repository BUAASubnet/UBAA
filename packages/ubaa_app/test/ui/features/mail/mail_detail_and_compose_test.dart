import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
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
  bound: true,
  email: 'student@buaa.edu.cn',
  bindingEpoch: 3,
);

class _FakeMailService implements MailService {
  _FakeMailService({
    required this.detailBuilder,
    this.sendOutcome = const MailSendOutcome(
      status: MailSendStatus.sent,
      messageId: 'fixture-msg-id',
    ),
    this.trashOutcome = const MailTrashOutcome(status: MailTrashStatus.moved),
  });

  final MailDetail Function(MailTarget target, bool allowLarge) detailBuilder;
  MailSendOutcome sendOutcome;
  MailTrashOutcome trashOutcome;
  final List<({MailTarget target, bool value})> seenCalls = [];
  final List<({MailTarget target, int index, String path})> downloadCalls = [];
  final List<MailComposeRequest> sentRequests = [];
  final List<MailComposeRequest> savedDrafts = [];
  final List<bool> detailAllowLargeCalls = [];

  @override
  Future<MailBindingStatus> bindingStatus() async => _boundStatus;

  @override
  Future<MailBindingStatus> clearCredential() async =>
      const MailBindingStatus(bound: false, bindingEpoch: 4);

  @override
  Future<MailBindingStatus> setCredential({
    required String email,
    required String password,
  }) async => _boundStatus;

  @override
  Future<MailBindingStatus> verifyAndBind({
    required String email,
    required String password,
  }) async => _boundStatus;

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
  ) async => const ReadResult(
    data: MailInboxSnapshot(
      folder: 'INBOX',
      uidValidity: 100,
      totalCount: 0,
      unreadCount: 0,
      items: [],
    ),
  );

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
  }) async => const MailReplyTemplate(
    to: ['jwc@buaa.edu.cn'],
    cc: [],
    subject: 'Re: 关于期末考核安排的通知',
    references: [],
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
  }) async => trashOutcome;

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

MailAccess _makeAccess(MailService service, {List<Uri>? openedUrls}) =>
    MailAccess(
      service: service,
      ensureRestored: () async => _boundStatus,
      bind: (email, password) async => _boundStatus,
      unbind: () async {},
      openExternalUrl: (uri) async {
        openedUrls?.add(uri);
        return true;
      },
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
    expect(find.text('lecture.pdf'), findsOneWidget);
    expect(find.text('inline.png'), findsNothing);

    // 用户可手动移除预填的原附件
    await tester.ensureVisible(
      find.byKey(const ValueKey('mail-remove-attachment-0')),
    );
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
}
