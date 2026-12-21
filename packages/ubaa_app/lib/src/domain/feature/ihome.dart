import 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        IhomeAppeal,
        IhomeConfig,
        IhomeNotice,
        IhomePage,
        IhomeQuery,
        IhomeReaction;

import '../common/route.dart';

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        IhomeAppeal,
        IhomeCategory,
        IhomeConfig,
        IhomeEntry,
        IhomeEvaluation,
        IhomeFilter,
        IhomeHistory,
        IhomeNotice,
        IhomePage,
        IhomeQuery,
        IhomeReaction,
        IhomeReply,
        IhomeScope;

const int ihomeFirstPage = 1;
const int ihomeDefaultLimit = 15;

class IhomeResult<T> {
  const IhomeResult(this.data, this.route);
  final T data;
  final ConnectionMode route;
}

/// iHome 使用独立类型化能力，入口仅位于校园服务，不加入首页自动请求。
abstract interface class IhomeService {
  Future<IhomeResult<IhomePage>> page(IhomeQuery query);
  Future<IhomeResult<IhomeAppeal>> detail(int id, {bool mine = false});
  Future<IhomeResult<IhomeConfig>> config();
  Future<IhomeResult<List<IhomeNotice>>> notices();
  Future<IhomeResult<IhomeNotice>> notice(int id);
  Future<IhomeResult<IhomeAppeal>> setReaction(
    int id,
    IhomeReaction reaction,
    bool enabled,
    ConnectionMode expectedRoute,
  );
}
