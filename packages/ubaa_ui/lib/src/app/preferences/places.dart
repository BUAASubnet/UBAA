import 'dart:async';
import '../../shared/place_memory.dart' show UiPlaceKeys;

void syncShellPlaces(
  Map<String, String> places,
  Map<String, String> nextPlaces, {
  required bool reset,
}) {
  if (!reset) return;
  places
    ..clear()
    ..addAll(nextPlaces);
}

void saveShellPlace(
  Map<String, String> places,
  Future<void> Function(String key, String value)? onSave,
  String key,
  String value,
) {
  if (!UiPlaceKeys.all.contains(key)) return;
  places[key] = value;
  if (onSave != null) unawaited(onSave(key, value).catchError((Object _) {}));
}
