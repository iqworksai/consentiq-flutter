import 'dart:async';

import 'package:consentiq/consentiq.dart';
import 'package:consentiq/src/attestation.dart';
import 'package:consentiq/src/captcha.dart';
import 'package:consentiq/src/page_consent.dart'
    show
        baseLanguage,
        deviceLanguage,
        pageConsentClock,
        pageConsentError,
        pageRequestTimeout;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'fixtures.dart';
import 'page_fixtures.dart';

PageConsent pageConsent(
  PageServer server, {
  FakeCaptcha? captcha,
  String? identityToken,
}) =>
    PageConsent(
      token: testPageToken,
      apiUrl: '$testApiUrl/',
      identityToken: identityToken,
      client: server.client,
      captchaTokenSource: (captcha ?? FakeCaptcha()).call,
    );

Future<ConsentPage> loaded(PageServer server, [FakeCaptcha? captcha]) =>
    pageConsent(server, captcha: captcha).load();

ConsentPage consentPageWith(ConsentPage page, {required bool recordRefusals}) =>
    ConsentPage(
      token: page.token,
      language: page.language,
      identifierType: page.identifierType,
      defaultCountry: page.defaultCountry,
      items: page.items,
      recordRefusals: recordRefusals,
      hostedPageUrl: page.hostedPageUrl,
    );

Matcher pageError(String code) =>
    isA<PageConsentException>().having((e) => e.code, 'code', code);

