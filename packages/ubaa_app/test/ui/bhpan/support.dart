import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';

const root = BhpanItem(
  handle: 'root',
  name: '个人文档库',
  kind: BhpanItemKind.folder,
  scope: BhpanScope.personal,
);
const folder = BhpanItem(
  handle: 'folder',
  name: '课程资料',
  kind: BhpanItemKind.folder,
  scope: BhpanScope.personal,
);
const file = BhpanItem(
  handle: 'file',
  name: '报告.txt',
  kind: BhpanItemKind.file,
  scope: BhpanScope.personal,
  bytes: 120,
);
ReadResult<BhpanPage> page(List<BhpanItem> items) => ReadResult(
  resolvedRoute: ConnectionMode.direct,
  data: BhpanPage(
    items: items,
    range: BhpanListRange.unknown,
    route: ConnectionMode.direct,
    fetchedAt: DateTime.utc(2026, 11, 5).millisecondsSinceEpoch ~/ 1000,
  ),
);

class Files implements BhpanService {
  @override
  Future<BhpanDownloadReceipt> download(
    List<String> handles,
    String name,
    String path,
    bool overwrite,
    BhpanTransferTask transfer,
  ) async => throw UnimplementedError();

  @override
  BhpanTransferTask createTransfer() => Transfer();
  @override
  Future<BhpanDownloadPreparation> downloadPreparation(
    List<String> handles,
    String name,
  ) async => throw UnimplementedError();
  final reads = <BhpanRead>[];
  List<BhpanItem> contents = [folder, file];
  Completer<ReadResult<BhpanPage>>? gate;
  @override
  Future<ReadResult<BhpanPage>> read(BhpanRead query) async {
    reads.add(query);
    if (gate != null) return gate!.future;
    if (query.view == BhpanReadView.personalRoot) return page([root]);
    if (query.target == 'folder') return page([]);
    return page(contents);
  }

  @override
  Future<BhpanCapabilities> capabilities() async => const BhpanCapabilities(
    directMetadata: BhpanCapability.available,
    webvpn: BhpanCapability.unverified,
    objectTransfer: BhpanCapability.available,
    fastUpload: BhpanCapability.unverified,
    conditionalReplace: BhpanCapability.unverified,
    limitations: [],
  );
  @override
  Future<void> login() async {}
  @override
  Future<void> recoverAuth() async {}
  @override
  Future<BhpanSize> size(String item) async =>
      const BhpanSize(folders: 1, files: 1, bytes: 120);
  @override
  Future<String> suggestName(String parent, String name) async => '$name (1)';
  @override
  Future<List<BhpanShare>> shares({String? item}) async => [];
  @override
  Future<BhpanShareDelivery> shareDelivery(String share) async =>
      const BhpanShareDelivery(
        link: 'https://bhpan.buaa.edu.cn/link/synthetic',
      );
  @override
  Future<BhpanReceipt> execute(BhpanMutation request) async =>
      throw UnimplementedError();
  @override
  Future<BhpanQuota> quota() async =>
      const BhpanQuota(allocatedBytes: 1024, usedBytes: 120);
  @override
  Future<BhpanQuota> docLibQuota(String rootHandle) async =>
      const BhpanQuota(allocatedBytes: 1024, usedBytes: 120);
  @override
  Future<BhpanRecycleRetention> recycleRetention() async =>
      const BhpanRecycleRetention(adminControl: false, days: -1);
  @override
  Future<BhpanRecycleListPage> recycleListPage(int start, int limit) async =>
      BhpanRecycleListPage(
        items: const [],
        start: start,
        limit: limit,
        hasMore: false,
      );
  @override
  Future<BhpanSearchResult> search(
    String keyword, {
    String? scopeFolder,
    int start = 0,
    int rows = 50,
  }) async => const BhpanSearchResult(hits: [], totalHits: 0, next: 0);
  @override
  Future<List<BhpanFileRevision>> fileRevisions(String fileHandle) async =>
      const [];
  @override
  Future<BhpanDownloadReceipt> downloadRevision({
    required String fileHandle,
    required String rev,
    required String destPath,
    required bool overwrite,
    required BhpanTransferTask transfer,
  }) async => throw UnimplementedError();
  @override
  Future<BhpanReceipt> uploadWithPolicy({
    required String parent,
    required String path,
    required String name,
    required BhpanDupPolicy policy,
    BhpanTransferTask? transfer,
  }) async => throw UnimplementedError();
  @override
  Future<BhpanReceipt> restoreWithPolicy(
    String item,
    BhpanDupPolicy policy,
  ) async => throw UnimplementedError();
  @override
  Future<BhpanReceipt> restoreRevision(String item, String rev) async =>
      throw UnimplementedError();
}

class Transfer implements BhpanTransferTask {
  bool cancelled = false;
  BhpanTransferPhase phase = BhpanTransferPhase.queued;
  int reads = 0;
  @override
  void cancel() {
    cancelled = true;
  }

  @override
  void dispose() {}

  @override
  Future<BhpanTransferProgress> progress() async {
    reads++;
    return BhpanTransferProgress(
      phase: cancelled ? BhpanTransferPhase.cancelled : phase,
      bytes: 0,
      total: 0,
    );
  }
}

/// 在列表上下拉触发统一的下拉刷新。
Future<void> pullToRefresh(WidgetTester tester, Finder target) async {
  await tester.fling(target, const Offset(0, 400), 1000);
  await tester.pumpAndSettle();
}
