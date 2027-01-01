import 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        BhpanItem,
        BhpanItemKind,
        BhpanPermission,
        BhpanRootKind,
        BhpanShare,
        BhpanTransferProgress,
        BridgeBhpanDupPolicy,
        BridgeBhpanFileRevision,
        BridgeBhpanQuota,
        BridgeBhpanRecyclePage,
        BridgeBhpanRecycleRetention,
        BridgeBhpanSearchHit,
        BridgeBhpanSearchResult;

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        BhpanCapabilities,
        BhpanCapability,
        BhpanDownloadPreparation,
        BhpanDownloadReceipt,
        BhpanItem,
        BhpanItemKind,
        BhpanListRange,
        BhpanPage,
        BhpanPermission,
        BhpanRootKind,
        BhpanScope,
        BhpanShare,
        BhpanShareDelivery,
        BhpanSize,
        BhpanTransferPhase,
        BhpanTransferProgress,
        BridgeBhpanDupPolicy,
        BridgeBhpanFileRevision,
        BridgeBhpanQuota,
        BridgeBhpanRecyclePage,
        BridgeBhpanRecycleRetention,
        BridgeBhpanSearchHit,
        BridgeBhpanSearchResult;

typedef BhpanDupPolicy = BridgeBhpanDupPolicy;
typedef BhpanFileRevision = BridgeBhpanFileRevision;
typedef BhpanQuota = BridgeBhpanQuota;
typedef BhpanRecycleListPage = BridgeBhpanRecyclePage;
typedef BhpanRecycleRetention = BridgeBhpanRecycleRetention;
typedef BhpanSearchHit = BridgeBhpanSearchHit;
typedef BhpanSearchResult = BridgeBhpanSearchResult;

enum BhpanReadView { personalRoot, roots, directory, recycle, receivedShare }

enum BhpanMutationKind {
  createFolder,
  rename,
  move,
  copy,
  recycle,
  restore,
  deleteForever,
  createShare,
  updateShare,
  cancelShare,
  uploadFast,
  upload,
}

extension BhpanItemX on BhpanItem {
  bool get isFolder => kind == BhpanItemKind.folder;
  DateTime? get createdAtTime => _time(createdAt);
  DateTime? get modifiedAtTime => _time(modifiedAt);
  static DateTime? _time(int? seconds) => seconds == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true);
}

/// 来源 wire 值，用于分享表单和默认设置。
const bhpanNeverExpires = '1970-01-01T08:00:00+08:00';
const bhpanUnlimitedShareTimes = -1;

final class BhpanShareSettings {
  const BhpanShareSettings({
    required this.title,
    this.expiresAt = bhpanNeverExpires,
    this.password = '',
    this.keepPassword = false,
    this.limitedTimes = bhpanUnlimitedShareTimes,
    this.permissions = const [
      BhpanPermission.display,
      BhpanPermission.download,
    ],
  });
  final String title, expiresAt, password;

  /// 修改已有分享时沿用原提取码，此时忽略 [password]。
  final bool keepPassword;
  final int limitedTimes;
  final List<BhpanPermission> permissions;
}

final class BhpanRead {
  const BhpanRead(
    this.view, {
    this.root = BhpanRootKind.all,
    this.target,
    this.link,
    this.password,
  });
  final BhpanReadView view;
  final BhpanRootKind root;
  final String? target, link, password;
}

final class BhpanMutation {
  const BhpanMutation(
    this.kind, {
    required this.target,
    this.name,
    this.destination,
    this.settings,
    this.source,
    this.transfer,
  });
  final BhpanMutationKind kind;
  final String target;
  final String? name, destination;
  final BhpanShareSettings? settings;
  final BhpanLocalFile? source;
  final BhpanTransferTask? transfer;
}

final class BhpanLocalFile {
  const BhpanLocalFile({
    required this.path,
    required this.name,
    Future<void> Function()? release,
  }) : _release = release;
  final String path, name;
  final Future<void> Function()? _release;
  Future<void> release() async {
    await _release?.call();
  }
}

abstract interface class BhpanTransferTask {
  Future<BhpanTransferProgress> progress();
  void cancel();
  void dispose();
}

final class BhpanReceipt {
  const BhpanReceipt({this.item, this.share});
  final BhpanItem? item;
  final BhpanShare? share;
}

/// 系统面板选定的位置或本机暂存文件，正文由 Core 和原生文件通道流式交付。
abstract interface class BhpanDownloadDestination {
  String get path;
  bool get overwrite;
  Future<void> deliver(bool Function() isCurrent);
  Future<void> discard();
}
