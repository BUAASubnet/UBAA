import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/bridge/support/mapping.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/ubaa_app.dart' show UbaaErrorMapper;
import 'package:ubaa_domain/ubaa_domain.dart';

const _core = 'crates/ubaa_core/src/';
const _bridge = 'crates/ubaa_flutter_bridge/src/';
final _rustName = RegExp(r'"([a-z][a-z0-9_]{0,63})"');
final _rustString = RegExp(r'"(?:[^"\\]|\\.)*"');

Iterable<String> _names(String text) =>
    _rustName.allMatches(text).map((value) => value[1]!);

String _section(String source, String from, String to) {
  final start = source.indexOf(from);
  final end = source.indexOf(to, start + from.length);
  if (start < 0 || end < 0) fail('缺少 Rust 定义：$from … $to');
  return source.substring(start, end);
}

// 只读调用实参，忽略字符串中的括号以及嵌套调用里的逗号。
Iterable<(List<String>, int)> _calls(String source, String names) sync* {
  final entry = RegExp('(?:$names)\\s*\\(');
  for (final candidate in entry.allMatches(source)) {
    final before = source.substring(0, candidate.start);
    if (before.endsWith('fn ') ||
        (before.isNotEmpty &&
            RegExp(r'[\w]').hasMatch(before[before.length - 1]))) {
      continue;
    }
    var depth = 0;
    var start = candidate.end;
    final args = <String>[];
    for (var offset = start; offset < source.length; offset++) {
      final string = _rustString.matchAsPrefix(source, offset);
      if (string != null) {
        offset = string.end - 1;
        continue;
      }
      final char = source[offset];
      if (depth == 0 && (char == ')' || char == ',')) {
        final part = source.substring(start, offset).trim();
        if (part.isNotEmpty) args.add(part);
        start = offset + 1;
        if (char == ')') {
          yield (args, candidate.start);
          break;
        }
      } else if ('([{'.contains(char)) {
        depth++;
      } else if (')]}'.contains(char)) {
        depth--;
      }
    }
  }
}

// 识别同一文件内的字符串常量和当前函数中的直接 let 绑定。
String? _reasonBinding(String source, String name, int offset) {
  if (!RegExp(r'^[A-Za-z_]\w*$').hasMatch(name)) return null;
  final before = source.substring(0, offset);
  final function = before.lastIndexOf(RegExp(r'\bfn\s+\w+\s*\('));
  if (function >= 0) {
    final local = RegExp(
      '\\blet\\s+$name(?:\\s*:[^;=]+)?\\s*=\\s*(${_rustString.pattern})\\s*;',
    ).allMatches(before.substring(function)).lastOrNull;
    if (local != null) return local[1];
  }
  final constant = RegExp(
    '\\bconst\\s+$name\\s*:[^;=]+?=\\s*(${_rustString.pattern})\\s*;',
  ).firstMatch(source);
  return constant?[1];
}

Iterable<String> _fixedArguments(
  String source,
  String calls,
  int index, {
  Set<String> forwarded = const {},
}) sync* {
  for (final (args, offset) in _calls(source, calls)) {
    if (args.length <= index) fail('无法读取诊断原因：$calls $args');
    final reason = args[index];
    final binding = _reasonBinding(source, reason, offset);
    if (binding == null && forwarded.contains(reason)) continue;
    final values = _names(binding ?? reason).toList();
    if (values.isEmpty) fail('请从 Rust 定义提取诊断原因：$calls $reason');
    yield* values;
  }
}

