import 'dart:async';

import 'package:consentiq/consentiq.dart';
import 'package:consentiq/src/attestation.dart';
import 'package:consentiq/src/device.dart' show deviceChannel;
import 'package:consentiq/src/page_consent.dart'
    show deviceLanguage, pageConsentClock;
import 'package:consentiq/src/consent_tag.dart';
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
const Key hostedLinkKey = ValueKey('consentiq-page-hosted-link');

class Events {
  final List<RecordedPageConsent> recorded = [];
  final List<PageConsentException> errors = [];
  final List<ConsentPage> hosted = [];
}

Widget formApp(
  PageServer server,
  Events events, {
  String token = testPageToken,
  String? identifier,
  String? language,
  FakeCaptcha? captcha,
  bool hostedHandler = true,
}) =>
    MaterialApp(
      home: Scaffold(
        body: PageConsentForm(
          token: token,
          apiUrl: testApiUrl,
          language: language,
          identifier: identifier,
          client: server.client,
          captchaTokenSource: (captcha ?? FakeCaptcha()).call,
          onRecorded: events.recorded.add,
          onError: events.errors.add,
          onHostedPage: hostedHandler ? events.hosted.add : null,
        ),
      ),
    );

Future<Events> pumpForm(
  WidgetTester tester,
  PageServer server, {
  String? identifier,
  FakeCaptcha? captcha,
  bool hostedHandler = true,
}) async {
  final events = Events();
  await tester.pumpWidget(formApp(
    server,
    events,
    identifier: identifier,
    captcha: captcha,
    hostedHandler: hostedHandler,
  ));
  await tester.pumpAndSettle();
  return events;
}

Future<void> grantRequired(WidgetTester tester) async {
  await tapVisible(tester, find.text('Student onboarding'));
}

Map<String, dynamic> phonePage({
  String? defaultCountry = 'IN',
  String? fieldMode,
}) =>
    consentPointJson((json) {
      json['identifierType'] = 'phone';
      json['defaultCountry'] = defaultCountry;
      if (fieldMode != null) {
        presentationOf(json)['identifierFieldMode'] = fieldMode;
      }
    });

const Key countryKey = ValueKey('consentiq-page-country');

