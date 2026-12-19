import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

/// 宿主本地持久化存储集合，统一区分合成后端与真实环境存储。
final class HostStores {
  const HostStores({
    required this.owner,
    required this.place,
    required this.campus,
    required this.reminder,
    this.study,
    required this.bykcFilter,
    required this.cgyyDefaults,
    required this.recentFeature,
  });

  factory HostStores.resolve({
    required PreferenceValues preferences,
    required bool usePreferenceValues,
    required bool synthetic,
    YgdkReminderStore? reminder,
    BykcCourseFilterStore? bykcFilter,
    CgyyReservationDefaultsStore? cgyyDefaults,
    RecentFeatureStore? recentFeature,
  }) {
    final memoryPreferences = !usePreferenceValues && synthetic;
    final scope = synthetic ? 'synthetic' : defaultConfigDirectory();
    return HostStores(
      owner: AccountPreferences<String>(
        scope: scope,
        kind: 'account_owner',
        values: preferences,
        decode: (value) => value as String,
        encode: (value) => value,
      ),
      place: memoryPreferences
          ? PlacePreferenceStore.memory(allowedKeys: UiPlaceKeys.all)
          : PlacePreferenceStore(
              scope: scope,
              allowedKeys: UiPlaceKeys.all,
              values: preferences,
            ),
      campus: memoryPreferences
          ? MemoryCampusPreferenceStore()
          : PreferencesCampusPreferenceStore(scope: scope, values: preferences),
      study: StudyReminderStore(
        scope: scope,
        values: preferences,
        system: synthetic ? false : null,
      ),
      reminder:
          reminder ??
          (synthetic
              ? MemoryYgdkReminderStore()
              : PreferencesYgdkReminderStore(scope: defaultConfigDirectory())),
      bykcFilter:
          bykcFilter ??
          (synthetic
              ? MemoryBykcCourseFilterStore()
              : PreferencesBykcCourseFilterStore(
                  scope: defaultConfigDirectory(),
                )),
      cgyyDefaults:
          cgyyDefaults ??
          (synthetic
              ? MemoryCgyyReservationDefaultsStore()
              : PreferencesCgyyReservationDefaultsStore(
                  scope: defaultConfigDirectory(),
                )),
      recentFeature:
          recentFeature ??
          (synthetic
              ? MemoryRecentFeatureStore()
              : PreferencesRecentFeatureStore(scope: defaultConfigDirectory())),
    );
  }

  final AccountPreferences<String> owner;
  final PlacePreferenceStore place;
  final CampusPreferenceStore campus;
  final YgdkReminderStore reminder;
  final StudyReminderStore? study;
  final BykcCourseFilterStore bykcFilter;
  final CgyyReservationDefaultsStore cgyyDefaults;
  final RecentFeatureStore recentFeature;
}