final RegExp uuidShape = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<String> integrityBodies;
  final systemLanguage = deviceLanguage;

  setUp(() {
    integrityBodies = mockPlayIntegrity();
    deviceLanguage = () => 'en';
  });

  tearDown(() {
    deviceLanguage = systemLanguage;
    pageConsentClock = DateTime.now;
    pageRequestTimeout = const Duration(seconds: 25);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel(attestChannel), null);
  });

  group('PageConsent.load', () {
    test('reads the consent-point answer', () async {
      final server = PageServer();
      final page = await loaded(server);

      expect(
        server.requests.single.url,
        '$testApiUrl/api/public/consent-point/$testPageToken?lang=en',
      );
      expect(page.token, testPageToken);
      expect(page.language, 'en');
      expect(page.isRtl, isFalse);
      expect(page.languages, hasLength(23));
      expect(page.languages.firstWhere((l) => l.code == 'ur').isRtl, isTrue);
      expect(page.languages.first.name, 'English');
      expect(page.identifierType, PageIdentifierType.email);
      expect(page.defaultCountry, isNull);
      expect(page.companyName, 'Example Co');
      expect(page.logoUrl, isNull);
      expect(page.brandColor, isNull);
      expect(page.intro, startsWith('Example Co, acting as Data Fiduciary'));
      expect(page.subtitle, 'Consent & privacy notice');
      expect(page.statement, startsWith('I have read and understood'));
      expect(page.items.map((i) => i.id), [requiredItemId, optionalItemId]);
      expect(page.items.first.isRequired, isTrue);
      expect(page.items.first.label, 'Student onboarding');
      expect(page.items.first.dataItems, contains('National ID number'));
      expect(page.items.last.isRequired, isFalse);
      expect(
        page.noticeUrl.toString(),
        '$testApiUrl$testNoticePath&lang=en',
      );
      expect(page.requireNoticeView, isFalse);
      expect(page.recordRefusals, isFalse);
      expect(page.requireCaptcha, isFalse);
      expect(page.labels.accept, 'Accept');
      expect(
          page.labels.errInvalidEmail, 'Please enter a valid email address.');
      expect(page.labels['listen'], 'Listen');
      expect(
        page.hostedPageUrl.toString(),
        '$testApiUrl/portal/consent/$testPageToken?lang=en',
      );
      expect(page.hostedPageReasons, isEmpty);
      expect(page.requiresHostedPage, isFalse);
    });

    test('asks for a language and reads the current server\'s fields',
        () async {
      final server = PageServer(
        page: consentPointJson((json) {
          json['lang'] = 'ur';
          json['isRtl'] = true;
          json['identifierType'] = 'phone';
          json['defaultCountry'] = 'in';
          json['recordRefusals'] = true;
          json['requireCaptcha'] = true;
          final branding = json['branding'] as Map<String, dynamic>;
          branding['logoUrl'] = '/logos/acme.png';
          branding['fields'] = [
            {
              'attribute_id': 'a-1',
              'label': 'Name',
              'type': 'text',
              'required': false,
            },
          ];
          presentationOf(json)
            ..['brandColor'] = '#0055aa'
            ..['requireNoticeView'] = true;
        }),
      );

      final page = await pageConsent(server).load(language: 'ur');

      expect(
        server.requests.single.url,
        '$testApiUrl/api/public/consent-point/$testPageToken?lang=ur',
      );
      expect(page.isRtl, isTrue);
      expect(page.identifierType, PageIdentifierType.phone);
      expect(page.defaultCountry, 'IN');
      expect(page.logoUrl, '$testApiUrl/logos/acme.png');
      expect(page.brandColor, const Color(0xFF0055AA));
      expect(page.requireNoticeView, isTrue);
      expect(page.recordRefusals, isTrue);
      expect(page.requireCaptcha, isTrue);
      expect(page.noticeUrl.toString(), endsWith('&lang=ur'));
      expect(page.hostedPageUrl.queryParameters['lang'], 'ur');
      expect(page.hostedPageReasons, isEmpty);
    });

    group('without a language', () {
      Future<(ConsentPage, List<String?>)> load(
        String device, {
        String? named,
        String defaultLanguage = 'en',
        bool? useBrowserLanguage,
      }) async {
        deviceLanguage = () => device;
        final server = PageServer(
          echoLanguage: true,
          page: consentPointJson((json) {
            json['defaultLanguage'] = defaultLanguage;
            if (useBrowserLanguage != null) {
              presentationOf(json)['useBrowserLanguage'] = useBrowserLanguage;
            }
          }),
        );
        final page = await pageConsent(server).load(language: named);
        return (
          page,
          server.requests
              .map((r) => r.request.url.queryParameters['lang'])
              .toList(),
        );
      }

      test('asks once for the device language the page offers', () async {
        final (page, asked) = await load('hi-IN');
        expect(asked, ['hi']);
        expect(page.language, 'hi');
      });

      test('falls back to the page default, asked for again', () async {
        final (page, asked) = await load('fr', defaultLanguage: 'bn');
        expect(asked, ['fr', 'bn']);
        expect(page.language, 'bn');
        final (english, once) = await load('fr');
        expect(once, ['fr']);
        expect(english.language, 'en');
      });

      test('a page that turned browser language off opens in its default',
          () async {
        final (page, asked) = await load('hi', useBrowserLanguage: false);
        expect(asked, ['hi', 'en']);
        expect(page.language, 'en');
      });

      test('a named language is asked for by its base code', () async {
        final (page, asked) = await load('fr', named: 'hi-IN');
        expect(asked, ['hi']);
        expect(page.language, 'hi');
      });

      test('a named language the page does not offer ends in the default',
          () async {
        final (page, asked) =
            await load('hi', named: 'fr-CA', defaultLanguage: 'bn');
        expect(asked, ['fr', 'bn']);
        expect(page.language, 'bn');
      });

      test('a named language stands when browser language is off', () async {
        final (page, asked) =
            await load('fr', named: 'hi', useBrowserLanguage: false);
        expect(asked, ['hi']);
        expect(page.language, 'hi');
      });

      test('baseLanguage', () {
        expect(baseLanguage('hi-IN'), 'hi');
        expect(baseLanguage('zh_Hant_TW'), 'zh');
        expect(baseLanguage('EN'), 'en');
      });
    });

    test('names each reason a page needs the hosted page', () {
      List<HostedPageReason> reasons(
        void Function(Map<String, dynamic> json) edit,
      ) =>
          ConsentPage.fromJson(consentPointJson(edit), apiUrl: testApiUrl)
              .hostedPageReasons;

      expect(
        reasons((json) => json['consentVariant'] = 'child'),
        [HostedPageReason.childPage],
      );
      expect(
        reasons((json) => json['childrenStatementByLang'] = {'en': 'Parent'}),
        [HostedPageReason.guardianGate],
      );
      expect(
        reasons((json) => json['disabledStatementByLang'] = '{"hi":"x"}'),
        [HostedPageReason.guardianGate],
      );
      expect(
        reasons((json) => json['childrenStatementByLang'] = {'en': '  '}),
        isEmpty,
      );
      expect(
        reasons((json) => (json['branding'] as Map)['fields'] = [
              {'attribute_id': 'a', 'label': 'Name', 'required': true},
            ]),
        [HostedPageReason.requiredFields],
      );
      final all = reasons((json) {
        json['consentVariant'] = 'child';
        json['disabledStatementByLang'] = {'en': 'Guardian'};
        (json['branding'] as Map)['fields'] = [
          {'attribute_id': 'a', 'label': 'Name', 'required': true},
        ];
      });
      expect(all.map((r) => r.code),
          ['child_page', 'guardian_gate', 'required_fields']);
    });

    test('maps a failed load to its code', () async {
      Future<Object?> failure(PageServer server) =>
          loaded(server).then<Object?>((_) => null, onError: (Object e) => e);

      expect(
          await failure(PageServer(pageStatus: 404)), pageError('not_found'));
      expect(await failure(PageServer(pageStatus: 500)), pageError('server'));
      expect(await failure(PageServer(pageStatus: 429)),
          pageError('rate_limited'));
      expect(await failure(PageServer(pageStatus: 400)), pageError('refused'));

      final unreadable = PageConsent(
        token: testPageToken,
        apiUrl: testApiUrl,
        client: MockClient((_) async => http.Response('<html>', 200)),
      );
      await expectLater(unreadable.load(), throwsA(pageError('server')));

      final offline = PageConsent(
        token: testPageToken,
        apiUrl: testApiUrl,
        client: MockClient((_) async => throw http.ClientException('down')),
      );
      await expectLater(offline.load(), throwsA(pageError('network')));
    });
  });

  group('PageConsent.submit', () {
    test('posts exactly the section 6 fields, signed over the sent bytes',
        () async {
      final server = PageServer();
      final consent = pageConsent(server);
      final page = await consent.load();
      final opened = DateTime.now().subtract(const Duration(seconds: 5));

      final recorded = await consent.submit(
        page,
        identifier: ' person@example.com ',
        consents: {requiredItemId: true, 'not-on-page': true},
        noticeOpenedAt: opened,
      );

      expect(recorded.consentId, 'pc-1');
      expect(recorded.proofHash, 'proof-1');
      expect(recorded.refusal, isFalse);
      expect(recorded.consent, {'id': 'pc-1'});
      final post = server.collects.single;
      expect(post.method, 'POST');
      expect(post.url, '$testApiUrl/api/public/collect');
      final body = Map<String, dynamic>.of(post.json);
      final nonce = body.remove('nonce') as String;
      final msAgo = body.remove('noticeOpenedMsAgo') as int;
      expect(nonce, matches(uuidShape));
      expect(msAgo, inInclusiveRange(5000, 60000));
      expect(body, {
        'token': testPageToken,
        'email': 'person@example.com',
        'consentItemConsents': {requiredItemId: true, optionalItemId: false},
        'mode': 'api',
        'lang': 'en',
      });
      expect(integrityBodies, [post.body]);
      expect(post.request.headers['X-ConsentIQ-Integrity'], 'integrity-1');
      expect(
          post.request.headers['Content-Type'], startsWith('application/json'));
      expect(post.request.headers.keys.map((k) => k.toLowerCase()),
          isNot(contains('origin')));
    });

    test('a fresh nonce for each decision', () async {
      final server = PageServer();
      final consent = pageConsent(server);
      final page = await consent.load();
      for (var i = 0; i < 2; i++) {
        await consent.submit(page,
            identifier: 'a@b.co', consents: {requiredItemId: true});
      }
      expect(server.collects[0].json['nonce'],
          isNot(server.collects[1].json['nonce']));
    });

    test('sends a phone as typed, with phoneCountry only without a plus',
        () async {
      final server = PageServer(
        page: consentPointJson((json) {
          json['identifierType'] = 'phone';
          json['defaultCountry'] = 'IN';
        }),
      );
      final consent = pageConsent(server, identityToken: 'v2.123.abc');
      final page = await consent.load();

      await consent.submit(page,
          identifier: '98765 43210', consents: {requiredItemId: true});
      await consent.submit(page,
          identifier: '+91 98765 43210', consents: {requiredItemId: true});

      expect(server.collects[0].json['phone'], '98765 43210');
      expect(server.collects[0].json['phoneCountry'], 'IN');
      expect(server.collects[0].json.containsKey('email'), isFalse);
      expect(server.collects[0].json['identityToken'], 'v2.123.abc');
      expect(server.collects[1].json['phone'], '+91 98765 43210');
      expect(server.collects[1].json.containsKey('phoneCountry'), isFalse);

      await consent.submit(page,
          identifier: '98765 43210',
          consents: {requiredItemId: true},
          phoneCountry: 'id');
      await consent.refuse(
        consentPageWith(page, recordRefusals: true),
        identifier: '98765 43210',
        phoneCountry: '',
      );
      expect(server.collects[2].json['phoneCountry'], 'ID');
      expect(server.collects[3].json.containsKey('phoneCountry'), isFalse);

      final noCountry = PageServer(
        page: consentPointJson((json) => json['identifierType'] = 'phone'),
      );
      final other = pageConsent(noCountry);
      await other.submit(await other.load(),
          identifier: '98765 43210', consents: {requiredItemId: true});
      expect(
          noCountry.collects.single.json.containsKey('phoneCountry'), isFalse);
    });

    test('refuses locally without a required item or a valid identifier',
        () async {
      final server = PageServer();
      final consent = pageConsent(server);
      final page = await consent.load();

      await expectLater(
        consent.submit(page,
            identifier: 'a@b.co', consents: {optionalItemId: true}),
        throwsA(pageError('required_consent_missing')),
      );
      await expectLater(
        consent.submit(page,
            identifier: 'not-an-email', consents: {requiredItemId: true}),
        throwsA(pageError('invalid_identifier')),
      );
      expect(server.collects, isEmpty);
    });

    test('a page that needs the hosted page is not posted', () async {
      final server = PageServer(
        page: consentPointJson((json) {
          json['consentVariant'] = 'child';
          json['recordRefusals'] = true;
        }),
      );
      final consent = pageConsent(server);
      final page = await consent.load();

      await expectLater(
        consent.submit(page,
            identifier: 'a@b.co', consents: {requiredItemId: true}),
        throwsA(pageError('hosted_page_required')),
      );
      await expectLater(
        consent.refuse(page, identifier: 'a@b.co'),
        throwsA(pageError('hosted_page_required')),
      );
      expect(server.collects, isEmpty);
    });

    test('requireNoticeView: a submit needs the notice open time', () async {
      final server = PageServer(
        page: consentPointJson((json) {
          presentationOf(json)['requireNoticeView'] = true;
          json['recordRefusals'] = true;
        }),
      );
      final consent = pageConsent(server);
      final page = await consent.load();

      await expectLater(
        consent.submit(page,
            identifier: 'a@b.co', consents: {requiredItemId: true}),
        throwsA(pageError('notice_not_opened')),
      );
      expect(server.collects, isEmpty);

      await consent.submit(page,
          identifier: 'a@b.co',
          consents: {requiredItemId: true},
          noticeOpenedAt: DateTime.now());
      await consent.refuse(page, identifier: 'a@b.co');
      expect(server.collects, hasLength(2));
      expect(server.collects.first.json['noticeOpenedMsAgo'], isA<int>());
    });

    test('a notice open time counts only within the window ConsentIQ keeps',
        () async {
      final now = DateTime.utc(2026, 1, 2, 12);
      pageConsentClock = () => now;
      final server = PageServer(
        page: consentPointJson(
          (json) => presentationOf(json)['requireNoticeView'] = true,
        ),
      );
      final consent = pageConsent(server);
      final page = await consent.load();
      Future<RecordedPageConsent> openedAgo(Duration ago) => consent.submit(
            page,
            identifier: 'a@b.co',
            consents: {requiredItemId: true},
            noticeOpenedAt: now.subtract(ago),
          );

      for (final ago in [
        const Duration(hours: 24, seconds: 1),
        const Duration(seconds: -61),
      ]) {
        await expectLater(
          openedAgo(ago),
          throwsA(pageError('notice_not_opened')),
          reason: '$ago',
        );
      }
      expect(server.collects, isEmpty);

      await openedAgo(const Duration(hours: 24));
      await openedAgo(const Duration(seconds: -30));
      expect(
        server.collects.map((c) => c.json['noticeOpenedMsAgo']),
        [const Duration(hours: 24).inMilliseconds, 0],
      );
    });

    test('a stale open time is left out where the notice is not required',
        () async {
      final server = PageServer();
      final consent = pageConsent(server);
      await consent.submit(
        await consent.load(),
        identifier: 'a@b.co',
        consents: {requiredItemId: true},
        noticeOpenedAt: DateTime.now().subtract(const Duration(days: 2)),
      );
      expect(
        server.collects.single.json.containsKey('noticeOpenedMsAgo'),
        isFalse,
      );
    });
  });

  group('PageConsent.refuse', () {
    test('only where the page records refusals', () async {
      final server = PageServer();
      final consent = pageConsent(server);
      await expectLater(
        consent.refuse(await consent.load(), identifier: 'a@b.co'),
        throwsA(pageError('refusals_not_recorded')),
      );
      expect(server.collects, isEmpty);
    });

    test('denies every item with refusal: true', () async {
      final server = PageServer(
        page: consentPointJson((json) => json['recordRefusals'] = true),
      );
      final consent = pageConsent(server);

      final recorded =
          await consent.refuse(await consent.load(), identifier: 'a@b.co');

      expect(recorded.refusal, isTrue);
      final body = server.collects.single.json;
      expect(body['refusal'], isTrue);
      expect(body['consentItemConsents'],
          {requiredItemId: false, optionalItemId: false});
      expect(body.containsKey('noticeOpenedMsAgo'), isFalse);
    });
  });

  group('captcha', () {
    test('a 428 is answered with one captcha and one retry of the same nonce',
        () async {
      final server = PageServer(collect: [
        () => problem(428, 'CAPTCHA_REQUIRED'),
        () => jsonResponse(recordedBody, 200),
      ]);
      final captcha = FakeCaptcha('turnstile-1');
      final consent = pageConsent(server, captcha: captcha);

      await consent.submit(await consent.load(),
          identifier: 'a@b.co', consents: {requiredItemId: true});

      expect(captcha.calls, 1);
      final [first, retry] = server.collects;
      expect(first.json.containsKey('captchaToken'), isFalse);
      expect(retry.json['captchaToken'], 'turnstile-1');
      expect(retry.json['nonce'], first.json['nonce']);
      final rest = Map<String, dynamic>.of(retry.json)..remove('captchaToken');
      expect(rest, first.json);
      expect(integrityBodies, [first.body, retry.body]);
    });

    test('a second 428 is captcha_failed, with nothing more sent', () async {
      final server =
          PageServer(collect: [() => problem(428, 'CAPTCHA_REQUIRED')]);
      final captcha = FakeCaptcha();
      final consent = pageConsent(server, captcha: captcha);

      await expectLater(
        consent.submit(await consent.load(),
            identifier: 'a@b.co', consents: {requiredItemId: true}),
        throwsA(pageError('captcha_failed')),
      );
      expect(server.collects, hasLength(2));
      expect(captcha.calls, 1);
    });

    test('requireCaptcha solves before the first post', () async {
      final server = PageServer(
        page: consentPointJson((json) => json['requireCaptcha'] = true),
      );
      final captcha = FakeCaptcha('first');
      final consent = pageConsent(server, captcha: captcha);

      await consent.submit(await consent.load(),
          identifier: 'a@b.co', consents: {requiredItemId: true});

      expect(captcha.calls, 1);
      expect(server.collects.single.json['captchaToken'], 'first');
    });

    test('requireCaptcha with an identity token posts first, unsolved',
        () async {
      final server = PageServer(
        page: consentPointJson((json) => json['requireCaptcha'] = true),
      );
      final captcha = FakeCaptcha();
      final consent =
          pageConsent(server, captcha: captcha, identityToken: 'signed');

      await consent.submit(await consent.load(),
          identifier: 'a@b.co', consents: {requiredItemId: true});

      expect(captcha.calls, 0);
      final body = server.collects.single.json;
      expect(body.containsKey('captchaToken'), isFalse);
      expect(body['identityToken'], 'signed');
    });

    test('a 400 CAPTCHA_FAILED on an unsolved post is solved once', () async {
      final server = PageServer(collect: [
        () => problem(400, 'CAPTCHA_FAILED'),
        () => jsonResponse(recordedBody, 200),
      ]);
      final captcha = FakeCaptcha('late');
      final consent = pageConsent(server, captcha: captcha);

      await consent.submit(await consent.load(),
          identifier: 'a@b.co', consents: {requiredItemId: true});

      expect(captcha.calls, 1);
      final [first, retry] = server.collects;
      expect(first.json.containsKey('captchaToken'), isFalse);
      expect(retry.json['captchaToken'], 'late');
      expect(retry.json['nonce'], first.json['nonce']);

      final again = PageServer(collect: [() => problem(400, 'CAPTCHA_FAILED')]);
      final other = pageConsent(again, captcha: FakeCaptcha());
      await expectLater(
        other.submit(await other.load(),
            identifier: 'a@b.co', consents: {requiredItemId: true}),
        throwsA(pageError('captcha_failed')),
      );
      expect(again.collects, hasLength(2));
    });

    test('requireCaptcha: a 400 on the solved post is not retried', () async {
      final server = PageServer(
        page: consentPointJson((json) => json['requireCaptcha'] = true),
        collect: [() => problem(400, 'CAPTCHA_FAILED')],
      );
      final captcha = FakeCaptcha();
      final consent = pageConsent(server, captcha: captcha);

      await expectLater(
        consent.submit(await consent.load(),
            identifier: 'a@b.co', consents: {requiredItemId: true}),
        throwsA(pageError('captcha_failed')),
      );
      expect(server.collects, hasLength(1));
      expect(captcha.calls, 1);
    });

    test('requireCaptcha: a 428 on the solved post is captcha_failed',
        () async {
      final server = PageServer(
        page: consentPointJson((json) => json['requireCaptcha'] = true),
        collect: [() => problem(428, 'CAPTCHA_REQUIRED')],
      );
      final captcha = FakeCaptcha();
      final consent = pageConsent(server, captcha: captcha);

      await expectLater(
        consent.submit(await consent.load(),
            identifier: 'a@b.co', consents: {requiredItemId: true}),
        throwsA(pageError('captcha_failed')),
      );
      expect(server.collects, hasLength(1));
      expect(captcha.calls, 1);
    });

    test('a captcha that cannot be solved sends nothing more', () async {
      final required = PageServer(
        page: consentPointJson((json) => json['requireCaptcha'] = true),
      );
      final consent = pageConsent(required, captcha: FakeCaptcha(null));
      await expectLater(
        consent.submit(await consent.load(),
            identifier: 'a@b.co', consents: {requiredItemId: true}),
        throwsA(pageError('captcha_failed')),
      );
      expect(required.collects, isEmpty);

      final challenged =
          PageServer(collect: [() => problem(428, 'CAPTCHA_REQUIRED')]);
      final other = pageConsent(challenged, captcha: FakeCaptcha(null));
      await expectLater(
        other.submit(await other.load(),
            identifier: 'a@b.co', consents: {requiredItemId: true}),
        throwsA(pageError('captcha_failed')),
      );
      expect(challenged.collects, hasLength(1));
    });

    test('the captcha page names the consent page by its token', () {
      final url = captchaPageUrlForToken(testApiUrl, testPageToken);
      expect(url.toString(),
          '$testApiUrl/api/public/captcha/mobile?token=$testPageToken');
      expect(CaptchaController.forPage(url).pageUrl, url);
      expect(
        identical(
            CaptchaController.forPage(url), CaptchaController.forPage(url)),
        isTrue,
      );
    });
  });

  group('errors', () {
    test('each refused answer maps to its code', () async {
      final cases = <(http.Response Function(), String)>[
        (
          () => problem(400, 'MISSING_REQUIRED_FIELD', 'consentItemConsents'),
          'required_consent_missing'
        ),
        (
          () => problem(400, 'MISSING_REQUIRED_FIELD', 'email'),
          'invalid_identifier'
        ),
        (() => problem(400, 'INVALID_INPUT', 'phone'), 'invalid_identifier'),
        (() => problem(400, 'CAPTCHA_FAILED'), 'captcha_failed'),
        (() => problem(403, 'FORBIDDEN', 'mode'), 'delivery_disabled'),
        (() => problem(403, 'FORBIDDEN', 'refusal'), 'refusals_not_recorded'),
        (
          () => problem(403, 'IDENTITY_NOT_VERIFIED', 'identityToken'),
          'identity_not_verified'
        ),
        (() => problem(404, 'NOT_FOUND'), 'not_found'),
        (() => problem(429, 'RATE_LIMITED'), 'rate_limited'),
        (() => problem(400, 'VALIDATION_ERROR', 'lang'), 'refused'),
        (() => problem(403, 'ORIGIN_NOT_ALLOWED'), 'refused'),
        (() => problem(409, 'CONFLICT'), 'refused'),
        (() => problem(500, 'INTERNAL_ERROR'), 'server'),
        (() => http.Response('Bad gateway', 502), 'server'),
        (() => http.Response('<html>', 400), 'refused'),
        (() => http.Response('', 403), 'refused'),
        (() => jsonResponse({'success': false}, 200), 'server'),
        (() => http.Response('not json', 200), 'server'),
      ];
      for (final (answer, code) in cases) {
        final server = PageServer(collect: [answer]);
        final consent = pageConsent(server);
        await expectLater(
          consent.submit(await consent.load(),
              identifier: 'a@b.co', consents: {requiredItemId: true}),
          throwsA(pageError(code)),
          reason: code,
        );
        // An unsolved CAPTCHA_FAILED is retried once with a solved captcha.
        expect(server.collects, hasLength(code == 'captcha_failed' ? 2 : 1),
            reason: code);
      }
    });

    test('decides on the code, never the wording', () {
      final error = pageConsentError(403, {
        'errorCode': 'FORBIDDEN',
        'field': 'mode',
        'detail': 'Embedded delivery is off',
      });
      expect(error.code, 'delivery_disabled');
      expect(error.message, 'Embedded delivery is off');
      expect(error.statusCode, 403);
      expect(pageConsentError(403, {'error': 'mode'}).code, 'refused');
    });

    test('a request that stalls is network', () async {
      pageRequestTimeout = const Duration(milliseconds: 20);
      final stalled = PageServer(
        beforeCollect: () => Completer<void>().future,
      );
      final consent = pageConsent(stalled);
      await expectLater(
        consent.submit(await consent.load(),
            identifier: 'a@b.co', consents: {requiredItemId: true}),
        throwsA(pageError('network')),
      );

      final never = PageConsent(
        token: testPageToken,
        apiUrl: testApiUrl,
        client: MockClient((_) => Completer<http.Response>().future),
      );
      await expectLater(never.load(), throwsA(pageError('network')));
    });

    test('no answer is network', () async {
      final server = PageServer(throwOnCollect: true);
      final consent = pageConsent(server);
      await expectLater(
        consent.submit(await consent.load(),
            identifier: 'a@b.co', consents: {requiredItemId: true}),
        throwsA(pageError('network')),
      );
    });
  });

  test('isoCountries lists every ISO 3166-1 alpha-2 code once', () {
    expect(isoCountries, hasLength(249));
    expect(isoCountries.keys.every(RegExp(r'^[A-Z]{2}$').hasMatch), isTrue);
    expect(isoCountries['IN'], 'India');
  });

  test('isValidPageIdentifier', () {
    expect(isValidPageIdentifier('a@b.co', PageIdentifierType.email), isTrue);
    expect(isValidPageIdentifier('a@b', PageIdentifierType.email), isFalse);
    expect(
        isValidPageIdentifier('+91 (987) 654-3210', PageIdentifierType.phone),
        isTrue);
    expect(isValidPageIdentifier('12', PageIdentifierType.phone), isFalse);
    expect(isValidPageIdentifier('123456', PageIdentifierType.phone), isFalse);
    expect(isValidPageIdentifier('1234567', PageIdentifierType.phone), isTrue);
    expect(isValidPageIdentifier('+${'1' * 15}', PageIdentifierType.phone),
        isTrue);
    expect(isValidPageIdentifier('1' * 16, PageIdentifierType.phone), isFalse);
    expect(isValidPageIdentifier('a@b.co', PageIdentifierType.phone), isFalse);
  });
}
