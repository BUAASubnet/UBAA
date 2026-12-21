import 'package:flutter/foundation.dart';
import 'package:ubaa_app/src/session/app_session_writes.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

class LoanWrites implements AppSessionWrites {
  @override
  final offline = ValueNotifier(false);
  final sent = <Object>[];
  bool unknown = false;
  @override
  Future<ActionResult> libraryLoanRenew(
    LibraryLoanRenewRequest request, {
    ConnectionMode? expectedRoute,
  }) async {
    sent.add(request);
    if (unknown) throw StateError('不能显示的异常正文');
    return const ActionResult(
      operation: WriteOperation.libraryLoanRenew,
      success: true,
      message: '续借到合成日期',
    );
  }

  @override
  Future<ActionResult> bykcDeselectCourse(BykcDeselectAction action) async {
    sent.add(action.courseId);
    return const ActionResult(
      operation: WriteOperation.bykcDeselectCourse,
      success: true,
      message: '已退选',
    );
  }

  @override
  Future<T> trackWrite<T>(Future<T> action) => action;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('意外写入');
}
