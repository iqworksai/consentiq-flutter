import 'dart:convert';
import 'dart:io';

import 'package:consentiq/src/attestation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'fixtures.dart';

const String testPageToken = '11111111-1111-4111-8111-111111111111';
const String testNoticePath =
    '/api/public/privacy/33333333-3333-4333-8333-333333333333'
    '?notice=44444444-4444-4444-8444-444444444444';
const String requiredItemId = '22222222-2222-4222-8222-222222222222';
const String optionalItemId = '66666666-6666-4666-8666-666666666666';

final String _consentPointSource =
    File('test/fixtures/consent_point.json').readAsStringSync();

/// A real consent-point answer from a server that predates `branding.fields`,
/// changed by [edit].
Map<String, dynamic> consentPointJson([
  void Function(Map<String, dynamic> json)? edit,
]) {
  final json = jsonDecode(_consentPointSource) as Map<String, dynamic>;
  edit?.call(json);
  return json;
}

Map<String, dynamic> presentationOf(Map<String, dynamic> json) =>
    (json['branding'] as Map<String, dynamic>)['presentation']
        as Map<String, dynamic>;

const Map<String, Object?> recordedBody = {
  'success': true,
  'consentId': 'pc-1',
  'proofHash': 'proof-1',
  'consent': {'id': 'pc-1'},
};

/// Serves the consent page and answers each collect in turn; the last answer
/// repeats.
class PageServer {
  PageServer({
    Map<String, dynamic>? page,
    this.pageStatus = 200,
    List<http.Response Function()>? collect,
    this.throwOnCollect = false,
    this.echoLanguage = false,
    this.beforeCollect,
  })  : page = page ?? consentPointJson(),
        _collect = collect ?? [() => jsonResponse(recordedBody, 200)];

  final Map<String, dynamic> page;
  final int pageStatus;
  final bool throwOnCollect;

  /// Runs while a collect is in flight, before it is answered.
  final Future<void> Function()? beforeCollect;

  /// Answers in the language asked for when the page offers it, else in
  /// English, as the server does.
  final bool echoLanguage;
  final List<http.Response Function()> _collect;
  final List<RecordedRequest> requests = [];

  List<RecordedRequest> get collects => requests
      .where((r) => r.request.url.path == '/api/public/collect')
      .toList();

  http.Client get client => MockClient((request) async {
        requests.add(RecordedRequest(request, request.body));
        final path = request.url.path;
        if (path.startsWith('/api/public/consent-point/')) {
          if (!echoLanguage) return jsonResponse(page, pageStatus);
          final asked = request.url.queryParameters['lang'];
          final offered = (page['languages'] as List)
              .any((l) => (l as Map)['code'] == asked);
          return jsonResponse(
            {...page, 'lang': offered ? asked : 'en'},
            pageStatus,
          );
        }
        if (path == '/api/public/collect' && request.method == 'POST') {
          await beforeCollect?.call();
          if (throwOnCollect) throw http.ClientException('offline');
          final index = (collects.length - 1).clamp(0, _collect.length - 1);
          return _collect[index]();
        }
        return http.Response('{"error":"Not found"}', 404);
      });
}

http.Response problem(int status, String errorCode, [String? field]) =>
    jsonResponse({
      'type': 'about:blank',
      'status': status,
      'detail': 'Refused',
      'success': false,
      'error': 'Refused',
      'errorCode': errorCode,
      if (field != null) 'field': field,
    }, status);

/// Answers the attestation channel as Play Integrity would, recording the
/// body each token was asked for.
List<String> mockPlayIntegrity() {
  final bodies = <String>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(const MethodChannel(attestChannel),
          (call) async {
    if (call.method != 'playIntegrityToken') return null;
    bodies.add((call.arguments as Map<Object?, Object?>)['body']! as String);
    return 'integrity-${bodies.length}';
  });
  return bodies;
}

/// Records every URL url_launcher is asked to open. With [opens] false the
/// system reports it could not; with [fails] it throws, as with no browser.
List<String> mockUrlLauncher({bool opens = true, bool fails = false}) {
  final opened = <String>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/url_launcher'), (call) async {
    final args = call.arguments;
    if (args is Map && args['url'] is String) opened.add(args['url'] as String);
    if (fails) throw PlatformException(code: 'ACTIVITY_NOT_FOUND');
    return opens;
  });
  return opened;
}