String? countryOf(WidgetTester tester) =>
    tester.widget<DropdownButton<String>>(find.byKey(countryKey)).value;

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
  var television = false;
  final systemLanguage = deviceLanguage;

  setUp(() {
    deviceLanguage = () => 'en';
    mockPlayIntegrity();
    opened = mockUrlLauncher();
    television = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel(deviceChannel), (_) async => television);
  });

  tearDown(() {
    deviceLanguage = systemLanguage;
    pageConsentClock = DateTime.now;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel(attestChannel), null);
    messenger.setMockMethodCallHandler(
        const MethodChannel(deviceChannel), null);
    messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/url_launcher'), null);
  });

  testWidgets('draws the page with every item off and switchable',
      (tester) async {
    await pumpForm(tester, PageServer());

    expect(find.text('Example Co'), findsOneWidget);
    expect(find.textContaining('acting as Data Fiduciary'), findsOneWidget);
    expect(find.text('Student onboarding'), findsOneWidget);
    expect(find.text('Marketing communications'), findsOneWidget);
    expect(find.text('*'), findsOneWidget);
    expect(find.text('Required'), findsNothing);
    expect(find.text('View privacy notice'), findsOneWidget);
    expect(find.text('Email'), findsOneWidget);
    expect(find.text('Accept'), findsOneWidget);
    expect(find.byKey(rejectKey), findsNothing);
    expect(find.text('Open the privacy notice to continue.'), findsNothing);

    for (final id in [requiredItemId, optionalItemId]) {
      expect(switchOf(tester, id).value, isFalse);
      expect(switchOf(tester, id).onChanged, isNotNull);
    }

    await tester.tap(find.text('Student onboarding'));
    await tester.pump();
    expect(switchOf(tester, requiredItemId).value, isTrue);
    await tester.tap(find.text('Student onboarding'));
    await tester.pump();
    expect(switchOf(tester, requiredItemId).value, isFalse);
    await tester.tap(find.text('Marketing communications'));
    await tester.pump();
    expect(switchOf(tester, optionalItemId).value, isTrue);
  });

  group('item tags', () {
    Future<List<String>> tagsShown(
      WidgetTester tester,
      void Function(Map<String, dynamic> ui) edit,
    ) async {
      await pumpForm(
        tester,
        PageServer(
          page: consentPointJson(
            (json) => edit((json['content'] as Map<String, dynamic>)['ui']
                as Map<String, dynamic>),
          ),
        ),
      );
      expect(find.text('Student onboarding'), findsOneWidget);
      return tester
          .widgetList<ConsentTag>(find.byType(ConsentTag))
          .map((tag) => tag.text)
          .toList();
    }

    testWidgets('are the page\'s own labels', (tester) async {
      expect(
        await tagsShown(
          tester,
          (ui) => ui
            ..['required'] = 'Mandatory'
            ..['optional'] = 'Your choice',
        ),
        ['Mandatory', 'Your choice'],
      );
    });

    testWidgets('a cleared label shows none', (tester) async {
      expect(
        await tagsShown(
          tester,
          (ui) => ui
            ..['required'] = ''
            ..['optional'] = '',
        ),
        isEmpty,
      );
    });

    testWidgets('an older server keeps the Required tag', (tester) async {
      expect(
        await tagsShown(
          tester,
          (ui) => ui
            ..remove('required')
            ..remove('optional'),
        ),
        ['Required'],
      );
    });
  });

  testWidgets('Accept with a required item off says so and sends nothing',
      (tester) async {
    final server = PageServer();
    await pumpForm(tester, server, identifier: 'person@example.com');

    await tapVisible(tester, find.byKey(acceptKey));

    expect(find.text('Please select all required items to continue.'),
        findsOneWidget);
    expect(server.collects, isEmpty);

    await grantRequired(tester);
    await tapVisible(tester, find.byKey(acceptKey));
    expect(server.collects.single.json['consentItemConsents'],
        {requiredItemId: true, optionalItemId: false});
  });

  testWidgets('submits and shows the recorded state', (tester) async {
    final server = PageServer();
    final events = await pumpForm(tester, server);

    await tester.tap(find.text('Marketing communications'));
    await grantRequired(tester);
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

    await grantRequired(tester);
    await tapVisible(tester, find.byKey(acceptKey));
    final msAgo = server.collects.single.json['noticeOpenedMsAgo'];
    expect(msAgo, isA<int>());
    expect(msAgo as int, greaterThanOrEqualTo(0));
  });

  testWidgets('a notice opened over a day ago must be opened again',
      (tester) async {
    final server = PageServer(
      page: consentPointJson(
        (json) => presentationOf(json)['requireNoticeView'] = true,
      ),
    );
    final start = DateTime.utc(2026, 1, 1, 9);
    var now = start;
    pageConsentClock = () => now;
    await pumpForm(tester, server, identifier: 'person@example.com');

    await tapVisible(tester, find.byKey(noticeKey));
    await grantRequired(tester);
    now = start.add(const Duration(hours: 25));
    await tapVisible(tester, find.byKey(acceptKey));

    expect(server.collects, isEmpty);
    expect(acceptButton(tester).onPressed, isNull);
    expect(find.text('Open the privacy notice to continue.'), findsOneWidget);

    // Each opening takes a fresh time, so a reopened notice counts again.
    await tapVisible(tester, find.byKey(noticeKey));
    now = now.add(const Duration(hours: 2));
    await tapVisible(tester, find.byKey(acceptKey));
    expect(
      server.collects.single.json['noticeOpenedMsAgo'],
      const Duration(hours: 2).inMilliseconds,
    );
  });

  testWidgets('on a TV the notice is shown, never opened or counted',
      (tester) async {
    television = true;
    final server = PageServer(
      page: consentPointJson(
        (json) => presentationOf(json)['requireNoticeView'] = true,
      ),
    );
    final events =
        await pumpForm(tester, server, identifier: 'person@example.com');

    expect(find.byKey(noticeKey), findsNothing);
    expect(find.byKey(const ValueKey('consentiq-page-notice-label')),
        findsOneWidget);
    expect(tester.widget<SelectableText>(find.byKey(linkKey)).data,
        '$testApiUrl$testNoticePath&lang=en');
    expect(tester.widget<SelectableText>(find.byKey(hostedLinkKey)).data,
        '$testApiUrl/portal/consent/$testPageToken?lang=en');
    expect(acceptButton(tester).onPressed, isNull);
    expect(opened, isEmpty);
    expect(events.errors, isEmpty);
  });

  testWidgets('on a TV a page that does not require the notice records',
      (tester) async {
    television = true;
    final server = PageServer();
    await pumpForm(tester, server, identifier: 'person@example.com');

    expect(find.byKey(linkKey), findsOneWidget);
    expect(find.byKey(hostedLinkKey), findsNothing);
    await grantRequired(tester);
    await tapVisible(tester, find.byKey(acceptKey));
    final body = server.collects.single.json;
    expect(body.containsKey('noticeOpenedMsAgo'), isFalse);
    expect(opened, isEmpty);
  });

  testWidgets('on a TV the hosted page is shown as a link, never opened',
      (tester) async {
    television = true;
    final server = PageServer(
      page: consentPointJson((json) => json['consentVariant'] = 'child'),
    );
    final events = await pumpForm(tester, server, hostedHandler: false);

    expect(opened, isEmpty);
    expect(events.errors, isEmpty);
    expect(find.byKey(const ValueKey('consentiq-page-hosted')), findsNothing);
    expect(tester.widget<SelectableText>(find.byKey(linkKey)).data,
        '$testApiUrl/portal/consent/$testPageToken?lang=en');

    await tester.pumpWidget(const SizedBox());
    final handled = await pumpForm(tester, server);
    expect(handled.hosted, hasLength(1));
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

    await grantRequired(tester);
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
    await grantRequired(tester);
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
      await grantRequired(tester);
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
    await grantRequired(tester);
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

  testWidgets('a phone page shows the country it sends, and can change it',
      (tester) async {
    final server = PageServer(page: phonePage());
    await pumpForm(tester, server, identifier: '98765 43210');
    expect(countryOf(tester), 'IN');
    expect(find.text('IN'), findsOneWidget);

    await grantRequired(tester);
    await tapVisible(tester, find.byKey(acceptKey));
    expect(server.collects.single.json['phoneCountry'], 'IN');
    await tester.pumpWidget(const SizedBox());

    final changed = PageServer(page: phonePage());
    await pumpForm(tester, changed, identifier: '98765 43210');
    await tapVisible(tester, find.byKey(countryKey));
    await tester.tap(find.text('Iceland (IS)').last);
    await tester.pumpAndSettle();
    expect(countryOf(tester), 'IS');
    await grantRequired(tester);
    await tapVisible(tester, find.byKey(acceptKey));
    expect(changed.collects.single.json['phoneCountry'], 'IS');
  });

  testWidgets('a number with + or no country sends no phoneCountry',
      (tester) async {
    final plus = PageServer(page: phonePage());
    await pumpForm(tester, plus, identifier: '+91 98765 43210');
    await grantRequired(tester);
    await tapVisible(tester, find.byKey(acceptKey));
    expect(plus.collects.single.json.containsKey('phoneCountry'), isFalse);
    await tester.pumpWidget(const SizedBox());

    final none = PageServer(page: phonePage(defaultCountry: null));
    await pumpForm(tester, none, identifier: '98765 43210');
    expect(countryOf(tester), isNull);
    await grantRequired(tester);
    await tapVisible(tester, find.byKey(acceptKey));
    expect(none.collects.single.json.containsKey('phoneCountry'), isFalse);
  });

  testWidgets('identifierFieldMode locks or hides a passed identifier',
      (tester) async {
    TextField field() => tester.widget<TextField>(find.byKey(identifierKey));

    final readonly = PageServer(
      page: consentPointJson(
        (json) => presentationOf(json)['identifierFieldMode'] = 'readonly',
      ),
    );
    await pumpForm(tester, readonly, identifier: 'person@example.com');
    expect(field().enabled, isFalse);
    expect(field().controller!.text, 'person@example.com');
    await grantRequired(tester);
    await tapVisible(tester, find.byKey(acceptKey));
    expect(readonly.collects.single.json['email'], 'person@example.com');
    await tester.pumpWidget(const SizedBox());

    final noIdentifier = PageServer(
      page: consentPointJson(
        (json) => presentationOf(json)['identifierFieldMode'] = 'readonly',
      ),
    );
    await pumpForm(tester, noIdentifier);
    expect(field().enabled, isTrue);
    await tester.pumpWidget(const SizedBox());

    final hidden = PageServer(page: phonePage(fieldMode: 'hidden'));
    await pumpForm(tester, hidden, identifier: '98765 43210');
    expect(find.byKey(identifierKey), findsNothing);
    expect(find.byKey(countryKey), findsNothing);
    await grantRequired(tester);
    await tapVisible(tester, find.byKey(acceptKey));
    final body = hidden.collects.single.json;
    expect(body['phone'], '98765 43210');
    expect(body.containsKey('phoneCountry'), isFalse);
  });

  testWidgets('a hidden invalid identifier is reported above the buttons',
      (tester) async {
    final server = PageServer(
      page: consentPointJson(
        (json) => presentationOf(json)['identifierFieldMode'] = 'hidden',
      ),
    );
    await pumpForm(tester, server, identifier: 'nope');
    await grantRequired(tester);
    await tapVisible(tester, find.byKey(acceptKey));
    expect(find.text('Please enter a valid email address.'), findsOneWidget);
    expect(server.collects, isEmpty);
  });

  testWidgets('a new identifier starts the form over', (tester) async {
    final server = PageServer();
    final events = Events();
    await tester
        .pumpWidget(formApp(server, events, identifier: 'first@example.com'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Marketing communications'));
    await grantRequired(tester);
    await tapVisible(tester, find.byKey(acceptKey));
    expect(find.text('Thank you'), findsOneWidget);

    await tester
        .pumpWidget(formApp(server, events, identifier: 'second@example.com'));
    await tester.pumpAndSettle();

    expect(find.text('Thank you'), findsNothing);
    expect(switchOf(tester, requiredItemId).value, isFalse);
    expect(switchOf(tester, optionalItemId).value, isFalse);
    expect(
      tester.widget<TextField>(find.byKey(identifierKey)).controller!.text,
      'second@example.com',
    );
  });

  testWidgets('a new token that fails to load leaves nothing to submit',
      (tester) async {
    final events = Events();
    await tester.pumpWidget(formApp(PageServer(), events));
    await tester.pumpAndSettle();
    await grantRequired(tester);

    await tester.pumpWidget(formApp(
      PageServer(pageStatus: 404),
      events,
      token: '22222222-2222-4222-8222-222222222222',
    ));
    await tester.pumpAndSettle();

    expect(find.byKey(acceptKey), findsNothing);
    expect(find.text('Network error. Please try again.'), findsOneWidget);
    expect(events.errors.single.code, 'not_found');
  });

  testWidgets('choices stay put while a submit is in flight', (tester) async {
    final answer = Completer<void>();
    final server = PageServer(beforeCollect: () => answer.future);
    await pumpForm(tester, server, identifier: 'person@example.com');
    await grantRequired(tester);

    await tester.ensureVisible(find.byKey(acceptKey));
    await tester.tap(find.byKey(acceptKey));
    await tester.pump();
    expect(switchOf(tester, optionalItemId).onChanged, isNull);
    expect(switchOf(tester, requiredItemId).onChanged, isNull);

    answer.complete();
    await tester.pumpAndSettle();
    expect(find.text('Thank you'), findsOneWidget);
  });

  testWidgets('a language load after a recorded consent is ignored',
      (tester) async {
    final server = PageServer();
    final events = Events();
    await tester
        .pumpWidget(formApp(server, events, identifier: 'person@example.com'));
    await tester.pumpAndSettle();
    await grantRequired(tester);
    await tapVisible(tester, find.byKey(acceptKey));

    await tester.pumpWidget(formApp(server, events,
        identifier: 'person@example.com', language: 'hi'));
    await tester.pumpAndSettle();

    expect(server.requests.last.request.url.queryParameters['lang'], 'hi');
    expect(find.text('Thank you'), findsOneWidget);
    expect(find.byKey(acceptKey), findsNothing);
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
