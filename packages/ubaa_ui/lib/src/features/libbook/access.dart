import '../../write_callbacks.dart';

/// 宿主提供的图书馆预约与取消能力。
final class LibbookDetailAccess {
  const LibbookDetailAccess({this.reserve, this.cancel});

  final LibbookReserveExecutor? reserve;
  final LibbookCancelExecutor? cancel;
}
