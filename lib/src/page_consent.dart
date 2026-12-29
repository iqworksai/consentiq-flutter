import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show Color, PlatformDispatcher;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import 'api_client.dart';
import 'attestation.dart';
import 'captcha.dart';
import 'config.dart';
import 'consent_sheet.dart' show noticeUriWithLanguage, tryParseHexColor;
import 'json.dart';
import 'log.dart';

enum PageIdentifierType { email, phone }

/// How the form shows an identifier the app passed in
/// (`branding.presentation.identifierFieldMode`). Without one passed, the
/// field is editable whatever the mode.
enum IdentifierFieldMode { editable, readonly, hidden }

/// Why a consent page must be completed on the hosted page rather than drawn
/// by this SDK.
enum HostedPageReason {
  /// The page collects a child's consent.
  childPage('child_page'),

  /// The hosted page asks who the consent is for, and a parent or guardian
  /// may need to verify.
  guardianGate('guardian_gate'),

  /// The page asks for a required field beyond the email or phone.
  requiredFields('required_fields');

  const HostedPageReason(this.code);

  final String code;
}

class PageLanguage {
  const PageLanguage({
    required this.code,
    required this.name,
    required this.nativeName,
    required this.isRtl,
  });

  final String code;
  final String name;
  final String nativeName;
  final bool isRtl;

  static PageLanguage? fromJson(Map<String, dynamic> json) {
    final code = asStringOrNull(json['code']);
    if (code == null || code.isEmpty) return null;
    final name = asString(json['name'], code);
    return PageLanguage(
      code: code,
      name: name,
      nativeName: asString(json['nativeName'], name),
      isRtl: asBool(json['isRtl']),
    );
  }
}

class PageConsentItem {
  const PageConsentItem({
    required this.id,
    required this.label,
    this.description,
    this.dataItems = const [],
    required this.isRequired,
  });

  final String id;
  final String label;
  final String? description;
  final List<String> dataItems;
  final bool isRequired;

  static PageConsentItem? fromJson(Map<String, dynamic> json) {
    final id = asStringOrNull(json['consent_item_id']);
    if (id == null || id.isEmpty) return null;
    final description = asString(json['description']).trim();
    return PageConsentItem(
      id: id,
      label: asString(json['label']),
      description: description.isEmpty ? null : description,
      dataItems: asStringList(json['data_items']),
      isRequired: asBool(json['is_required']),
    );
  }
}

/// The form's text, already in the page's language (`content.ui`). A label
/// the server did not send falls back to English.
class PageConsentLabels {
  const PageConsentLabels([this._values = const {}]);

  factory PageConsentLabels.fromJson(Object? json) {
    final values = <String, String>{};
    asMap(json).forEach((key, value) {
      if (value is String) values[key] = value;
    });
    return PageConsentLabels(values);
  }

  final Map<String, String> _values;

  /// Any label by its `content.ui` key, or null when the server sent none.
  String? operator [](String key) => _values[key];

  String _or(String key, String fallback) {
    final value = _values[key];
    return value == null || value.trim().isEmpty ? fallback : value;
  }

  String get viewNotice => _or('viewNotice', 'View privacy notice');
  String get openToContinue => _or('openToContinue', 'Open to continue');
  String get tagRequired => _or('tagRequired', 'Required');
  String get tagOptional => _or('tagOptional', 'Optional');
  String get dataItems => _or('dataItems', 'Data');
  String get accept => _or('accept', 'Accept');
  String get reject => _or('reject', 'Reject');
  String get recording => _or('recording', 'Recording...');
  String get email => _or('email', 'Email');
  String get phone => _or('phone', 'Phone number');
  String get emailPlaceholder => _or('emailPlaceholder', 'you@example.com');
  String get phonePlaceholder => _or('phonePlaceholder', '');
  String get thankYou => _or('thankYou', 'Thank you');
  String get recordedBody =>
      _or('recordedBody', 'Your consent preferences have been recorded.');
  String get refusedTitle => _or('refusedTitle', 'Refusal recorded');
  String get refusedBody => _or(
        'refusedBody',
        'We have recorded that you did not consent. You can close this page.',
      );
  String get errTickRequired => _or(
        'errTickRequired',
        'Please select all required items to continue.',
      );
  String get errOpenNotice =>
      _or('errOpenNotice', 'Open the privacy notice to continue.');
  String get errInvalidEmail =>
      _or('errInvalidEmail', 'Please enter a valid email address.');
  String get errInvalidPhone =>
      _or('errInvalidPhone', 'Please enter a valid phone number.');
  String get errCaptcha =>
      _or('errCaptcha', 'Please complete the verification to continue.');
  String get errRecordFailed => _or(
      'errRecordFailed', 'Could not record your consent. Please try again.');
  String get errNetwork =>
      _or('errNetwork', 'Network error. Please try again.');
}

