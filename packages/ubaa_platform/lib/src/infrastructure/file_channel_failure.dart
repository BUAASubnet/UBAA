import 'package:flutter/services.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../ui_error.dart';

bool fileCapabilityUnavailable(Object error) =>
    error is MissingPluginException ||
    error is PlatformException &&
        (error.code == 'unavailable' || error.code == 'unsupported');

Future<T> withAgendaFileCapability<T>(Future<T> result) async {
  try {
    return await result;
  } on Object catch (error) {
    if (fileCapabilityUnavailable(error)) {
      throw const UiErrorMapper().fromCore(
        CoreErrorPayload(code: UbaaErrorCode.unsupported.wireName),
      );
    }
    rethrow;
  }
}
