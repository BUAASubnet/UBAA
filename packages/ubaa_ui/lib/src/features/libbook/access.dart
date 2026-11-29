import '../../write_callbacks.dart';

/// 宿主提供的图书馆预约与取消能力。
final class LibbookDetailAccess {
  const LibbookDetailAccess({this.prepareReserve, this.prepareCancel});

  final LibbookReservePreparer? prepareReserve;
  final LibbookCancelPreparer? prepareCancel;
}