/// A consent page as `GET /api/public/consent-point/{token}` describes it.
class ConsentPage {
  const ConsentPage({
    required this.token,
    required this.language,
    this.languages = const [],
    this.isRtl = false,
    this.identifierType = PageIdentifierType.email,
    this.defaultCountry,
    this.companyName = '',
    this.logoUrl,
    this.brandColor,
    this.intro = '',
    this.subtitle = '',
    this.statement = '',
    this.items = const [],
    this.noticeUrl,
    this.requireNoticeView = false,
    this.recordRefusals = false,
    this.requireCaptcha = false,
    this.hideLanguageSwitcher = false,
    this.identifierFieldMode = IdentifierFieldMode.editable,
    this.labels = const PageConsentLabels(),
    required this.hostedPageUrl,
    this.hostedPageReasons = const [],
  });

  /// Reads a consent-point answer; [apiUrl] makes its relative URLs absolute.
  factory ConsentPage.fromJson(Map<String, dynamic> json, {String? apiUrl}) {
    final base = trimTrailingSlash(apiUrl ?? defaultApiUrl);
    final branding = asMap(json['branding']);
    final presentation = asMap(branding['presentation']);
    final content = asMap(json['content']);
    final token = asString(json['token']);
    final language = asStringOrNull(json['lang']) ?? 'en';
    final notice = asStringOrNull(json['noticeUrl']);
    final logo = asString(branding['logoUrl']).trim();
    final country = asString(json['defaultCountry']).trim();
    return ConsentPage(
      token: token,
      language: language,
      languages: asMapList(json['languages'])
          .map(PageLanguage.fromJson)
          .whereType<PageLanguage>()
          .toList(growable: false),
      isRtl: asBool(json['isRtl']),
      identifierType: json['identifierType'] == 'phone'
          ? PageIdentifierType.phone
          : PageIdentifierType.email,
      defaultCountry: country.isEmpty ? null : country.toUpperCase(),
      companyName: asString(branding['companyName']),
      logoUrl: logo.isEmpty ? null : _absolute(base, logo),
      brandColor: tryParseHexColor(asStringOrNull(presentation['brandColor'])),
      intro: asString(content['intro']),
      subtitle: asString(content['subtitle']),
      statement: asString(content['statement']),
      items: asMapList(content['consentItems'])
          .map(PageConsentItem.fromJson)
          .whereType<PageConsentItem>()
          .toList(growable: false),
      noticeUrl: notice == null || notice.isEmpty
          ? null
          : noticeUriWithLanguage(_absolute(base, notice), language),
      requireNoticeView: asBool(presentation['requireNoticeView']),
      recordRefusals: asBool(json['recordRefusals']),
      requireCaptcha: asBool(json['requireCaptcha']),
      hideLanguageSwitcher: asBool(presentation['hideLanguageSwitcher']),
      identifierFieldMode: switch (presentation['identifierFieldMode']) {
        'readonly' => IdentifierFieldMode.readonly,
        'hidden' => IdentifierFieldMode.hidden,
        _ => IdentifierFieldMode.editable,
      },
      labels: PageConsentLabels.fromJson(content['ui']),
      hostedPageUrl: Uri.parse(
        '$base/portal/consent/${Uri.encodeComponent(token)}',
      ).replace(queryParameters: {'lang': language}),
      hostedPageReasons: hostedPageReasonsOf(json),
    );
  }

  final String token;

  /// The language the page was served in.
  final String language;
  final List<PageLanguage> languages;
  final bool isRtl;
  final PageIdentifierType identifierType;

  /// ISO 3166 alpha-2 for the visitor's IP country: where a phone country
  /// picker starts. It is never sent unless the person or the app chose it.
  final String? defaultCountry;
  final String companyName;
  final String? logoUrl;
  final Color? brandColor;
  final String intro;
  final String subtitle;
  final String statement;
  final List<PageConsentItem> items;

  /// The privacy notice in [language], absolute.
  final Uri? noticeUrl;

