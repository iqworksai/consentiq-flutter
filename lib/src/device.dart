import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const String deviceChannel = 'ai.iqworks.consentiq/device';

/// Whether Android reports television mode (Android TV, Google TV, Fire TV).
/// False on every other platform, and when the plugin cannot answer.
Future<bool> isTelevision({
  MethodChannel channel = const MethodChannel(deviceChannel),
}) async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;
  try {
    // A channel nobody answers, as in an app's widget test, must not hold
    // the form.
    return await channel
            .invokeMethod<bool>('isTelevision')
            .timeout(const Duration(seconds: 2), onTimeout: () => false) ??
        false;
  } catch (_) {
    return false;
  }
}