Set<String> _producedReasons(Map<String, String> sources) {
  return {
    for (final MapEntry(key: path, value: source) in sources.entries)
      ..._fixedArguments(
        source,
        r'with_diagnostic(?:_default)?|local_diagnostic',
        1,
        forwarded: switch (path) {
          '${_core}features/campus_scope.rs' ||
          '${_core}features/msa/mod.rs' ||
          '${_core}features/finance/parser.rs' ||
          '${_core}features/spoc/classroom.rs' ||
          '${_core}features/http.rs' ||
          '${_bridge}api/offline.rs' => {'reason'},
          '${_core}ports/reqwest_transport.rs' => {
            'diagnostic::classify(&error).as_str()',
          },
          _ => {},
        },
      ),
    for (final source in sources.values)
      ..._fixedArguments(source, 'require_direct_only_campus_route', 1),
    for (final MapEntry(key: path, value: source) in sources.entries)
      if (path.startsWith('${_core}features/finance/'))
        ..._fixedArguments(
          source,
          'failure',
          1,
          forwarded: {
            'amount_reason(field, "type_invalid")',
            'amount_reason(field, "format_invalid")',
            'amount_reason(field, "out_of_range")',
            'text_reason(key)',
          },
        ),
    ..._names(
      _section(
            sources['${_core}features/finance/parser.rs']!,
            'fn amount_reason',
            'pub(super) fn page',
          )
          .split('\n')
          .where((line) => line.contains('=>'))
          .map((line) => line.split('=>').last)
          .join('\n'),
    ),
    ..._names(
      _section(
            sources['${_core}features/finance/parser.rs']!,
            'fn text_reason',
            'fn text(value',
          )
          .split('\n')
          .where((line) => line.contains('=>'))
          .map((line) => line.split('=>').last)
          .join('\n'),
    ),
    for (final MapEntry(key: path, value: source) in sources.entries)
      if (path.startsWith('${_core}features/msa/') ||
          path == '${_core}features/spoc/classroom.rs') ...[
        ..._fixedArguments(source, 'changed', 1, forwarded: {'reason'}),
        ..._fixedArguments(
          source,
          'diagnose_changed',
          2,
          forwarded: {'http_reason', 'envelope_reason'},
        ),
      ],
    ..._fixedArguments(
      sources['${_core}features/msa/parse.rs']!,
      'text|string|int|unsigned|array|object|link',
      1,
      forwarded: {'reason'},
    ),
    ..._fixedArguments(
      sources['${_core}features/spoc/classroom.rs']!,
      'scalar',
      1,
    ),
    ..._fixedArguments(
      sources['${_core}features/spoc/classroom.rs']!,
      'read',
      3,
    ),
    ..._fixedArguments(
      sources['${_core}features/spoc/classroom.rs']!,
      'read',
      4,
    ),
    ..._names(
      _section(
        sources['${_core}features/spoc/classroom.rs']!,
        'let (message, reason)',
        'return Err(',
      ),
    ),
    ..._names(
      _section(
        sources['${_core}features/http.rs']!,
        'let (code, kind, retryable, reason, message)',
        'UbaaError::new(code, kind, retryable',
      ),
    ),
    ..._names(
      _section(
        sources['${_core}ports/reqwest_transport_diagnostic.rs']!,
        'impl FailureReason {',
        'pub(super) fn classify',
      ),
    ),
    ..._names(
      _section(
        sources['${_bridge}api/offline.rs']!,
        'let (code, kind, reason)',
        'let mut mapped =\n',
      ),
    ),
  };
}

Map<String, String> _readSources(Directory root) => {
  for (final subtree in [_core, '${_bridge}api/'])
    for (final entity in Directory.fromUri(
      root.uri.resolve(subtree),
    ).listSync(recursive: true).whereType<File>())
      if (entity.path.endsWith('.rs') &&
          !RegExp(
            r'(?:[/\\]tests[/\\]|[/\\]tests\.rs|_tests\.rs$)',
          ).hasMatch(entity.path))
        entity.uri.path.substring(root.uri.path.length): entity
            .readAsStringSync(),
};

Directory _root() {
  var directory = Directory.current.absolute;
  while (!File.fromUri(
    directory.uri.resolve('rust-toolchain.toml'),
  ).existsSync()) {
    if (directory.parent.path == directory.path) fail('找不到仓库根目录');
    directory = directory.parent;
  }
  return directory;
}

