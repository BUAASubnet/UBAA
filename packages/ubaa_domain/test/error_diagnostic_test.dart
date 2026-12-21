import 'dart:convert';

import 'package:test/test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

void main() {
  test('诊断来源接受工具源码位置，拒绝目录穿越和主机路径', () {
    ErrorDiagnostic? parse(String source) =>
        ErrorDiagnostic.parse(jsonEncode({'source': source}));

    expect(parse('tools/bhpan_publish/src/main.rs:42'), isNotNull);
    expect(parse('tools/core_live/src/steps.rs:10'), isNotNull);
    expect(parse('tools/core_live/src/../steps.rs:10'), isNull);
    expect(
      parse(
        '/'
        'Users/demo/tools/core_live/src/steps.rs:10',
      ),
      isNull,
    );
  });
}
