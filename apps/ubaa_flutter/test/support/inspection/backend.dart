import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_flutter/main.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../feature_adapter.dart';

part 'inspection.dart';
part 'inspection_academic.dart';
part 'app.dart';

FakeBridgeAdapter createInspectionAdapter({
  String state = 'normal',
  Set<FeatureId>? failingReads,
  Future<void> Function()? beforeRead,
}) {
  final data = _InspectionData(state, failingReads, beforeRead);
  Future<ActionResult> record(WriteOperation operation) async {
    data.committedOperations.add(operation);
    if (operation == WriteOperation.bykcSelectCourse) data.bykcSelected = true;
    if (operation == WriteOperation.bykcDeselectCourse) {
      data.bykcSelected = false;
    }
    return ActionResult(
      operation: operation,
      success: true,
      message: '${operation.title}结果已提交',
    );
  }

  return featureAdapter(
    mutationSeq: 0,
    read: data.read,
    readExams: data.readExams,
    readExamTerms: data.readExamTerms,
    readGrades: data.readGrades,
    readSpocAssignments: data.readSpocAssignments,
    readSpocDetail: data.readSpocDetail,
    readJudgeSummaries: data.readJudgeSummaries,
    readJudgeDetail: data.readJudgeDetail,
    configure: (client) {
      client.onWrite = record;
      client.onPrepareSigninScan = () async => FakeSigninScanHandle(
        onCommit: (_) => record(WriteOperation.signinCommitScan),
      );
    },
  );
}