void main() {
  final root = _root();
  final sources = _readSources(root);
  final mapper = File.fromUri(
    root.uri.resolve('packages/ubaa_platform/lib/src/ui_error.dart'),
  ).readAsStringSync();
  final template = _section(
    mapper,
    '_diagnosticTemplate(\n',
    '_authTemplate(\n',
  );
  final specialized = {
    ...RegExp(
      r"'([a-z][a-z0-9_]*)'",
    ).allMatches(template).map((match) => match[1]!),
    if (template.contains('diagnostic?.isCacheBusy == true')) 'cache_busy',
  };
  test('所有 Rust 固定原因都由 Dart 模板或通用文案登记', () {
    final produced = _producedReasons(sources);
    expect(specialized.intersection(_genericReasons), isEmpty);
    final registered = {...specialized, ..._genericReasons};
    expect(
      produced.difference(registered).toList()..sort(),
      isEmpty,
      reason: produced.difference(registered).toList().join(' '),
    );
    expect(registered.difference(produced), isEmpty);
    for (final reason in produced) {
      final projected = bridgeMapError(
        BridgeError(
          code: BridgeErrorCode.parseError,
          kind: BridgeErrorKind.parse,
          retryable: false,
          message: '合成诊断',
          diagnosticJson: jsonEncode({
            'source': 'crates/ubaa_core/src/error/mod.rs:1',
            'reason': reason,
          }),
        ),
      );
      expect(
        UbaaErrorMapper.fromException(projected).diagnostic?.reason,
        reason,
      );
    }
    final auth = _section(
      sources['${_core}error/auth_diagnostic.rs']!,
      'impl AuthReason {',
      'pub struct AuthDiagnostic',
    );
    expect(
      _names(auth).toSet(),
      AuthFailureReason.values.map((value) => value.wireName).toSet(),
    );
  });
  test('把财务原因提为常量后登记集合不变', () {
    const path = '${_core}features/finance/parser.rs';
    final original = sources[path]!;
    final fixture = {
      ...sources,
      path:
          'const JSON_INVALID: &str = "json_invalid";\n'
          '${original.replaceFirst('failure(stage, "json_invalid")', 'failure(stage, JSON_INVALID)')}',
    };
    expect(_producedReasons(fixture), _producedReasons(sources));
  });

  test('局部变量转发的新原因仍需要登记', () {
    const path = '${_core}features/spoc/classroom.rs';
    final original = sources[path]!;
    const branch = """
    if sign.is_null() {
        let reason = "synthetic_signature_null";
        return Err(msa::changed(STAGE, reason));
    }
""";
    final fixture = {
      ...sources,
      path: original.replaceFirst(
        '    if !sign.is_object()',
        '$branch    if !sign.is_object()',
      ),
    };
    expect(_producedReasons(fixture).difference(_producedReasons(sources)), {
      'synthetic_signature_null',
    });
  });

  test('杭州专用路线限制从调用点提取固定原因', () {
    final fixture = {
      ...sources,
      '${_core}features/fixture_campus.rs':
          'require_direct_only_campus_route(runtime, "synthetic_campus_route", "合成提示")',
    };
    expect(_producedReasons(fixture).difference(_producedReasons(sources)), {
      'synthetic_campus_route',
    });
  });

  test('新增 Rust 原因而 Dart 未登记时集合检查报告缺项', () {
    final fixture = {...sources};
    fixture['${_core}error/fixture.rs'] =
        'error.with_diagnostic("parse", "synthetic_reason")';
    final missing = _producedReasons(
      fixture,
    ).difference({...specialized, ..._genericReasons});
    expect(missing, {'synthetic_reason'});
  });
}

