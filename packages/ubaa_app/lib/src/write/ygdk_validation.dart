import 'package:ubaa_domain/ubaa_domain.dart';

import '../bridge/bridge_exceptions.dart';

final RegExp _ygdkDateTimePattern = RegExp(
  r'^([0-9]{4})-([0-9]{2})-([0-9]{2}) ([0-9]{2}):([0-9]{2})$',
);

/// 校验并复制阳光打卡输入；除地点外不得规范化原始字段。
YgdkSubmitInput validateYgdkSubmitInput(YgdkSubmitInput input) {
  final start = _parseYgdkLocalDateTime(input.startTime);
  final end = _parseYgdkLocalDateTime(input.endTime);
  final photo = input.photo;
  if (!input.action.hasCanonicalTarget ||
      start == null ||
      end == null ||
      start.year != end.year ||
      start.month != end.month ||
      start.day != end.day ||
      end.minuteOfDay <= start.minuteOfDay ||
      photo.bytes.isEmpty ||
      photo.bytes.length > YgdkPhotoInput.maxBytes ||
      photo.bytes.any((value) => value < 0 || value > 255) ||
      !YgdkPhotoInput.isValidFileName(photo.fileName) ||
      !YgdkPhotoInput.isValidMimeType(photo.mimeType)) {
    throw const BackendException(UbaaErrorCode.invalidInput);
  }

  final normalizedPlace = input.place?.trim();
  return YgdkSubmitInput(
    action: input.action,
    startTime: input.startTime,
    endTime: input.endTime,
    place: normalizedPlace == null || normalizedPlace.isEmpty
        ? null
        : normalizedPlace,
    shareToSquare: input.shareToSquare,
    photo: YgdkPhotoInput(
      bytes: List<int>.unmodifiable(photo.bytes),
      fileName: photo.fileName,
      mimeType: photo.mimeType,
    ),
  );
}

({int year, int month, int day, int minuteOfDay})? _parseYgdkLocalDateTime(
  String value,
) {
  final match = _ygdkDateTimePattern.firstMatch(value);
  if (match == null) return null;
  final year = int.parse(match.group(1)!);
  final month = int.parse(match.group(2)!);
  final day = int.parse(match.group(3)!);
  final hour = int.parse(match.group(4)!);
  final minute = int.parse(match.group(5)!);
  final parsed = DateTime.utc(year, month, day, hour, minute);
  if (parsed.year != year ||
      parsed.month != month ||
      parsed.day != day ||
      parsed.hour != hour ||
      parsed.minute != minute) {
    return null;
  }
  return (
    year: year,
    month: month,
    day: day,
    minuteOfDay: hour * Duration.minutesPerHour + minute,
  );
}
