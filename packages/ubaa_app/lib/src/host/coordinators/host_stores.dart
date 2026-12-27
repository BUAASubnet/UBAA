import 'package:ubaa_app/platform.dart';
import 'package:ubaa_app/ui.dart';

/// 宿主本地持久化存储集合，统一区分合成后端与真实环境存储。
final class HostStores {
  const HostStores({
    required this.owner,
    required this.place,
    required this.campus,
    required this.reminder,
    required this.systemCalendar,
    required this.bykcFilter,
    required this.cgyyDefaults,
    required this.recentFeature,
  });

  factory HostStores.resolve({
    required PreferenceValues preferences,
    required bool usePreferenceValues,
    required bool synthetic,
    YgdkReminderStore? reminder,
    SystemCalendarSyncStore? systemCalendar,
    BykcCourseFilterStore? bykcFilter,
    CgyyReservationDefaultsStore? cgyyDefaults,
    RecentFeatureStore? recentFeature,
  }) {
    final memoryValues = MemoryPreferenceValues();
    final placeValues = !usePreferenceValues && synthetic
        ? memoryValues
        : preferences;
    final storeValues = synthetic ? memoryValues : null;
    final scope = synthetic ? 'synthetic' : defaultConfigDirectory();
    return HostStores(
      owner: AccountPreferences<String>(
        scope: scope,
        kind: 'account_owner',
        values: preferences,
        decode: (value) => value as String,
        encode: (value) => value,
      ),
      place: PlacePreferenceStore(
        scope: scope,
        allowedKeys: UiPlaceKeys.all,
        values: placeValues,
      ),
      campus: PreferencesCampusPreferenceStore(
        scope: scope,
        values: placeValues,
      ),
      reminder:
          reminder ??
          PreferencesYgdkReminderStore(scope: scope, values: storeValues),
      systemCalendar:
          systemCalendar ??
          PreferencesSystemCalendarSyncStore(scope: scope, values: storeValues),
      bykcFilter:
          bykcFilter ??
          PreferencesBykcCourseFilterStore(scope: scope, values: storeValues),
      cgyyDefaults:
          cgyyDefaults ??
          PreferencesCgyyReservationDefaultsStore(
            scope: scope,
            values: storeValues,
          ),
      recentFeature:
          recentFeature ??
          PreferencesRecentFeatureStore(scope: scope, values: storeValues),
    );
  }

  final AccountPreferences<String> owner;
  final PlacePreferenceStore place;
  final CampusPreferenceStore campus;
  final YgdkReminderStore reminder;
  final SystemCalendarSyncStore systemCalendar;
  final BykcCourseFilterStore bykcFilter;
  final CgyyReservationDefaultsStore cgyyDefaults;
  final RecentFeatureStore recentFeature;
}