  /// The person must open the notice before consenting. ConsentIQ does not
  /// enforce this for SDK submissions, so the form does.
  final bool requireNoticeView;

  /// Whether a refusal is recorded; when false, `refuse` is refused.
  final bool recordRefusals;
  final bool requireCaptcha;
  final bool hideLanguageSwitcher;
  final IdentifierFieldMode identifierFieldMode;
  final PageConsentLabels labels;

  /// The hosted consent page, for the system browser.
  final Uri hostedPageUrl;

  /// Empty when this SDK can draw the page.
  final List<HostedPageReason> hostedPageReasons;

  bool get requiresHostedPage => hostedPageReasons.isNotEmpty;

  static String _absolute(String base, String url) =>
      url.startsWith('/') ? '$base$url' : url;
}

String trimTrailingSlash(String url) =>
    url.endsWith('/') ? url.substring(0, url.length - 1) : url;

List<HostedPageReason> hostedPageReasonsOf(Map<String, dynamic> json) {
  final fields = asMapList(asMap(json['branding'])['fields']);
  return [
    if (json['consentVariant'] == 'child') HostedPageReason.childPage,
    if (_hasTranslation(json['childrenStatementByLang']) ||
        _hasTranslation(json['disabledStatementByLang']))
      HostedPageReason.guardianGate,
    if (fields.any((f) => f['required'] == true))
      HostedPageReason.requiredFields,
  ];
}

// A translations column can also arrive as the JSON string it is stored as,
// or as one plain string.
bool _hasTranslation(Object? value) {
  if (value is String) {
    if (value.trim().isEmpty) return false;
    try {
      final decoded = jsonDecode(value);
      if (decoded is Map) return _hasTranslation(decoded);
    } on FormatException {
      return true;
    }
    return true;
  }
  if (value is Map) {
    return value.values.any((v) => v is String && v.trim().isNotEmpty);
  }
  return false;
}

/// What ConsentIQ recorded.
class RecordedPageConsent {
  const RecordedPageConsent({
    required this.consentId,
    required this.proofHash,
    required this.refusal,
    this.consent = const {},
  });

  final String consentId;
  final String proofHash;

  /// True when this records a refusal.
  final bool refusal;

  /// The server's `consent` object, as sent.
  final Map<String, dynamic> consent;
}

/// A page consent that could not be loaded or recorded. Decide on [code];
/// [message] is for logs and can change.
class PageConsentException implements Exception {
  const PageConsentException(this.code, this.message, {this.statusCode});

  /// One of `not_found`, `required_consent_missing`, `invalid_identifier`,
  /// `captcha_failed`, `delivery_disabled`, `refusals_not_recorded`,
  /// `identity_not_verified`, `rate_limited`, `refused`, `server`, `network`,
  /// or, refused before sending, `notice_not_opened` or
  /// `hosted_page_required`. [PageConsentForm] also reports
  /// `browser_unavailable` when it could not open the notice or hosted page.
  final String code;
  final String message;
  final int? statusCode;

  @override
  String toString() => 'PageConsentException($code): $message';
}

/// The device's language code; a test may replace it.
@visibleForTesting
String Function() deviceLanguage =
    () => PlatformDispatcher.instance.locale.languageCode;

/// The clock notice open times are taken and judged by; a test may replace
/// it.
DateTime Function() pageConsentClock = DateTime.now;

/// How long each page consent request may take: Android's 10 s to connect
/// plus 15 s to read. A test may replace it.
@visibleForTesting
Duration pageRequestTimeout = const Duration(seconds: 25);

const Duration _noticeMaxAge = Duration(hours: 24);
const Duration _noticeClockSkew = Duration(seconds: 60);

/// Whether ConsentIQ keeps a notice opened at [openedAt]: at most a day old,
/// and no more than a minute ahead of this device's clock. ConsentIQ quietly
/// drops any other time, so a consent would carry no notice evidence.
bool isNoticeOpenFresh(DateTime? openedAt) {
  if (openedAt == null) return false;
  final age = pageConsentClock().difference(openedAt);
  return age >= -_noticeClockSkew && age <= _noticeMaxAge;
}

/// `hi-IN` and `hi_IN` are `hi`.
String baseLanguage(String code) =>
    code.split(RegExp('[-_]')).first.toLowerCase();

final RegExp _emailShape = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');
final RegExp _phoneSeparators = RegExp(r'[\s().-]');
final RegExp _phoneDigits = RegExp(r'^\+?\d{7,15}$');

