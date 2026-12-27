import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'actions.dart';

/// 阳光打卡照片的内存输入；不得写入会话、日志或持久化配置。
@immutable
class YgdkPhotoInput {
  static const maxBytes = 10 * 1024 * 1024;

  static bool isValidFileName(String value) {
    final characters = value.runes;
    if (value != value.trim() ||
        value == '.' ||
        value == '..' ||
        characters.isEmpty ||
        characters.length > 128) {
      return false;
    }
    return !characters.any(
      (character) =>
          character == 0x2f ||
          character == 0x5c ||
          character == 0x22 ||
          character <= 0x1f ||
          (character >= 0x7f && character <= 0x9f),
    );
  }

  static bool isValidMimeType(String value) {
    if (value != value.trim() || !value.startsWith('image/')) return false;
    final subtype = value.substring('image/'.length);
    return subtype.isNotEmpty && subtype.codeUnits.every(_isHttpTokenCodeUnit);
  }

  static bool _isHttpTokenCodeUnit(int value) =>
      (value >= 0x30 && value <= 0x39) ||
      (value >= 0x41 && value <= 0x5a) ||
      (value >= 0x61 && value <= 0x7a) ||
      const <int>{
        0x21,
        0x23,
        0x24,
        0x25,
        0x26,
        0x27,
        0x2a,
        0x2b,
        0x2d,
        0x2e,
        0x5e,
        0x5f,
        0x60,
        0x7c,
        0x7e,
      }.contains(value);

  const YgdkPhotoInput({
    required this.bytes,
    required this.fileName,
    required this.mimeType,
  });

  final List<int> bytes;
  final String fileName;
  final String mimeType;
}

typedef PhotoAttachmentInput = YgdkPhotoInput;

/// 阳光打卡 typed 提交参数。所有字段均只在一次写意图生命周期内存在。
@immutable
class YgdkSubmitInput {
  const YgdkSubmitInput({
    required this.action,
    required this.startTime,
    required this.endTime,
    this.place,
    required this.shareToSquare,
    required this.photo,
  });

  /// 只能来自当次读取结果的 Core typed action。
  final YgdkSubmitAction action;
  final String startTime;
  final String endTime;
  final String? place;
  final bool shareToSquare;
  final YgdkPhotoInput photo;
}

/// 研讨室预约 typed 提交参数；目标只能来自读取结果的 [actions]。
///
/// 站点、日期、空间和时段不再提供 primitive 覆盖入口；验证码材料
/// 仍由 Core/受控挑战流程持有。
@immutable
class CgyySubmitInput {
  static const maxSelections = 2;

  const CgyySubmitInput({
    required this.actions,
    required this.phone,
    required this.theme,
    required this.purposeType,
    required this.joinerNum,
    required this.activityContent,
    required this.joiners,
    required this.isPhilosophySocialSciences,
    required this.isOffSchoolJoiner,
  });

  final List<CgyyReserveAction> actions;
  final String phone;
  final String theme;
  final int purposeType;
  final int joinerNum;
  final String activityContent;
  final String joiners;
  final bool isPhilosophySocialSciences;
  final bool isOffSchoolJoiner;
}

/// 上一次研讨室预约填写内容，仅作表单默认值，不含时段与学校写入资格。
final class CgyyReservationDefaults {
  const CgyyReservationDefaults({
    this.phone = '',
    this.theme = '',
    this.purposeType,
    this.joinerNum = '',
    this.activityContent = '',
    this.joiners = '',
    this.isPhilosophySocialSciences = false,
    this.isOffSchoolJoiner = false,
  });
  final String phone, theme, joinerNum, activityContent, joiners;
  final int? purposeType;
  final bool isPhilosophySocialSciences, isOffSchoolJoiner;
}

/// 杭州空间预约滑块验证码：图片供用户拖动，challengeId 只用于本次预约。
@immutable
class HangzhouCgyyCaptcha {
  const HangzhouCgyyCaptcha({
    required this.challengeId,
    required this.originalImage,
    required this.jigsawImage,
  });

  final String challengeId;
  final Uint8List originalImage;
  final Uint8List jigsawImage;

  @override
  String toString() => 'HangzhouCgyyCaptcha([REDACTED])';
}

/// 杭州空间预约提交参数：目标来自读取结果的 [actions]；滑块位移由用户
/// 亲手拖动，[tapX]/[tapY] 是用户点击“提交”时的真实屏幕坐标。
@immutable
class HangzhouCgyySubmitInput {
  static const maxSelections = 48;

  const HangzhouCgyySubmitInput({
    required this.actions,
    required this.phone,
    required this.challengeId,
    required this.sliderOffsetX,
    required this.tapX,
    required this.tapY,
  });

  final List<CgyyReserveAction> actions;
  final String phone;
  final String challengeId;

  /// 拼图在 310 像素宽原图坐标系中的水平位移。
  final double sliderOffsetX;
  final int tapX;
  final int tapY;

  @override
  String toString() => 'HangzhouCgyySubmitInput([REDACTED])';
}
