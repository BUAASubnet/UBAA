import 'dart:async';

import 'package:test/test.dart';
import 'package:ubaa_app/domain.dart'
    show
        ErrorDiagnostic,
        FeatureId,
        UbaaErrorCode,
        UbaaErrorKind,
        UiErrorAction;
import 'package:ubaa_app/platform.dart';

void main() {
  group('UiErrorMapper', () {
    test('权限问题提示前往系统设置，功能名只取目录中的值', () {
      final issue = mapExceptionToUiError(
        const PlatformCapabilityException(
          PlatformPermission.camera,
          PlatformPermissionStatus.denied,
        ),
      );
      expect(issue.action, UiErrorAction.settings);
      expect(issue.message, contains('相机'));
      expect(
        mapCoreError(
          code: UbaaErrorCode.timeout,
          feature: FeatureId.grades,
        ).title,
        contains('成绩'),
      );
      expect(
        mapCoreErrorJson({'code': 'timeout', 'feature': 'PRIVATE'}).title,
        isNot(contains('PRIVATE')),
      );
    });
    test('图书馆 WebVPN 路线拒绝给出切换提示', () {
      final error = const UiErrorMapper().fromCore(
        CoreErrorPayload(
          code: UbaaErrorCode.permissionDenied,
          diagnostic: ErrorDiagnostic.parse(
            '{"source":"crates/ubaa_core/src/facade/routing.rs:1","stage":"route","reason":"library_webvpn_unsupported"}',
          ),
        ),
      );
      expect(error.message, '图书馆借阅暂不支持 WebVPN，请切换为自动或直连');
    });
    test('续借复核与业务拒绝按原因显示提示', () {
      for (final (code, stage, reason, title, message) in [
        (
          UbaaErrorCode.invalidInput,
          'preflight',
          'library_renew_unavailable',
          '当前不可续借',
          '这本书当前不可续借，请刷新后查看借阅记录',
        ),
        (
          UbaaErrorCode.operationConflict,
          'preflight',
          'library_renew_changed',
          '续借目标已变化',
          '续借目标已变化，请刷新后重试',
        ),
        (
          UbaaErrorCode.businessRejected,
          'response',
          'library_renew_rejected_with_message',
          '暂未到续借时间',
          '尚未进入续借窗口，请稍后再试',
        ),
      ]) {
        final error = const UiErrorMapper().fromCore(
          CoreErrorPayload(
            code: code,
            diagnostic: ErrorDiagnostic.parse(
              '{"source":"crates/ubaa_core/src/features/campus/library_loans.rs:1","stage":"$stage","reason":"$reason"}',
            ),
          ),
        );
        expect(error.title, title);
        expect(error.message, message);
      }
    });
    test('映射 Core 错误码并使用安全中文文案', () {
      final error = mapCoreError(
        code: UbaaErrorCode.invalidCredentials,
        kind: UbaaErrorKind.authentication,
        retryable: false,
        message: 'upstream password=secret',
      );

      expect(error.code, UbaaErrorCode.invalidCredentials);
      expect(error.retryable, isFalse);
      expect(error.title, '登录失败');
      expect(error.message, '账号或密码不正确');
      expect(error.message, isNot(contains('secret')));
      expect(error.technicalDetail, isNull);
    });

    test('上游响应不匹配使用中性提示', () {
      final error = mapCoreError(
        code: UbaaErrorCode.upstreamChanged,
        kind: UbaaErrorKind.upstream,
        retryable: false,
        message: 'ignored upstream detail',
      );

      expect(error.title, '暂时无法完成操作');
      expect(error.message, '学校返回的数据格式有变化，请通过错误详情反馈本次问题');
      expect(error.actionLabel, isNull);
      expect(error.retryable, isFalse);
    });

    test('图书馆非预约时段保留安全文案并允许重试', () {
      final error = const UiErrorMapper().fromCore(
        CoreErrorPayload(
          code: UbaaErrorCode.businessUnavailable,
          kind: UbaaErrorKind.upstream,
          retryable: true,
          diagnostic: ErrorDiagnostic.parse(
            '{"source":"crates/ubaa_core/src/features/libbook/parser.rs:96",'
            '"stage":"response","reason":"outside_reservation_hours"}',
          ),
        ),
      );

      expect(error.code, UbaaErrorCode.businessUnavailable);
      expect(error.title, '预约暂不可用');
      expect(error.message, '当前无法预约，请稍后刷新');
      expect(error.actionLabel, '重试');
      expect(error.retryable, isTrue);
    });

    test('iHome 未同意用户须知 414 提示先阅读并同意', () {
      final error = const UiErrorMapper().fromCore(
        CoreErrorPayload(
          code: UbaaErrorCode.businessRejected,
          kind: UbaaErrorKind.upstream,
          retryable: false,
          diagnostic: ErrorDiagnostic.parse(
            '{"source":"crates/ubaa_core/src/features/ihome/mod.rs:128",'
            '"stage":"response","reason":"ihome_not_activated","status":414}',
          ),
        ),
      );

      expect(error.code, UbaaErrorCode.businessRejected);
      expect(error.title, '需先同意 iHome 用户须知');
      expect(error.message, '请先阅读并同意 iHome 用户须知后继续使用');
      expect(error.actionLabel, isNull);
      expect(error.retryable, isFalse);
    });

    test('云打印服务不可用与图书馆预约时段使用不同的恢复建议', () {
      final error = mapCoreError(code: UbaaErrorCode.businessUnavailable);
      expect(error.code, UbaaErrorCode.businessUnavailable);
      expect(error.title, '学校服务暂不可用');
      expect(error.message, '学校当前未开放或暂时无法使用此服务，请稍后重试');
      expect(error.retryable, isTrue);
    });

    test('学校上游可用性错误使用清晰归因文案与 isUpstreamServiceIssue 标记', () {
      final network = mapCoreError(code: UbaaErrorCode.networkError);
      expect(network.title, '无法连接学校服务');
      expect(network.message, '请检查网络或校园网连接后重试');
      expect(network.actionLabel, '重试');
      expect(network.isUpstreamServiceIssue, isTrue);

      final timeout = mapCoreError(code: UbaaErrorCode.timeout);
      expect(timeout.title, '学校系统响应超时');
      expect(timeout.message, '学校服务响应较慢，可能是高峰期拥堵或维护，请稍后重试');
      expect(timeout.actionLabel, '重试');
      expect(timeout.isUpstreamServiceIssue, isTrue);

      final unavailable = mapCoreError(code: UbaaErrorCode.upstreamUnavailable);
      expect(unavailable.title, '学校服务暂不可用');
      expect(unavailable.message, '学校对应系统暂时无法访问或正在维护，请稍后重试');
      expect(unavailable.actionLabel, '重试');
      expect(unavailable.isUpstreamServiceIssue, isTrue);

      final cacheBusy = const UiErrorMapper().fromCore(
        CoreErrorPayload(
          code: UbaaErrorCode.timeout,
          kind: UbaaErrorKind.internal,
          diagnostic: ErrorDiagnostic.parse(
            '{"source":"crates/ubaa_core/src/cache.rs:1","stage":"cache","reason":"cache_busy"}',
          ),
        ),
      );
      expect(cacheBusy.title, '本机缓存暂时繁忙');
      expect(cacheBusy.isUpstreamServiceIssue, isFalse);

      for (final code in [
        UbaaErrorCode.timeout,
        UbaaErrorCode.networkError,
        UbaaErrorCode.upstreamUnavailable,
        UbaaErrorCode.businessUnavailable,
      ]) {
        expect(
          mapCoreError(
            code: code,
            kind: UbaaErrorKind.internal,
          ).isUpstreamServiceIssue,
          isFalse,
          reason: '${code.name} with kind=internal should not be upstream',
        );
      }

      for (final reason in [
        'bind_id_missing',
        'mapping_unbound_page',
        'outside_reservation_hours',
      ]) {
        final specific = const UiErrorMapper().fromCore(
          CoreErrorPayload(
            code: UbaaErrorCode.businessUnavailable,
            kind: UbaaErrorKind.upstream,
            diagnostic: ErrorDiagnostic.parse(
              '{"source":"crates/ubaa_core/src/features/test.rs:1","stage":"response","reason":"$reason"}',
            ),
          ),
        );
        expect(
          specific.isUpstreamServiceIssue,
          isFalse,
          reason: 'businessUnavailable/$reason should not be generic outage',
        );
      }

      for (final code in [
        UbaaErrorCode.upstreamChanged,
        UbaaErrorCode.parseError,
        UbaaErrorCode.internalError,
        UbaaErrorCode.outcomeUnknown,
        UbaaErrorCode.authenticationRequired,
        UbaaErrorCode.invalidCredentials,
        UbaaErrorCode.permissionDenied,
        UbaaErrorCode.businessRejected,
        UbaaErrorCode.invalidInput,
        UbaaErrorCode.unsupported,
        UbaaErrorCode.updateRequired,
      ]) {
        expect(
          mapCoreError(code: code).isUpstreamServiceIssue,
          isFalse,
          reason: '${code.name} should not be upstream service issue',
        );
      }
    });

    test('结果未知缺少重试标记时仍默认禁止重试', () {
      final error = mapCoreError(code: UbaaErrorCode.outcomeUnknown);

      expect(error.code, UbaaErrorCode.outcomeUnknown);
      expect(error.retryable, isFalse);
      expect(error.actionLabel, '刷新状态');
    });

    test('历史 schema-v8 envelope 仍可读取嵌套 error', () {
      final error = mapCoreErrorJson({
        'schemaVersion': 8,
        'ok': false,
        'error': {
          'code': 'timeout',
          'kind': 'network',
          'retryable': true,
          'message': 'GET https://secret.example',
        },
      });

      expect(error.code, UbaaErrorCode.timeout);
      expect(error.retryable, isTrue);
      expect(error.actionLabel, '重试');
    });

    test('历史 schema-v3 error envelope 保持安全兼容', () {
      final error = mapCoreErrorJson({
        'schemaVersion': 3,
        'ok': false,
        'error': {'code': 'timeout', 'kind': 'network', 'retryable': true},
      });

      expect(error.code, UbaaErrorCode.timeout);
      expect(error.retryable, isTrue);
    });

    test('未知或畸形载荷归约为内部错误', () {
      final error = mapCoreErrorJson(const {'unexpected': 'value'});

      expect(error.code, UbaaErrorCode.internalError);
      expect(error.message, '出现异常，请稍后重试');
    });

    test('平台超时和网络异常映射为可重试错误', () {
      final mapper = UiErrorMapper();
      final timeout = mapper.fromException(TimeoutException('timed out'));
      final network = mapper.fromException(_FakeSocketException());

      expect(timeout.code, UbaaErrorCode.timeout);
      expect(network.code, UbaaErrorCode.networkError);
      expect(timeout.retryable, isTrue);
      expect(network.retryable, isTrue);
    });

    test('不保留原始错误文本，且 issue id 有界', () {
      final error = mapCoreError(
        code: UbaaErrorCode.internalError,
        message: 'safe diagnostic',
        issueId: 'issue_123',
      );
      final rejected = mapCoreError(
        code: UbaaErrorCode.internalError,
        message: 'token=secret',
        issueId: 'not safe!',
      );

      expect(error.technicalDetail, isNull);
      expect(error.issueId, 'issue_123');
      expect(rejected.technicalDetail, isNull);
      expect(rejected.issueId, isNull);
    });

    test('wire 投影不包含诊断字段', () {
      final error = mapCoreError(
        code: UbaaErrorCode.networkError,
        message: 'safe diagnostic',
        issueId: 'issue_1',
      );

      expect(uiErrorToJson(error), <String, Object?>{
        'code': 'network_error',
        'retryable': true,
        'message': '请检查网络或校园网连接后重试',
        'issueId': 'issue_1',
        'kind': 'network',
      });
    });

    test('校园网限制与禁止访问文案不再提示手动切换或核对连接方式', () {
      final campus = const UiErrorMapper().fromCore(
        CoreErrorPayload(
          code: UbaaErrorCode.networkError,
          kind: UbaaErrorKind.network,
          diagnostic: ErrorDiagnostic.parse(
            '{"source":"crates/ubaa_core/src/error/mod.rs:152","stage":"network","reason":"campus_network_required"}',
          ),
        ),
      );
      expect(campus.message, '请连接校园网或在可用网络环境下重试');
      expect(campus.message, isNot(contains('WebVPN')));

      final forbidden = const UiErrorMapper().fromCore(
        CoreErrorPayload(
          code: UbaaErrorCode.permissionDenied,
          kind: UbaaErrorKind.upstream,
          diagnostic: ErrorDiagnostic.parse(
            '{"source":"crates/ubaa_core/src/features/http.rs:261","stage":"response","reason":"http_forbidden"}',
          ),
        ),
      );
      expect(forbidden.message, '若仍无法访问，请通过错误详情反馈本次问题');
      expect(forbidden.message, isNot(contains('核对当前连接方式')));

      final meterUnauthorized = const UiErrorMapper().fromCore(
        CoreErrorPayload(
          code: UbaaErrorCode.permissionDenied,
          kind: UbaaErrorKind.upstream,
          diagnostic: ErrorDiagnostic.parse(
            '{"source":"crates/ubaa_core/src/features/dormitory.rs:233","stage":"meter","reason":"http_unauthorized","status":401}',
          ),
        ),
      );
      expect(meterUnauthorized.title, '学校服务拒绝访问');
      expect(meterUnauthorized.message, '若仍无法访问，请通过错误详情反馈本次问题');
    });
  });
}

class _FakeSocketException implements Exception {
  @override
  String toString() => 'SocketException(token=secret)';
}
