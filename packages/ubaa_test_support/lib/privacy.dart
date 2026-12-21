import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';

const acceptedPrivacyVersionKey =
    'flutter.ubaa.preferences.accepted_privacy_version';

PreferenceValues acceptedPrivacyPreferences() => MemoryPreferenceValues()
  ..write(acceptedPrivacyVersionKey, bundledPrivacyPolicy.version.toString());
