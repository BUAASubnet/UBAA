import 'dart:async';

import 'package:ubaa_domain/ubaa_domain.dart';

import 'backend.dart';

/// 显式内存写入验收；无FRB、账号、文件或网络调用。
class SportsWriteBackend extends SportsBackend {
  SportsWriteBackend(this.scenario);
  final String scenario;
  Completer<void>? commitGate;
  bool committed = false;

  @override
  Future<ActionResult> handleYgdkSubmit(YgdkSubmitInput input) async {
    prepared.add(input);
    commitCalls++;
    await commitGate?.future;
    if (scenario == 'upload-failure') {
      return const ActionResult(
        operation: WriteOperation.ygdkSubmit,
        success: false,
        message: '合成照片上传失败，未执行最终提交。',
      );
    }
    committed = true;
    recordVersion++;
    return const ActionResult(
      operation: WriteOperation.ygdkSubmit,
      success: true,
      message: '合成打卡已提交',
    );
  }

  @override
  Future<FeatureResult> loadFeatureQuery(
    FeatureId feature,
    FeatureQuery query,
  ) async {
    final original = await super.loadFeatureQuery(feature, query);
    if (!committed || query.view != FeatureQueryView.ygdkRecords) {
      return original;
    }
    return FeatureResult.success(
      resolvedRoute: ConnectionMode.direct,
      pagination: FeaturePagination(
        page: query.page <= 0 ? 1 : query.page,
        size: query.size <= 0 ? 20 : query.size,
        total: 4,
        hasMore: false,
      ),
      details: [
        const FeatureDetail(
          title: '合成新增运动记录',
          presentation: YgdkRecordPresentation(
            recordId: 41,
            itemId: 7,
            itemName: '合成新增运动记录',
            startTime: '2026-09-09 08:00',
            endTime: '2026-09-09 09:00',
            place: '合成操场',
            imageCount: 1,
            isOpen: false,
          ),
        ),
        ...original.details,
      ],
    );
  }
}
