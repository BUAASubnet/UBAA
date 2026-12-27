import 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        MailBindingStatus,
        MailComposeRequest,
        MailDetail,
        MailDraftSaved,
        MailFolder,
        MailInboxSnapshot,
        MailQuery,
        MailReplyTemplate,
        MailSendOutcome,
        MailTarget,
        MailTrashOutcome;

import '../store/read_result.dart';

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        MailAddress,
        MailAttachmentMeta,
        MailBindingStatus,
        MailComposeAttachment,
        MailComposeRequest,
        MailDetail,
        MailDraftSaved,
        MailEnvelope,
        MailFolder,
        MailFolderKind,
        MailInboxSnapshot,
        MailInlineAsset,
        MailQuery,
        MailReplyTemplate,
        MailSendOutcome,
        MailSendStatus,
        MailTarget,
        MailTrashOutcome,
        MailTrashStatus;

/// 校园邮箱独立类型化服务边界（仅直连 IMAP/SMTP，与学校 SSO 会话隔离）。
abstract interface class MailService {
  Future<MailBindingStatus> bindingStatus();

  /// 恢复当前账号安全存储中的专用密码与已验证别名到 Core 内存，不发起网络请求也不清缓存。
  Future<MailBindingStatus> setCredential({
    required String email,
    required String password,
    List<String> aliases = const [],
  });

  /// 验证专用密码并绑定邮箱，成功后递增 `bindingEpoch`。
  Future<MailBindingStatus> verifyAndBind({
    required String email,
    required String password,
  });

  /// 使用当前已保存专用密码验证并添加一个同账号北航邮箱别名。
  Future<MailBindingStatus> addAlias({
    required int bindingEpoch,
    required String alias,
  });

  /// 移除一个已保存的北航邮箱别名。
  Future<MailBindingStatus> removeAlias({
    required int bindingEpoch,
    required String alias,
  });

  /// 清除 Core 内存中的邮箱专用密码与正文 LRU，递增 `bindingEpoch`。
  Future<MailBindingStatus> clearCredential();

  /// 读取本地离线缓存的文件夹列表（无网络请求）。
  Future<ReadResult<List<MailFolder>>?> cachedFolders(int bindingEpoch);

  /// 联网刷新文件夹列表。
  Future<ReadResult<List<MailFolder>>> fetchFolders(int bindingEpoch);

  /// 读取本地离线缓存的收件箱首屏快照（无网络请求）。
  Future<ReadResult<MailInboxSnapshot>?> cachedList(
    int bindingEpoch,
    MailQuery query,
  );

  /// 联网拉取指定文件夹/分页/搜索邮件列表。
  Future<ReadResult<MailInboxSnapshot>> fetchList(
    int bindingEpoch,
    MailQuery query,
  );

  /// 读取单封邮件详情（默认 5 MiB 自动阈值，`allowLarge: true` 放宽至 20 MiB）。
  Future<MailDetail> detail({
    required int bindingEpoch,
    required MailTarget target,
    bool allowLarge = false,
  });

  /// 由 Core 统一补拉引用头并生成回复/回复全部模板。
  Future<MailReplyTemplate> replyTemplate({
    required int bindingEpoch,
    required MailTarget target,
    bool replyAll = false,
  });

  /// 下载单封邮件的指定附件到目标路径。
  Future<void> downloadAttachment({
    required int bindingEpoch,
    required MailTarget target,
    required int index,
    required String path,
  });

  /// 显式设置已读/未读（`\Seen`）。
  Future<void> setSeen({
    required int bindingEpoch,
    required MailTarget target,
    required bool value,
  });

  /// 显式设置星标（`\Flagged`）。
  Future<void> setFlagged({
    required int bindingEpoch,
    required MailTarget target,
    required bool value,
  });

  /// 三步移至回收站（非原子；结果不明时绝不自动重发）。
  Future<MailTrashOutcome> moveToTrash({
    required int bindingEpoch,
    required MailTarget target,
  });

  /// 发送邮件（返回 4 种明确终态；`outcomeUnknown` 绝不自动重发）。
  Future<MailSendOutcome> send({
    required int bindingEpoch,
    required MailComposeRequest request,
  });

  /// 保存草稿到 `\Drafts`。
  Future<MailDraftSaved> saveDraft({
    required int bindingEpoch,
    required MailComposeRequest request,
  });
}