/// The local shape check the form and `submit` share; ConsentIQ has the
/// final word.
bool isValidPageIdentifier(String value, PageIdentifierType type) {
  final trimmed = value.trim();
  return switch (type) {
    PageIdentifierType.email => _emailShape.hasMatch(trimmed),
    PageIdentifierType.phone =>
      _phoneDigits.hasMatch(trimmed.replaceAll(_phoneSeparators, '')),
  };
}

/// Page consent: a named person (email or phone) agreeing to a consent page's
/// items under its privacy notice. Loads the page and records the decision
/// through `POST /api/public/collect`.
class PageConsent {
  PageConsent({
    required this.token,
    String apiUrl = defaultApiUrl,
    this.identityToken,
    bool debug = false,
    this.propertyKey,
    int? playIntegrityCloudProjectNumber,
    http.Client? client,
    CaptchaTokenSource? captchaTokenSource,
  })  : apiUrl = trimTrailingSlash(apiUrl),
        _client = client ?? http.Client(),
        _ownsClient = client == null,
        _captchaTokenSource = captchaTokenSource,
        _logger = ConsentIQLogger(debug: debug) {
    _attestation = _attestationFor(playIntegrityCloudProjectNumber, debug);
  }

  /// The consent page's token, from its link in the dashboard.
  final String token;
  final String apiUrl;

  /// Your server's signature for the person, sent unread (signed for the
  /// identifier, with the page token as its scope).
  final String? identityToken;

  /// The property's public key. Optional; on iOS it lets each submission
  /// carry an App Attest proof.
  final String? propertyKey;
  final http.Client _client;
  final bool _ownsClient;
  final CaptchaTokenSource? _captchaTokenSource;
  final ConsentIQLogger _logger;
  late final AppAttestation? _attestation;

  // App Attest keys are registered per property, so iOS proves only with the
  // property key; Play Integrity needs none.
  AppAttestation? _attestationFor(int? cloudProjectNumber, bool debug) {
    final key = propertyKey;
    if (key == null && defaultTargetPlatform == TargetPlatform.iOS) {
      return null;
    }
    return AppAttestation(
      server: ConsentIQApiClient(
        propertyKey: key ?? '',
        apiUrl: apiUrl,
        client: _client,
        debug: debug,
      ),
      apiUrl: apiUrl,
      propertyKey: key ?? '',
      playIntegrityCloudProjectNumber: cloudProjectNumber,
    );
  }

  static const Map<String, String> _headers = {
    'Content-Type': 'application/json',
    'Accept': 'application/json',
  };

  /// Loads the page in [language] (`hi-IN` asks for `hi`), or without one in
  /// the device's language unless the page turned the visitor's language off.
  /// A language the page does not offer falls back to its default.
  Future<ConsentPage> load({String? language}) async {
    final named = language != null && language.trim().isNotEmpty;
    final asked = baseLanguage(named ? language.trim() : deviceLanguage());
    final first = await _fetch(asked);
    // The server answers in English for a language the page does not offer,
    // not in the page's default.
    if (first.page.language == asked && (named || first.useBrowserLanguage)) {
      return first.page;
    }
    final fallback = first.defaultLanguage;
    if (fallback == null || fallback == first.page.language) return first.page;
    return (await _fetch(fallback)).page;
  }

  Future<({ConsentPage page, String? defaultLanguage, bool useBrowserLanguage})>
      _fetch(String language) async {
    _logger.log('Loading consent page ($language)');
    final uri = Uri.parse(
      '$apiUrl/api/public/consent-point/${Uri.encodeComponent(token)}',
    ).replace(queryParameters: {'lang': language});
    final http.Response response;
    try {
      response =
          await _client.get(uri, headers: _headers).timeout(pageRequestTimeout);
    } catch (e) {
      throw PageConsentException('network', 'No answer: ${describeError(e)}');
    }
    final json = _decode(response);
    final page = ConsentPage.fromJson(json, apiUrl: apiUrl);
    if (page.token.isEmpty) {
      throw PageConsentException(
        'server',
        'Unexpected response body',
        statusCode: response.statusCode,
      );
    }
    final presentation = asMap(asMap(json['branding'])['presentation']);
    final defaultLanguage = asStringOrNull(json['defaultLanguage']);
    _logger.log('Consent page loaded (${page.language})');
    return (
      page: page,
      defaultLanguage: defaultLanguage == null || defaultLanguage.isEmpty
          ? null
          : defaultLanguage,
      useBrowserLanguage: presentation['useBrowserLanguage'] != false,
    );
  }

