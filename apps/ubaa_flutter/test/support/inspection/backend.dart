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
    readScheduleToday: data.readScheduleToday,
    readScheduleTerms: data.readScheduleTerms,
    readScheduleWeeks: data.readScheduleWeeks,
    readScheduleWeek: data.readScheduleWeek,
    readExams: data.readExams,
    readExamTerms: data.readExamTerms,
    readGrades: data.readGrades,
    readSpocAssignments: data.readSpocAssignments,
    readSpocDetail: data.readSpocDetail,
    readJudgeSummaries: data.readJudgeSummaries,
    readJudgeDetail: data.readJudgeDetail,
    configure: (client) {
      final core = client.onFetchCoreSlot!;
      client.onFetchCoreSlot = (id, force, cancel) async {
        final feature = switch (id) {
          CoreSlotId.scheduleWeek ||
          CoreSlotId.scheduleWeeks ||
          CoreSlotId.scheduleTerms => FeatureId.schedule,
          CoreSlotId.grades => FeatureId.grades,
          CoreSlotId.exams => FeatureId.exam,
          _ => null,
        };
        if (feature != null) {
          await data._guardTypedRead(feature, id.name);
          if (state == 'empty') return client.defaultCoreValue(id);
        }
        return core(id, force, cancel);
      };
      final dynamicRead = client.onFetchDynamicSlot!;
      client.onFetchDynamicSlot = (key, force, cancel) async {
        final feature = switch (key) {
          BykcKey() => FeatureId.bykc,
          CgyyKey() => FeatureId.cgyy,
          ClassroomsKey() || ClassroomDetailKey() => FeatureId.classroom,
          ScheduleWeekKey() || ScheduleWeeksKey() => FeatureId.schedule,
          GradesTermKey() => FeatureId.grades,
          ExamArrangementKey() => FeatureId.exam,
          _ => null,
        };
        if (feature != null)
          await data._guardTypedRead(feature, key.runtimeType.toString());
        return dynamicRead(key, force, cancel);
      };
      client.onWrite = record;
      client.onPrepareSigninScan = () async => FakeSigninScanHandle(
        onCommit: (_) => record(WriteOperation.signinCommitScan),
      );
    },
  );
}
