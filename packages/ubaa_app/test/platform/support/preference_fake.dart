import 'package:ubaa_app/platform.dart';

class FakePreferences implements PreferenceValues {
  @override
  Future<Set<String>> keys() async => {};
  final values = <String, String>{};
  Object? failure;
  @override
  Future<String?> read(String key) async {
    if (failure case final error?) throw error;
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    if (failure case final error?) throw error;
    values[key] = value;
  }

  @override
  Future<void> remove(String key) async {
    if (failure case final error?) throw error;
    values.remove(key);
  }
}
