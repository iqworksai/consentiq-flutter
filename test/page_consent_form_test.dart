import 'package:consentiq/consentiq.dart';
import 'package:consentiq/src/attestation.dart';
import 'package:consentiq/src/page_consent.dart' show deviceLanguage;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fixtures.dart';
import 'page_fixtures.dart';

const Key acceptKey = ValueKey('consentiq-page-accept');
const Key rejectKey = ValueKey('consentiq-page-reject');
const Key noticeKey = ValueKey('consentiq-page-notice');
const Key identifierKey = ValueKey('consentiq-page-identifier');
const Key linkKey = ValueKey('consentiq-page-link');

class Events {
  final List<RecordedPageConsent> recorded = [];
  final List<PageConsentException> errors = [];
  final List<ConsentPage> hosted = [];
}

Future<Events> pumpForm(
  WidgetTester tester,
  PageServer server, {
  String? identifier,
  FakeCaptcha? captcha,
  bool hostedHandler = true,
}) async {
  final events = Events();
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: PageConsentForm(
          token: testPageToken,
          apiUrl: testApiUrl,
          identifier: identifier,
          client: server.client,
          captchaTokenSource: (captcha ?? FakeCaptcha()).call,
          onRecorded: events.recorded.add,
          onError: events.errors.add,
          onHostedPage: hostedHandler ? events.hosted.add : null,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return events;
}

SwitchListTile switchOf(WidgetTester tester, String itemId) =>
    tester.widget<SwitchListTile>(find.descendant(
      of: find.byKey(ValueKey('consentiq-page-item-$itemId')),
      matching: find.byType(SwitchListTile),
    ));

FilledButton acceptButton(WidgetTester tester) =>
    tester.widget<FilledButton>(find.byKey(acceptKey));

Future<void> tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  late List<String> opened;
  final systemLanguage = deviceLanguage;

  setUp(() {
    deviceLanguage = () => 'en';
    mockPlayIntegrity();
    opened = mockUrlLauncher();
  });

  tearDown(() {
    deviceLanguage = systemLanguage;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel(attestChannel), null);
    messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/url_launcher'), null);
  });

  testWidgets('draws the page with its required item on and locked',
      (tester) async {
    await pumpForm(tester, PageServer());

    expect(find.text('Example Co'), findsOneWidget);
    expect(find.textContaining('acting as Data Fiduciary'), findsOneWidget);
    expect(find.text('Student onboarding'), findsOneWidget);
    expect(find.text('Marketing communications'), findsOneWidget);
    expect(find.text('Required'), findsOneWidget);
    expect(find.text('View privacy notice'), findsOneWidget);
    expect(find.text('Email'), findsOneWidget);
    expect(find.text('Accept'), findsOneWidget);
    expect(find.byKey(rejectKey), findsNothing);
    expect(find.text('Open the privacy notice to continue.'), findsNothing);

    final required = switchOf(tester, requiredItemId);
    expect(required.value, isTrue);
    expect(required.onChanged, isNull);
    final optional = switchOf(tester, optionalItemId);
    expect(optional.value, isFalse);
    expect(optional.onChanged, isNotNull);

    await tester.tap(find.text('Student onboarding'));
    await tester.pump();
    expect(switchOf(tester, requiredItemId).value, isTrue);
    await tester.tap(find.text('Marketing communications'));
    await tester.pump();
    expect(switchOf(tester, optionalItemId).value, isTrue);
  });

  testWidgets('submits and shows the recorded state', (tester) async {
    final server = PageServer();
    final events = await pumpForm(tester, server);

    await tester.tap(find.text('Marketing communications'));
    await tester.enterText(find.byKey(identifierKey), 'person@example.com');
    await tapVisible(tester, find.byKey(acceptKey));

    final body = server.collects.single.json;
    expect(body['email'], 'person@example.com');
    expect(body['consentItemConsents'],
        {requiredItemId: true, optionalItemId: true});
    expect(body.containsKey('noticeOpenedMsAgo'), isFalse);
    expect(events.recorded.single.consentId, 'pc-1');
    expect(find.text('Thank you'), findsOneWidget);
    expect(find.text('Your consent preferences have been recorded.'),
        findsOneWidget);
    expect(find.byKey(acceptKey), findsNothing);
  });

  testWidgets('requireNoticeView keeps submit off until the notice opens',
      (tester) async {
    final server = PageServer(
      page: consentPointJson(
        (json) => presentationOf(json)['requireNoticeView'] = true,
      ),
    );
    await pumpForm(tester, server, identifier: 'person@example.com');

    expect(acceptButton(tester).onPressed, isNull);
    expect(find.text('Open the privacy notice to continue.'), findsOneWidget);

    await tapVisible(tester, find.byKey(noticeKey));

    expect(opened, ['$testApiUrl$testNoticePath&lang=en']);
    expect(acceptButton(tester).onPressed, isNotNull);
    expect(find.text('Open the privacy notice to continue.'), findsNothing);

    await tapVisible(tester, find.byKey(acceptKey));
    final msAgo = server.collects.single.json['noticeOpenedMsAgo'];
    expect(msAgo, isA<int>());
    expect(msAgo as int, greaterThanOrEqualTo(0));
  });

  for (final fails in [false, true]) {
    testWidgets(
        'a notice that cannot open stays unopened and shows its link '
        '(${fails ? 'throws' : 'refused'})', (tester) async {
      opened = mockUrlLauncher(opens: false, fails: fails);
      final server = PageServer(
        page: consentPointJson(
          (json) => presentationOf(json)['requireNoticeView'] = true,
        ),
      );
      final events =
          await pumpForm(tester, server, identifier: 'person@example.com');

      await tapVisible(tester, find.byKey(noticeKey));

      final url = '$testApiUrl$testNoticePath&lang=en';
      expect(opened, [url]);
      expect(acceptButton(tester).onPressed, isNull);
      expect(find.text('Open the privacy notice to continue.'), findsOneWidget);
      expect(
        tester.widget<SelectableText>(find.byKey(linkKey)).data,
        url,
      );
      expect(events.errors.single.code, 'browser_unavailable');
      expect(server.collects, isEmpty);

      opened = mockUrlLauncher();
      await tapVisible(tester, find.byKey(noticeKey));
      expect(acceptButton(tester).onPressed, isNotNull);
      expect(find.byKey(linkKey), findsNothing);
    });
  }

  testWidgets('an invalid email is shown on the field and not sent',
      (tester) async {
    final server = PageServer();
    await pumpForm(tester, server, identifier: 'nope');

    await tapVisible(tester, find.byKey(acceptKey));

    expect(find.text('Please enter a valid email address.'), findsOneWidget);
    expect(server.collects, isEmpty);
  });

  testWidgets('a phone page labels its field for a phone', (tester) async {
    final server = PageServer(
      page: consentPointJson((json) => json['identifierType'] = 'phone'),
    );
    await pumpForm(tester, server, identifier: '12');

    expect(find.text('Phone number'), findsOneWidget);
    await tapVisible(tester, find.byKey(acceptKey));
    expect(find.text('Please enter a valid phone number.'), findsOneWidget);
  });

  testWidgets('a refused submit shows the label for its code', (tester) async {
    final cases = <(int, String, String?, String)>[
      (
        500,
        'INTERNAL_ERROR',
        null,
        'Could not record your consent. '
            'Please try again.'
      ),
      (
        400,
        'CAPTCHA_FAILED',
        null,
        'Please complete the verification to '
            'continue.'
      ),
      (400, 'INVALID_INPUT', 'email', 'Please enter a valid email address.'),
    ];
    for (final (status, code, field, label) in cases) {
      final server = PageServer(collect: [() => problem(status, code, field)]);
      final events =
          await pumpForm(tester, server, identifier: 'person@example.com');
      await tapVisible(tester, find.byKey(acceptKey));
      expect(find.text(label), findsOneWidget, reason: code);
      expect(events.errors.single.statusCode, status);
      expect(find.byKey(acceptKey), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('no answer shows the network label', (tester) async {
    final events = await pumpForm(tester, PageServer(throwOnCollect: true),
        identifier: 'person@example.com');
    await tapVisible(tester, find.byKey(acceptKey));
    expect(find.text('Network error. Please try again.'), findsOneWidget);
    expect(events.errors.single.code, 'network');
  });

  testWidgets('Reject shows only when refusals are recorded, and records one',
      (tester) async {
    final server = PageServer(
      page: consentPointJson((json) => json['recordRefusals'] = true),
    );
    final events =
        await pumpForm(tester, server, identifier: 'person@example.com');

    await tapVisible(tester, find.byKey(rejectKey));

    expect(server.collects.single.json['refusal'], isTrue);
    expect(events.recorded.single.refusal, isTrue);
    expect(find.text('Refusal recorded'), findsOneWidget);
  });

  testWidgets('a page it cannot draw goes to the hosted page', (tester) async {
    final server = PageServer(
      page: consentPointJson((json) => (json['branding'] as Map)['fields'] = [
            {'attribute_id': 'a', 'label': 'Name', 'required': true},
          ]),
    );
    final events = await pumpForm(tester, server);

    expect(events.hosted.single.hostedPageReasons,
        [HostedPageReason.requiredFields]);
    expect(find.byKey(acceptKey), findsNothing);
    await tapVisible(tester, find.text('Open to continue'));
    expect(events.hosted, hasLength(2));
    expect(opened, isEmpty);
  });

  testWidgets('without onHostedPage it opens the system browser',
      (tester) async {
    final server = PageServer(
      page: consentPointJson((json) => json['consentVariant'] = 'child'),
    );
    await pumpForm(tester, server, hostedHandler: false);

    expect(opened, ['$testApiUrl/portal/consent/$testPageToken?lang=en']);
    expect(find.byKey(linkKey), findsNothing);
  });

  testWidgets('a hosted page that cannot open shows its link', (tester) async {
    opened = mockUrlLauncher(opens: false);
    final server = PageServer(
      page: consentPointJson((json) => json['consentVariant'] = 'child'),
    );
    final events = await pumpForm(tester, server, hostedHandler: false);

    final url = '$testApiUrl/portal/consent/$testPageToken?lang=en';
    expect(opened, [url]);
    expect(tester.widget<SelectableText>(find.byKey(linkKey)).data, url);
    expect(events.errors.single.code, 'browser_unavailable');
  });

  testWidgets('an RTL language lays the form out right to left',
      (tester) async {
    final server = PageServer(
      page: consentPointJson((json) {
        json['lang'] = 'ur';
        json['isRtl'] = true;
      }),
    );
    await pumpForm(tester, server);

    final direction = Directionality.of(
      tester.element(find.byKey(identifierKey)),
    );
    expect(direction, TextDirection.rtl);
  });

  testWidgets('switches language unless the page hides the switcher',
      (tester) async {
    const switcher = ValueKey('consentiq-page-language');
    await pumpForm(tester, PageServer());
    expect(find.byKey(switcher), findsNothing);
    await tester.pumpWidget(const SizedBox());

    final server = PageServer(
      page: consentPointJson(
        (json) => presentationOf(json)['hideLanguageSwitcher'] = false,
      ),
    );
    await pumpForm(tester, server);
    await tester.tap(find.text('Marketing communications'));
    await tester.tap(find.byKey(switcher));
    await tester.pumpAndSettle();
    await tester.tap(find.byWidgetPredicate(
      (w) => w is PopupMenuItem<String> && w.value == 'hi',
    ));
    await tester.pumpAndSettle();

    expect(server.requests.last.request.url.queryParameters['lang'], 'hi');
    expect(switchOf(tester, optionalItemId).value, isTrue);
  });

  testWidgets('a failed load can be retried', (tester) async {
    final events = await pumpForm(tester, PageServer(pageStatus: 500));

    expect(find.text('Network error. Please try again.'), findsOneWidget);
    expect(events.errors.single.code, 'server');
    await tester.tap(find.byKey(const ValueKey('consentiq-page-retry')));
    await tester.pumpAndSettle();
    expect(events.errors, hasLength(2));
  });
}
