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
  Future<ReadResult<BhpanPage>> read(BhpanRead query);
  Future<BhpanSize> size(String item);
  Future<String> suggestName(String parent, String name);
  Future<List<BhpanShare>> shares({String? item});
  Future<BhpanShareDelivery> shareDelivery(String share);
  Future<BhpanReceipt> execute(BhpanMutation request);
}
