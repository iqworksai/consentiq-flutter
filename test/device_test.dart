import 'package:consentiq/src/device.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel(deviceChannel);

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test('asks Android whether it is in television mode', () async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return true;
    });
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(await isTelevision(), isTrue);
    expect(calls, ['isTelevision']);
  });

  test('false when the plugin fails or is missing', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    messenger.setMockMethodCallHandler(
        channel, (_) async => throw PlatformException(code: 'x'));
    expect(await isTelevision(), isFalse);
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    expect(await isTelevision(), isFalse);
  });

  test('false without asking on other platforms', () async {
    var asked = false;
    messenger.setMockMethodCallHandler(channel, (_) async {
      asked = true;
      return true;
    });
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    expect(await isTelevision(), isFalse);
    expect(asked, isFalse);
  });
}