  /// Records the person's choice of each item. Every required item must be
  /// granted. [noticeOpenedAt] is when they opened the privacy notice; it
  /// counts only when at most a day old and no more than a minute ahead.
  /// [phoneCountry] (ISO 3166 alpha-2, default [ConsentPage.defaultCountry])
  /// is sent with a phone typed without `+`; show it to the person.
  Future<RecordedPageConsent> submit(
    ConsentPage page, {
    required String identifier,
    required Map<String, bool> consents,
    DateTime? noticeOpenedAt,
    String? phoneCountry,
  }) async {
    _requireDrawable(page);
    final noticeFresh = isNoticeOpenFresh(noticeOpenedAt);
    if (page.requireNoticeView && !noticeFresh) {
      throw const PageConsentException(
        'notice_not_opened',
        'The privacy notice must be opened first',
      );
    }
    final chosen = {
      for (final item in page.items) item.id: consents[item.id] ?? false,
    };
    final missing = page.items.where((i) => i.isRequired && !chosen[i.id]!);
    if (missing.isNotEmpty) {
      throw const PageConsentException(
        'required_consent_missing',
        'Every required item must be granted',
      );
    }
    return _record(
      page,
      identifier: identifier,
      consents: chosen,
      refusal: false,
      noticeOpenedAt: noticeFresh ? noticeOpenedAt : null,
      phoneCountry: phoneCountry,
    );
  }

  /// Records that the person refused every item. Only on a page that records
  /// refusals (`recordRefusals`).
  Future<RecordedPageConsent> refuse(
    ConsentPage page, {
    required String identifier,
    String? phoneCountry,
  }) async {
    _requireDrawable(page);
    if (!page.recordRefusals) {
      throw const PageConsentException(
        'refusals_not_recorded',
        'This page does not record refusals',
      );
    }
    return _record(
      page,
      identifier: identifier,
      consents: {for (final item in page.items) item.id: false},
      refusal: true,
      phoneCountry: phoneCountry,
    );
  }

  void close() {
    if (_ownsClient) _client.close();
  }

  Future<RecordedPageConsent> _record(
    ConsentPage page, {
    required String identifier,
    required Map<String, bool> consents,
    required bool refusal,
    DateTime? noticeOpenedAt,
    String? phoneCountry,
  }) async {
    final value = identifier.trim();
    if (!isValidPageIdentifier(value, page.identifierType)) {
      throw const PageConsentException(
        'invalid_identifier',
        'The email or phone number is not valid',
      );
    }
    final isPhone = page.identifierType == PageIdentifierType.phone;
    final country = (phoneCountry ?? page.defaultCountry)?.trim().toUpperCase();
    final body = <String, Object?>{
      'token': page.token,
      if (isPhone) 'phone': value else 'email': value,
      if (isPhone &&
          country != null &&
          country.isNotEmpty &&
          !value.startsWith('+'))
        'phoneCountry': country,
      'consentItemConsents': consents,
      if (refusal) 'refusal': true,
      'mode': 'api',
      'lang': page.language,
      'nonce': const Uuid().v4(),
      if (noticeOpenedAt != null)
        'noticeOpenedMsAgo': math.max(
          0,
          pageConsentClock().difference(noticeOpenedAt).inMilliseconds,
        ),
      if (identityToken != null) 'identityToken': identityToken,
    };
    final tokenSource = _captchaTokenSource ??
        CaptchaController.forPage(captchaPageUrlForToken(apiUrl, page.token))
            .token;
    String? captchaToken;
    // ConsentIQ asks no captcha of a verified identity token.
    if (page.requireCaptcha && identityToken == null) {
      captchaToken = await _solve(tokenSource);
    }
    _logger.log(refusal ? 'Recording refusal' : 'Recording page consent');
    try {
      return await _post(body, captchaToken, refusal);
    } on _CaptchaRequired {
      if (captchaToken != null) throw _captchaFailed;
    } on PageConsentException catch (e) {
      // A page loaded before Require CAPTCHA was turned on is refused with 400.
      if (captchaToken != null || e.code != 'captcha_failed') rethrow;
    }
    captchaToken = await _solve(tokenSource);
    try {
      return await _post(body, captchaToken, refusal);
    } on _CaptchaRequired {
      throw _captchaFailed;
    }
  }

