# ConsentIQ Flutter SDK

The Flutter SDK for [ConsentIQ](https://consent.iqworks.ai), the consent management platform from IQWorks. It loads a property's configuration, shows a consent sheet on first launch, records the visitor's choices against a pseudonymous subject id, and lets the app gate features on consent.

Supports iOS and Android. Requires Flutter 3.24 or later and Dart 3.5 or later.

## Install

```sh
flutter pub add consentiq
```

## Quick start

Create one `ConsentIQ` for the app, call `init()` once, and put a `ConsentIQProvider` above `MaterialApp`. Mount a `ConsentSheet` anywhere below the app's `Navigator`, for example around the home screen.

```dart
import 'dart:io' show Platform;

import 'package:consentiq/consentiq.dart';
import 'package:flutter/material.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final consentIQ = ConsentIQ(
    ConsentIQConfig(
      propertyKey: Platform.isIOS
          ? 'YOUR_IOS_PROPERTY_KEY'
          : 'YOUR_ANDROID_PROPERTY_KEY',
    ),
  );
  consentIQ.init();
  runApp(ConsentIQProvider(consentIQ: consentIQ, child: const MyApp()));
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return const MaterialApp(home: ConsentSheet(child: HomeScreen()));
  }
}

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final consentIQ = ConsentIQProvider.of(context);
    return Scaffold(
      body: Column(
        children: [
          ConsentGate(
            category: 'analytics',
            child: const Text('Analytics is on'),
          ),
          TextButton(
            onPressed: consentIQ.showSheet,
            child: const Text('Cookie preferences'),
          ),
        ],
      ),
    );
  }
}
```

On first launch the sheet appears automatically. Once the visitor has answered, the choice is stored on the ConsentIQ server and cached on the device, and the sheet stays hidden on later launches until the consent expires or `showSheet()` is called.

`init()` never throws. If the network is unavailable the app keeps running with every optional category off, and one line prefixed `[ConsentIQ]` is logged.

## Two keys per app

A ConsentIQ property is one platform. Create one property for iOS and one for Android in the dashboard, and pick the key by operating system at runtime as shown above. Keep the keys in your app configuration.

## API summary

### Configuration

Pass a `ConsentIQConfig` to `ConsentIQ`.

| Field | Default | Purpose |
| --- | --- | --- |
| `propertyKey` | required | The property's public key from the dashboard. |
| `apiUrl` | `https://consent.iqworks.ai` | ConsentIQ base URL. |
| `subjectId` | null | Use your own subject id instead of a generated one. It must be random and unguessable, never an account number, email address or phone number: the consent lookup needs only the property key, which ships in your app. It may not contain `:`; such an id is refused at `init()` and reported through `onError` (`config`, `invalid-subject-id`). The SDK marks your id as yours (`subjectSource: "site"`), so ConsentIQ keeps it apart from generated ids. Its stored consent is restored only with `identityToken`; without one the SDK relies on the copy on the device. |
| `autoGenerateSubjectId` | `true` | Generate and persist a UUID when no `subjectId` is given. |
| `language` | property default | Language for the sheet, for example `en` or `ar`. |
| `autoShow` | `true` | Show the sheet on init when no consent is recorded. |
| `debug` | `false` | Verbose logging prefixed `[ConsentIQ]`. Turn it on in debug builds only. |
| `playIntegrityCloudProjectNumber` | `null` | Only for an app also distributed outside Google Play: the Google Cloud project number linked to it. A Play app needs none, see [App attestation](#app-attestation). |
| `identityToken` | `null` | Your server's signature for this person, sent with every submission for the `subjectId` you supply (never with a generated id, which it cannot match). ConsentIQ verifies it and marks the record verified by your organization. Sign it on your server, never in the app. `FormConsent` takes the same parameter, plus `identityFor`: the identifier it was signed for. When the subject id is that identifier written differently (an email's case, a phone's spacing) the signed form is sent, and any other subject goes unsigned. |

### State and operations

`ConsentIQ` extends `ChangeNotifier`. Widgets read it with `ConsentIQProvider.of(context)`, which rebuilds the caller on every change, and other code can listen to it directly.

State:

- `consent`: `Map<String, bool>` of cookie categories. `necessary` is always true.
- `marketingConsent`: `Map<String, bool>` of marketing channels.
- `config`: the loaded `PropertyConfig`, or null before init completes.
- `isLoading`, `isSheetVisible`, `language`, `regulation`, `subjectId`.
- `isTcfActive`, `isTcfVisible`: see [IAB TCF](#iab-tcf).

Operations:

- `init()`: load the config and any recorded consent. Runs once.
- `hasConsent(category)`, `hasMarketingConsent(channel)`.
- `acceptAll()`: every enabled category on.
- `rejectAll()`: only `necessary` on.
- `updateConsent({...})`, `updateMarketingConsent({...})`: merge a partial update.
- `savePreferences(fullMap)`: what the sheet's Save button calls.
- `showSheet()`, `hideSheet()`, `dismissSheet()`. With [IAB TCF](#iab-tcf) active these act on the TCF page.
- `showTcfPreferences()`: re-open the TCF page.
- `resetConsent()`: clear the local cache, any decision waiting to be resent and the subject id, and return to defaults.

Every write updates local state and the local cache first, then posts to ConsentIQ, and calls `onConsentChange` once it is recorded. The local cache belongs to the subject id it was written for; another subject never inherits it. When the post gets no answer, a `5xx`, `429 Too many requests` or a challenge left unanswered, the decision is kept and sent once more on each of the next launches, without a captcha, until it is recorded, three attempts have been made, seven days have passed, or the banner's notice or categories changed. It carries the notice version it was made under. A `400`, `403`, `404`, `409` or `422` answer, or any failure on a property that requires a captcha on every submit, is final: the decision and its local cache are dropped, `onError` fires, and the next launch asks again with nothing granted rather than restoring an older choice. A decision is resent only for the same subject id, property and API URL, a newer decision replaces it, and a newer record on ConsentIQ for that person wins over it. A restore refused with `403` drops the local cache too, fires `onError` and shows the sheet.

### Widgets

- `ConsentIQProvider(consentIQ:, child:)`: an `InheritedNotifier` that exposes the `ConsentIQ`. It also hosts the hidden web view for the [captcha](#captcha) check.
- `ConsentSheet({child})`: presents the consent sheet as a modal bottom sheet whenever `isSheetVisible` is true, and the TCF page full screen whenever `isTcfVisible` is. Must sit below a `Navigator`. Renders `child` in place.
- `ConsentGate(category:, child:, placeholder:)`: renders `child` only while `hasConsent(category)` is true, otherwise `placeholder`.
- `PageConsentForm(token:)`: a consent page's form for a named person. See [Page consent](#page-consent).

The sheet renders the property's title, description and button labels in the active language, links to the cookie notice, and lists each category with a switch. Each category carries the organization's Essential or Non-essential label, the same ones its consent pages show; a cleared label shows no tag. Languages such as Arabic lay out right-to-left.

### Marketing form consent

`FormConsent` records marketing consent collected on your own form, with the form consent method, against a subject your app identifies.

```dart
final form = FormConsent(
  propertyKey: 'YOUR_IOS_PROPERTY_KEY',
  subjectId: user.consentSubjectId, // random and unguessable, stored per user
);
form.setChannel('email', true);
final result = await form.submit();
```

Channels default to `email`, `sms`, `whatsapp` and `push`. `toggleChannel`, `setChannel`, `submit()` and `reset()` are available; `submit()` returns null on failure.

### API client

`ConsentIQApiClient` is the HTTP client behind the SDK, exposed for apps that need direct access to `getConfig()`, `getConsent(subjectId)`, `submitConsent(...)` and `verifyConsent(consentId)`. Tests can pass their own `http.Client` to stub it.

## Callbacks

All callbacks on `ConsentIQConfig` are optional.

| Callback | Fires when |
| --- | --- |
| `onConsentChange(consent, marketing)` | A write was recorded on the server. |
| `onOpen()` | The sheet is shown, on init or through `showSheet()`. |
| `onAccept(event)` | The visitor tapped Accept all. `event.scope` is `ConsentScope.all`. |
| `onReject(event)` | The visitor tapped Reject all. |
| `onSave(event)` | The visitor saved a custom selection. |
| `onClose()` | The visitor backed out with the back button, a swipe or a tap outside the sheet. Never fires on accept, reject, save or `hideSheet()`. |
| `onError(error)` | The SDK recovered from a failure, such as the TCF page failing to load. `error.source` and `error.code` say what failed. A decision ConsentIQ refused for good (`400`, `403`, `404`, `409`, `422`, or any failure under Require CAPTCHA), or a restore refused with `403`, arrives as source `consent`, code `refused`, with the server's words in `error.message`. A property config that could not be fetched (offline, DNS, a server error) arrives as source `config`, code `load`, with the reason in `error.message`. |

## Page consent

Cookie consent is an anonymous choice of categories. Page consent is a named person, by email or phone, agreeing to the items of one of your consent pages under its privacy notice, as the hosted page and the embedded form record it. Each consent page has a token in its dashboard link; give the SDK that token. The page must be attached to your `ios` or `android` property.

### Ready-made form

```dart
Scaffold(
  appBar: AppBar(title: const Text('Your privacy')),
  body: PageConsentForm(
    token: 'YOUR_CONSENT_PAGE_TOKEN',
    identifier: user.email, // optional; the person can type it
    onRecorded: (recorded) => saveConsentId(recorded.consentId),
    onError: (error) => log(error.code),
  ),
)
```

`PageConsentForm` loads the page and draws its logo and company name, intro, each item with a switch, the consent statement, the privacy notice link, the email or phone field and Accept. Consent is affirmative: every item starts off, required ones included (tagged with the page's own label), and Accept with a required item off shows the page's message and sends nothing. A phone page shows a country picker next to the number, starting at the visitor's country (`defaultCountry`); the chosen country is sent only for a number typed without `+`. When you pass `identifier`, the page's identifier field setting can show it locked (`readonly`) or not at all (`hidden`); without one the field is editable. A change of `token`, `apiUrl`, `identifier` or `identityToken` starts the form over for a new person; a change of `language` keeps the choices. Reject appears only when your organization records refusals. Every label comes from the page, in its language, and right-to-left languages are laid out right to left. When the page requires the notice to be opened, Accept stays off until the system has opened the link. Each opening takes a fresh time, and one more than a day old turns Accept off again until the notice is reopened. If it cannot open it (no browser), the notice stays unopened, the link is shown as text the person can copy, and `onError` receives `browser_unavailable`; on a page that requires the notice the hosted page's link is shown too, to finish there. A hosted page that cannot open is shown the same way. On a TV (Android in television mode: Android TV, Google TV, Fire TV) the form never opens a link, since Android TV's browser stub accepts every web link and opens nothing: it shows the notice link as text to open on a phone, never counts that as opening the notice, and on a page that requires the notice also shows the hosted page's link, so the person reads the notice and consents on their phone. A page the SDK does not draw is shown on a TV as its hosted page's link, unless you pass `onHostedPage`. Errors show the page's own messages, and a recorded consent shows its thank-you text. It also takes `language`, `identityToken`, `propertyKey` and `onHostedPage`.

### Headless

Draw your own form with `PageConsent`:

```dart
final pageConsent = PageConsent(token: 'YOUR_CONSENT_PAGE_TOKEN');
final page = await pageConsent.load(); // or load(language: 'hi')
if (page.requiresHostedPage) {
  await launchUrl(page.hostedPageUrl, mode: LaunchMode.externalApplication);
  return;
}
// Draw page.items (all off to start), page.statement and page.noticeUrl
// with page.labels, and collect what the person switched on.
final recorded = await pageConsent.submit(
  page,
  identifier: '98765 43210',
  consents: switchedOn, // {itemId: bool}, as the person chose
  noticeOpenedAt: noticeOpenedAt, // when the person opened the notice
  phoneCountry: chosenCountry, // shown to the person; defaults to defaultCountry
);
```

`load()` always asks for a base language code (`hi-IN` asks for `hi`): the `language` you name, or else the device's language unless the page turned the visitor's language off. When the page does not offer that language, it loads once more in the page's default language.

`refuse(page, identifier: ...)` records a refusal, only where `page.recordRefusals` is true. ConsentIQ does not enforce "must open the notice" for an app, so the SDK does: when `page.requireNoticeView` is true, `submit` without `noticeOpenedAt` fails with `notice_not_opened`, as does a time more than a day old or more than a minute ahead of the device clock, which ConsentIQ would drop. On a page that does not require it, such a time is left out. Keep your submit button off until the person has opened `page.noticeUrl`, and pass that time as `noticeOpenedAt`. A refusal needs no notice. Never pre-grant an item for the person, required ones included.

On a phone page, `phoneCountry` (ISO 3166-1 alpha-2) is sent with a number typed without `+`. It defaults to `page.defaultCountry`, the visitor's IP country, so show the country you send and let the person change it; pass `''` to send none. `isoCountries` lists the codes with English names.

Before sending, the SDK also refuses an email or phone of the wrong shape (a phone has 7 to 15 digits, with an optional `+`), a required item not granted, a refusal where refusals are not recorded, and any submission on a page that needs the hosted page (`hosted_page_required`).

A failure throws `PageConsentException`. Decide on its `code`; its `message` is for logs.

| `code` | Meaning |
| --- | --- |
| `not_found` | No live consent page has this token. |
| `required_consent_missing` | A required item was not granted. |
| `invalid_identifier` | The email or phone number is not valid. |
| `captcha_failed` | The captcha was not solved. |
| `delivery_disabled` | Embedded delivery is off for this page. |
| `refusals_not_recorded` | This organization does not record refusals. |
| `identity_not_verified` | The identity token did not verify, or the property requires one. |
| `rate_limited` | Too many submissions; try again later. |
| `notice_not_opened` | The page requires the notice to be opened, and no `noticeOpenedAt` was given, or one more than a day old or more than a minute ahead. Not sent. |
| `hosted_page_required` | The page must be completed on the hosted page. Not sent. |
| `browser_unavailable` | `PageConsentForm` only: the notice or hosted page link could not open. The form shows the link as text. |
| `refused` | Any other refusal. |
| `server` | A server error or an unreadable answer. |
| `network` | No answer. |

Nothing is queued or resent: the person is still on the form and can submit again.

### Pages that go to the hosted page

The SDK draws adult consent for the page's email or phone. It sends the person to the hosted page in the system browser, and lists why in `hostedPageReasons`, when the page collects a child's consent (`childPage`), asks who the consent is for so a parent or guardian can verify (`guardianGate`), or has a required field beyond the email or phone (`requiredFields`). Optional extra fields are not shown or sent. `PageConsentForm` opens the hosted page itself unless you pass `onHostedPage`.

### Captcha and attestation

When the page requires a captcha, or ConsentIQ asks for one, the SDK solves a Turnstile challenge as it does for cookie consent and sends the submission once more. With an `identityToken`, which ConsentIQ accepts without a captcha, the first submission goes unsolved and a captcha is solved only if asked. A page loaded before Require CAPTCHA was turned on is answered once more with a solved captcha. Each request gives up after 25 seconds with `network`. The challenge needs a host: `PageConsentForm` and `ConsentIQProvider` are one. A headless app with neither wraps its screen in `HiddenWebViewHost`. On Android each submission carries a Play Integrity token; on iOS an App Attest proof is added when you pass the property's key as `propertyKey`, since App Attest keys are registered per property.

## IAB TCF

When "Use IAB TCF on this property" is on in the dashboard, the SDK follows the IAB Transparency and Consent Framework for visitors GDPR applies to. There is nothing to configure in the app.

- At start-up the SDK loads ConsentIQ's TCF page in a hidden web view. If the visitor has a current decision, nothing is shown. Otherwise `ConsentSheet` presents the page full screen in place of the consent sheet. Keep a `ConsentSheet` mounted, as Quick start already asks.
- The decision is written to the `IABTCF_*` keys that IAB vendors' SDKs read: Android's default SharedPreferences and iOS `UserDefaults.standard`. Its category choices update `consent` and fire `onAccept`, `onReject` or `onSave`, as the visitor chose, and `onConsentChange`. The page records the consent with ConsentIQ itself.
- Where the property works with Google ad partners, the decision also carries Google's Additional Consent string, `IABTCF_AddtlConsent`. A later decision without it removes the stored value.
- `showSheet()` re-opens the page, as does `showTcfPreferences()`. A re-opened page can be closed, with Android's back button too; a first prompt needs an answer.
- `resetConsent()` and an expired consent remove the decision keys this SDK wrote. If TCF is turned off for the property, the SDK removes every key it wrote at the next start. Keys written by another CMP are never touched.
- When GDPR does not apply, `IABTCF_gdprApplies` is set to 0 and the consent sheet is used as usual. If the page fails to load, `onError` fires and the consent sheet is used.

The SDK is a Flutter plugin for this reason: its Android and iOS code writes the keys, which `shared_preferences` cannot write in the form vendors read.

## Captcha

When "Require CAPTCHA" is on for a property, the SDK runs a Cloudflare Turnstile check before each submission, in a web view loaded from your ConsentIQ URL (`https://consent.iqworks.ai` by default) and from challenges.cloudflare.com. ConsentIQ may also ask for a captcha on any property when a submission looks automated; the SDK then solves one and submits once more. There is nothing to configure.

The check runs invisibly. When Cloudflare asks for interaction it is shown over the app with a close button, so the visitor can click; once shown it waits up to 2 minutes.

- Keep `ConsentIQProvider` mounted above the app, as Quick start already asks. It hosts the web view, for `FormConsent` too.
- If the check fails, times out or is closed, nothing more is sent and a `[ConsentIQ]` warning is logged. `ConsentIQ` keeps the choice on the device, as for any failed submission, and `FormConsent.submit()` returns null.
- List Cloudflare Turnstile in your app's privacy disclosures, such as the App Store privacy details and the Google Play data safety form, whether or not the property requires a captcha.

In tests, pass a `captchaTokenSource` to `ConsentIQ` or `FormConsent` so no web view is created.

## App attestation

Each submission proves it comes from your app, so ConsentIQ can tell it from a script claiming to be it.

- **iOS: App Attest.** Once per install the SDK generates an App Attest key, registers it with ConsentIQ, then signs each submission's exact body. Add the App Attest capability to the Runner target (entitlement `com.apple.developer.devicecheck.appattest-environment`, `production` for App Store builds), and enter your Team ID and bundle ID in the property's settings.
- **Android: Play Integrity.** Each submission carries a Play Integrity token from a classic request, whose nonce is the SHA-256 of its exact body. To turn the check on, in Play Console (App integrity) choose to manage and download your own response encryption keys for classic requests, then enter the decryption and verification keys with your package name and signing certificate digest in the property's settings. ConsentIQ verifies tokens with those keys and never calls Google. Classic requests have a daily quota (10,000 a day by default; you can ask Google for more in Play Console); once it is spent, submissions fall back to the captcha.

Where attestation cannot run (simulators, emulators, devices without Google Play services, no project number), nothing is sent and ConsentIQ asks for the [captcha](#captcha) instead.

## License

MIT. See [LICENSE](LICENSE).
