import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/contracts/backend.dart';
import 'package:ubaa_app/src/write/cgyy_validation.dart';
import 'package:ubaa_app/src/write/ygdk_validation.dart';
import 'package:ubaa_app/ubaa_app.dart' show BridgeBackend;
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';

import '../support/bridge/recording_client.dart';

void main() {
  final fixture =
      jsonDecode(
            File(
              '../../fixtures/business_contracts/boundaries.json',
            ).readAsStringSync(),
          )
          as Map<String, dynamic>;

  final invalidInput = throwsA(
    isA<BackendException>().having(
      (error) => error.code,
      '错误码',
      UbaaErrorCode.invalidInput,
    ),
  );
  for (final (kind, label) in [
    ('photoBytes', '字节数'),
    ('photoNameScalars', '文件名'),
    ('photoMime', 'MIME'),
  ]) {
    test('应用提交和平台回调共用打卡照片的边界：$label', () async {
      for (final row in fixture[kind] as List) {
        final [value, allowed] = row as List;
        final photo = YgdkPhotoInput(
          bytes: Uint8List(kind == 'photoBytes' ? value as int : 1),
          fileName: kind == 'photoNameScalars' ? '图' * (value as int) : '样例',
          mimeType: kind == 'photoMime' ? value as String : 'image/jpeg',
        );
        final input = YgdkSubmitInput(
          action: const YgdkSubmitAction(
            classifyId: 1,
            itemId: 2,
            eligibility: ActionEligibility.allowed,
          ),
          startTime: '2026-11-01 08:00',
          endTime: '2026-11-01 08:01',
          shareToSquare: false,
          photo: photo,
        );
        final result = await CallbackPhotoPicker(
          pick: () async => photo,
        ).pickPhoto();
        if (allowed == true) {
          expect(
            result?.bytes.length,
            photo.bytes.length,
            reason: '$label $value',
          );
          expect(validateYgdkSubmitInput(input).photo.fileName, photo.fileName);
        } else {
          expect(result, isNull, reason: '$label $value');
          expect(() => validateYgdkSubmitInput(input), invalidInput);
        }
      }
    });
  }

  test('打卡起止时间按校园分钟格式、同日且顺序校验', () {
    for (final row in fixture['ygdkTime'] as List) {
      final [start as String, end as String, allowed as bool] = row as List;
      final input = YgdkSubmitInput(
        action: const YgdkSubmitAction(
          classifyId: 1,
          itemId: 2,
          eligibility: ActionEligibility.allowed,
        ),
        startTime: start,
        endTime: end,
        shareToSquare: false,
        photo: const YgdkPhotoInput(
          bytes: [1],
          fileName: '合成.jpg',
          mimeType: 'image/jpeg',
        ),
      );
      if (allowed) {
        final result = validateYgdkSubmitInput(input);
        expect((result.startTime, result.endTime), (start, end));
      } else {
        expect(() => validateYgdkSubmitInput(input), invalidInput);
      }
    }
  });

  test('北京研讨室仅接受同一目标的两个相邻时段', () {
    CgyyReserveAction slot(int time, {int site = 1, int room = 1}) =>
        CgyyReserveAction(
          venueSiteId: site,
          reservationDate: '2026-11-29',
          spaceId: room,
          timeId: time + 1,
          venueSpaceGroupId: null,
          timeOrdinal: time,
          eligibility: ActionEligibility.allowed,
        );
    CgyySubmitInput request(List<CgyyReserveAction> actions) => CgyySubmitInput(
      actions: actions,
      phone: '010-00000000',
      theme: '合成主题',
      purposeType: 1,
      joinerNum: 1,
      activityContent: '合成活动',
      joiners: '合成参与者',
      isPhilosophySocialSciences: false,
      isOffSchoolJoiner: false,
    );
    for (final count in [0, 1, 2, 3, 48, 49]) {
      final input = request([for (var i = 0; i < count; i++) slot(i)]);
      if (count == 1 || count == 2) {
        expect(validateCgyySubmitInput(input).actions.length, count);
      } else {
        expect(() => validateCgyySubmitInput(input), invalidInput);
      }
    }
    for (final next in [slot(0), slot(2), slot(1, site: 2), slot(1, room: 2)]) {
      final input = request([slot(0), next]);
      expect(() => validateCgyySubmitInput(input), invalidInput);
    }
  });

  test('Bridge 在线首号、次号和展示页号与分页合同一致', () async {
    final client = FixtureCharacterizationBridgeClient();
    final bridge = BridgeBackend(client);
    addTearDown(bridge.dispose);
    final views = {
      'cgyy': (FeatureId.cgyy, FeatureQueryView.cgyyOrders),
      'libbook': (FeatureId.libbook, FeatureQueryView.libbookBookings),
      'ygdk': (FeatureId.ygdk, FeatureQueryView.ygdkRecords),
      'bykc': (FeatureId.bykc, FeatureQueryView.summary),
    };
    for (final row in fixture['paging'] as List) {
      final [name as String, _, _, width as int, samples as List] = row as List;
      final view = views[name];
      if (view == null) continue;
      final (feature, queryView) = view;
      for (final [sent as int, displayed as int?] in samples.cast<List>()) {
        // 起点前一页由 Core 拒绝，界面中的默认查询会归到首屏。
        if (displayed == null) continue;
        final requested = displayed == 1 ? 0 : sent;
        client.calls.clear();
        final result = await bridge.loadFeatureQuery(
          feature,
          FeatureQuery(view: queryView, page: requested),
        );
        final call = switch (feature) {
          FeatureId.cgyy => 'cgyyOrders:page=$sent,size=$width',
          FeatureId.libbook => 'libbookBookings:page=$sent,limit=$width',
          FeatureId.ygdk => 'ygdkRecords:page=$sent,size=$width',
          FeatureId.bykc => 'bykcCourseCatalog:page=$sent,size=$width,all=true',
          _ => throw StateError('夹具中的功能没有分派'),
        };
        expect(client.calls, [call]);
        expect(
          (result.pagination?.page, result.pagination?.size),
          (displayed, width),
        );
      }
    }
  });

  test('课表标准节次保留全部起止时间，额外节次使用明确的来源', () {
    final times = scheduleSectionTimes(
      courses: const [],
      explicit: const [
        ScheduleSectionTime(1, '07:00', '07:45'),
        ScheduleSectionTime(15, '22:20', '23:00'),
      ],
    );
    final expected = fixture['scheduleSections'] as List;
    expect(times, hasLength(expected.length + 1));
    for (final (index, time) in times.indexed) {
      expect(time.section, index + 1);
      expect([
        time.start,
        time.end,
      ], index < expected.length ? expected[index] : ['22:20', '23:00']);
    }
  });

  test('SPOC 上传进度与 Core 对同一文件长度使用相同分片数', () {
    for (final row in fixture['spocChunks'] as List) {
      final [size as int, chunks as int] = row as List;
      final first = BhpanTransferProgress(
        phase: BhpanTransferPhase.uploading,
        bytes: 0,
        total: size,
      );
      final last = BhpanTransferProgress(
        phase: BhpanTransferPhase.uploading,
        bytes: size,
        total: size,
      );
      expect(first.spocChunk, (
        number: 1,
        totalChunks: chunks,
      ), reason: '$size');
      expect(last.spocChunk, (number: chunks, totalChunks: chunks));
    }
  });

  test('签到二维码和 Core 待办使用相同的闭区间边界', () {
    const course = SigninPresentation(
      courseId: 'synthetic-course',
      actionTarget: 'synthetic-target',
      classBeginTime: '12:00:00',
      classEndTime: '13:00:00',
      signStatus: 0,
    );
    for (final row in fixture['signinWindow'] as List) {
      final [time as String, open as bool] = row as List;
      final now = DateTime.parse('2026-11-29T${time}Z');
      expect(signinPhase(course, now).canOpenQr, open, reason: time);
    }
  });
}