  void _requireDrawable(ConsentPage page) {
    if (!page.requiresHostedPage) return;
    throw PageConsentException(
      'hosted_page_required',
      'This page must be completed on the hosted page: '
          '${page.hostedPageReasons.map((r) => r.code).join(', ')}',
    );
  }

  static const PageConsentException _captchaFailed = PageConsentException(
    'captcha_failed',
    'The captcha was not solved',
  );

  Future<String> _solve(CaptchaTokenSource source) async {
    try {
      return await source();
    } catch (_) {
      _logger.warn(captchaFailedWarning);
      throw _captchaFailed;
    }
  }

  Future<RecordedPageConsent> _post(
    Map<String, Object?> body,
    String? captchaToken,
    bool refusal,
  ) async {
    final encoded = jsonEncode({
      ...body,
      if (captchaToken != null) 'captchaToken': captchaToken,
    });
    final attestation = _attestation;
    final signed = await attestation?.headers(encoded) ?? const {};
    final http.Response response;
    try {
      response = await _client
          .post(
            Uri.parse('$apiUrl/api/public/collect'),
            headers: {..._headers, ...signed},
            body: encoded,
          )
          .timeout(pageRequestTimeout);
    } catch (e) {
      throw PageConsentException('network', 'No answer: ${describeError(e)}');
    }
    if (response.statusCode == 428) {
      if (signed.isNotEmpty) await attestation?.attestedRequestWasChallenged();
      throw const _CaptchaRequired();
    }
    final json = _decode(response);
    if (signed.isNotEmpty) attestation?.attestedRequestWasAccepted();
    final consentId = asStringOrNull(json['consentId']);
    if (json['success'] != true || consentId == null) {
      throw PageConsentException(
        'server',
        'Unexpected response body',
        statusCode: response.statusCode,
      );
    }
    _logger.log('Page consent recorded');
    return RecordedPageConsent(
      consentId: consentId,
      proofHash: asString(json['proofHash']),
      refusal: refusal,
      consent: asMap(json['consent']),
    );
  }

  Map<String, dynamic> _decode(http.Response response) {
    final status = response.statusCode;
    Object? parsed;
    try {
      parsed = response.body.isEmpty ? null : jsonDecode(response.body);
    } on FormatException {
      parsed = null;
    }
    if (status >= 200 && status < 300) {
      if (parsed is Map) return asMap(parsed);
      throw PageConsentException(
        'server',
        'Unexpected response body',
        statusCode: status,
      );
    }
    throw pageConsentError(status, parsed);
  }
}

class _CaptchaRequired implements Exception {
  const _CaptchaRequired();
}

/// Maps a refused answer to its stable code, on the status, `errorCode` and
/// `field` only: the server's wording can change.
PageConsentException pageConsentError(int status, Object? body) {
  final data = body is Map ? asMap(body) : null;
  final errorCode = asStringOrNull(data?['errorCode']);
  final field = asStringOrNull(data?['field']);
  final detail =
      asStringOrNull(data?['detail']) ?? asStringOrNull(data?['error']);
  final message = detail == null || detail.isEmpty ? 'HTTP $status' : detail;
  PageConsentException error(String code) =>
      PageConsentException(code, message, statusCode: status);

  if (status == 404) return error('not_found');
  if (status == 429) return error('rate_limited');
  if (status >= 500) return error('server');
  if (status == 400) {
    if (errorCode == 'CAPTCHA_FAILED') return error('captcha_failed');
    if (errorCode == 'MISSING_REQUIRED_FIELD' &&
        field == 'consentItemConsents') {
      return error('required_consent_missing');
    }
    if ((errorCode == 'MISSING_REQUIRED_FIELD' ||
            errorCode == 'INVALID_INPUT') &&
        (field == 'email' || field == 'phone')) {
      return error('invalid_identifier');
    }
  }
  if (status == 403) {
    if (errorCode == 'IDENTITY_NOT_VERIFIED') {
      return error('identity_not_verified');
    }
    if (errorCode == 'FORBIDDEN' && field == 'mode') {
      return error('delivery_disabled');
    }
    if (errorCode == 'FORBIDDEN' && field == 'refusal') {
      return error('refusals_not_recorded');
    }
  }
  return error(status >= 400 && status < 500 ? 'refused' : 'server');
}