// 这些固定原因沿用错误码的通用文案。with_json_field 生成的字段形状原因
// 统一沿用解析错误文案；认证原因由 _authTemplate 的穷尽枚举处理。
const _genericReasons = <String>{
  'account_mismatch',
  'address_unavailable',
  'amount_format_invalid',
  'amount_invalid',
  'amount_out_of_range',
  'amount_type_invalid',
  'api_code_shape',
  'api_final_target',
  'api_http_status',
  'api_json_invalid',
  'auth_final_target',
  'auth_hop_target',
  'auth_hops_exhausted',
  'auth_http_status',
  'authentication_required',
  'authority_check_failed',
  'bearer_session_required',
  'body',
  'broken_pipe',
  'builder',
  'business_code_invalid',
  'business_code_nonzero',
  'business_rejected',
  'business_session_required',
  'business_status_rejected',
  'cache_capacity_exceeded',
  'cache_corrupt',
  'cache_inactive',
  'cache_input_invalid',
  'cache_scope_changed',
  'cache_unavailable',
  'cache_version_unsupported',
  'campus_json_invalid',
  'captcha_required',
  'catalog_course_id',
  'catalog_period_end',
  'catalog_period_id',
  'catalog_period_lecturer',
  'catalog_period_room',
  'catalog_period_start',
  'catalog_period_status',
  'catalog_period_title',
  'catalog_shape',
  'catalog_teacher_name',
  'catalog_teachers_shape',
  'catalog_term_name',
  'catalog_title',
  'check_rejected',
  'client_closed',
  'confirmation_required',
  'connect',
  'connection_aborted',
  'connection_refused',
  'connection_reset',
  'content_missing',
  'content_shape_invalid',
  'control_already_claimed',
  'data_missing',
  'data_null',
  'data_type_invalid',
  'decode',
  'envelope_fields_invalid',
  'equivalent_write_pending',
  'ffxmmc_type_invalid',
  'field_type_invalid',
  'final_url_invalid',
  'final_url_unexpected',
  'gateway_session_required',
  'graduate_json_invalid',
  'gui_required',
  'hangzhou_webvpn_unverified',
  'http_client_error',
  'http_content_too_large',
  'http_request_timeout',
  'http_server_error',
  'http_status_invalid',
  'http_status_unexpected',
  'intent_expired',
  'invalid_input',
  'je_format_invalid',
  'je_out_of_range',
  'je_type_invalid',
  'json_invalid',
  'jump_status_invalid',
  'ktsl_url_shape',
  'ktsl_url_untrusted',
  'library_loans_json_invalid',
  'library_renew_rejected',
  'library_renew_rejected_with_message',
  'live_sources_missing',
  'local_rejected',
  'location_invalid',
  'location_missing',
  'login_http_status_invalid',
  'login_parameter_missing',
  'lrrq_type_invalid',
  'lsh_empty',
  'lsh_missing',
  'lsh_null',
  'lsh_type_invalid',
  'mapping_course_id',
  'mapping_course_id_duplicate',
  'mapping_final_target',
  'mapping_location_host',
  'mapping_location_path',
  'mapping_request_url',
  'mapping_status',
  'mapping_username_shape',
  'msa_token_missing',
  'native_reauth_rejected',
  'native_session_unavailable',
  'negative_integer',
  'network_revision_changed',
  'nian_type_invalid',
  'not_connected',
  'operation_conflict',
  'operation_not_attempted',
  'outcome_unknown',
  'page_incomplete',
  'page_overflow',
  'payload_invalid',
  'pinned_route_mismatch',
  'policy_invalid',
  'port_invalid',
  'portal_final_url_invalid',
  'portal_location_invalid',
  'portal_location_missing',
  'portal_login_required',
  'portal_status_invalid',
  'portal_target_missing',
  'query_target_unexpected',
  'record_duplicate',
  'record_type_invalid',
  'recovery_cancelled',
  'recovery_exhausted',
  'redirect',
  'redirect_invalid',
  'redirect_location_invalid',
  'redirect_location_missing',
  'redirect_location_untrusted',
  'redirect_location_unwrap',
  'redirect_origin_unexpected',
  'redirect_target_scheme',
  'redirect_unexpected',
  'replay_duration',
  'replay_resource_guid',
  'replay_sources_untrusted',
  'replay_time_offset',
  'replay_video_list_shape',
  'replay_video_type',
  'request',
  'response_challenge_unexpected',
  'response_shape_invalid',
  'response_target_mismatch',
  'response_too_large',
  'role_envelope_shape',
  'role_http_status',
  'route_revision_changed',
  'route_unverified',
  'rows_missing',
  'rows_null',
  'rows_type_invalid',
  'scan_incomplete',
  'scheme_invalid',
  'se_format_invalid',
  'se_out_of_range',
  'se_type_invalid',
  'session_end',
  'session_generation_changed',
  'session_required',
  'session_revision_changed',
  'session_start',
  'session_status',
  'session_title',
  'sfje_format_invalid',
  'sfje_out_of_range',
  'sfje_type_invalid',
  'shared_account_conflict',
  'shared_authority_revoked',
  'shared_generation_changed',
  'shared_transaction_incomplete',
  'signature_envelope_shape',
  'signature_field_empty',
  'signature_field_shape',
  'signature_field_unsafe',
  'signature_http_status',
  'signature_shape',
  'slbfb_type_invalid',
  'slide_content_json',
  'slide_content_shape',
  'slide_image_untrusted',
  'slide_image_url_invalid',
  'slide_offset_invalid',
  'slide_thumbnail_untrusted',
  'slides_list_shape',
  'status',
  'storage_unavailable',
  'storage_version_unsupported',
  'sub_list_day_shape',
  'sub_list_month_shape',
  'sub_list_shape',
  'sub_list_year_shape',
  'submit',
  'summary_answer',
  'summary_chapter_end',
  'summary_chapter_headline',
  'summary_chapter_start',
  'summary_chapter_text',
  'summary_chapters_shape',
  'summary_keyword_text',
  'summary_keywords_shape',
  'summary_list_shape',
  'summary_qa_shape',
  'summary_qa_start',
  'summary_question',
  'summary_text',
  'summary_type',
  'target_not_allowed',
  'target_path_unexpected',
  'telemetry_invalid_payload',
  'telemetry_payload_too_large',
  'timeout',
  'token_empty',
  'token_missing',
  'token_null',
  'token_type_invalid',
  'total_changed_or_page_oversized',
  'total_inconsistent',
  'total_invalid',
  'total_missing',
  'total_null',
  'total_out_of_range',
  'transcript_content_shape',
  'transcript_list_shape',
  'transcript_millis_range',
  'transcript_seconds_range',
  'transcript_seconds_shape',
  'transcript_text',
  'transport_unavailable',
  'unexpected_eof',
  'unknown',
  'unsupported_operation',
  'url_invalid',
  'webvpn_route_unexpected',
  'webvpn_url_invalid',
  'write_confirmation_pending',
  'yue_type_invalid',
  'zy_type_invalid',
};
