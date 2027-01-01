import '../store/read_result.dart';
import 'models.dart';

abstract interface class BhpanService {
  Future<BhpanDownloadReceipt> download(
    List<String> handles,
    String name,
    String path,
    bool overwrite,
    BhpanTransferTask transfer,
  );

  Future<BhpanDownloadPreparation> downloadPreparation(
    List<String> handles,
    String name,
  );
  BhpanTransferTask createTransfer();
  Future<BhpanCapabilities> capabilities();
  Future<void> login();
  Future<void> recoverAuth();
  Future<ReadResult<BhpanPage>> read(BhpanRead query);
  Future<BhpanSize> size(String item);
  Future<String> suggestName(String parent, String name);
  Future<List<BhpanShare>> shares({String? item});
  Future<BhpanShareDelivery> shareDelivery(String share);
  Future<BhpanReceipt> execute(BhpanMutation request);

  // AnyShare 7.0.6.8 扩展能力
  Future<BhpanQuota> quota();
  Future<BhpanQuota> docLibQuota(String rootHandle);
  Future<BhpanRecycleRetention> recycleRetention();
  Future<BhpanRecycleListPage> recycleListPage(int start, int limit);
  Future<BhpanSearchResult> search(
    String keyword, {
    String? scopeFolder,
    int start = 0,
    int rows = 50,
  });
  Future<List<BhpanFileRevision>> fileRevisions(String fileHandle);
  Future<BhpanDownloadReceipt> downloadRevision({
    required String fileHandle,
    required String rev,
    required String destPath,
    required bool overwrite,
    required BhpanTransferTask transfer,
  });
  Future<BhpanReceipt> uploadWithPolicy({
    required String parent,
    required String path,
    required String name,
    required BhpanDupPolicy policy,
    BhpanTransferTask? transfer,
  });
  Future<BhpanReceipt> restoreWithPolicy(String item, BhpanDupPolicy policy);
  Future<BhpanReceipt> restoreRevision(String item, String rev);
}
