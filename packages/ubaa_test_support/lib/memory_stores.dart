import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';

final class MemoryCampusPreferenceStore implements CampusPreferenceStore {
  final _values = <String, CampusPreference>{};

  @override
  Future<CampusPreference> read(String account) async =>
      _values[account] ?? CampusPreference.auto;

  @override
  Future<void> write(String account, CampusPreference value) async {
    if (value == CampusPreference.auto) {
      return clearAccount(account);
    }
    _values[account] = value;
  }

  @override
  Future<void> clearAccount(String account) async => _values.remove(account);
}

final class MemoryGradeScoreStore implements GradeScoreStore {
  final _values = <(String, ConnectionMode, String), GradeScoreBaseline>{};

  Future<GradeScoreBaseline?> read(
    String account,
    ConnectionMode route, {
    String? term,
  }) async => term == null
      ? _values.entries
            .where((entry) => entry.key.$1 == account && entry.key.$2 == route)
            .lastOrNull
            ?.value
      : _values[(account, route, term)];

  Future<void> write(
    String account,
    ConnectionMode route,
    GradeScoreBaseline value,
  ) async {
    if (value.scores.isNotEmpty) {
      _values[(account, route, value.termCode)] = _freezeBaseline(value);
    }
  }

  @override
  Future<GradeScoreBaseline?> update(
    String account,
    ConnectionMode route,
    GradeScoreBaseline value,
  ) async {
    final key = (account, route, value.termCode);
    final previous = _values[key];
    if (value.scores.isNotEmpty) _values[key] = _freezeBaseline(value);
    return previous;
  }

  @override
  Future<void> clearAccount(String account) async {
    _values.removeWhere((key, _) => key.$1 == account);
  }
}

GradeScoreBaseline _freezeBaseline(GradeScoreBaseline value) =>
    GradeScoreBaseline(
      termCode: value.termCode,
      termName: value.termName,
      scores: List.unmodifiable(value.scores),
    );

final class MemoryYgdkReminderStore implements YgdkReminderStore {
  final _values = <String, YgdkReminderSettings>{};

  @override
  Future<YgdkReminderSettings> read(String key) async =>
      _values[key] ?? const YgdkReminderSettings();

  @override
  Future<void> write(String key, YgdkReminderSettings value) async {
    _values[key] = value;
  }

  @override
  Future<void> clearAccount(String key) async {
    _values.remove(key);
  }
}

final class MemoryBykcCourseFilterStore implements BykcCourseFilterStore {
  final _values = <String, BykcCourseFilters>{};

  @override
  Future<BykcCourseFilters?> read(String account) async => _values[account];

  @override
  Future<void> write(String account, BykcCourseFilters value) async {
    _values[account] = value;
  }

  @override
  Future<void> clearAccount(String account) async => _values.remove(account);
}

final class MemoryCgyyReservationDefaultsStore
    implements CgyyReservationDefaultsStore {
  final _values = <String, CgyyReservationDefaults>{};

  @override
  Future<CgyyReservationDefaults?> read(String account) async =>
      _values[account];

  @override
  Future<void> write(String account, CgyyReservationDefaults value) async {
    _values[account] = value;
  }

  @override
  Future<void> clearAccount(String account) async => _values.remove(account);
}

final class MemoryRecentFeatureStore implements RecentFeatureStore {
  final _values = <String, List<FeatureId>>{};

  @override
  Future<List<FeatureId>> read(String account) async =>
      _values[account] ?? const [];

  @override
  Future<void> write(String account, List<FeatureId> features) async {
    _values[account] = List.unmodifiable(features.toSet().take(4));
  }

  @override
  Future<void> clearAccount(String account) async => _values.remove(account);
}

PlacePreferenceStore memoryPlacePreferenceStore({
  required Set<String> allowedKeys,
  String scope = 'test',
}) => PlacePreferenceStore(
  scope: scope,
  allowedKeys: allowedKeys,
  values: MemoryPreferenceValues(),
);
