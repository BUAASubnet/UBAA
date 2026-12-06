import 'dart:async';

import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import 'backend.dart';

// 选退课刷新时逐阶段停住以观察中间帧。
class BoyaFeedbackBackend extends BoyaBackend {
  BoyaFeedbackBackend({super.state});
  final refreshedPages = <int>[];
  final refresh = Completer<void>();
  int refreshes = 0;
  bool failRefresh = false;

  @override
  Future<FeatureResult> loadFeatureQuery(
    FeatureId feature,
    FeatureQuery query,
  ) async {
    if (feature == FeatureId.bykc &&
        commitCalls > 0 &&
        query.view == FeatureQueryView.summary) {
      refreshes++;
      refreshedPages.add(query.page);
      await refresh.future;
      if (failRefresh) throw const BackendException(UbaaErrorCode.networkError);
    }
    return super.loadFeatureQuery(feature, query);
  }
}
