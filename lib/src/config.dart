import 'consent_state.dart';

enum ConsentScope { all, required }

class ConsentAcceptEvent {
  const ConsentAcceptEvent({required this.scope, required this.consent});

  /// Always [ConsentScope.all] in this SDK; there is no accept-required path.
  final ConsentScope scope;
  final ConsentState consent;
}

class ConsentRejectEvent {
  const ConsentRejectEvent({required this.consent});

  final ConsentState consent;
}

class ConsentSaveEvent {
  const ConsentSaveEvent({required this.consent});

  final ConsentState consent;
}

/// A failure the SDK recovered from. The app keeps running.
/// Sent as `subjectSource` with a subject id the app chose, never with one
/// the SDK generated.
const String siteSubjectSource = 'site';

/// ConsentIQ refuses a subject id containing ':', which would let it pose as
/// an id of another kind.
const String invalidSubjectIdMessage =
    "ConsentIQ subjectId may not contain ':'";

bool isValidSubjectId(String subjectId) => !subjectId.contains(':');

class ConsentIQError {
  const ConsentIQError({
    required this.source,
    required this.code,
    this.message,
  });

  /// What failed: `tcf` for the IAB TCF page and its keys, `consent` for a
  /// submission ConsentIQ refused, `config` for the property config or an
  /// option it cannot use.
  final String source;

  /// The failure, such as `timeout`, `load`, `key-store`, the hosted page's
  /// own code, `refused` for a 403, or `invalid-subject-id`. A property
  /// config that could not be fetched is `config`, `load`.
  final String code;

  /// The server's own words, when it gave any.
  final String? message;

  @override
  String toString() => 'ConsentIQError($source: $code)';
}

typedef ConsentChangeCallback = void Function(
    ConsentState consent, MarketingConsentState marketingConsent);
typedef ConsentAcceptCallback = void Function(ConsentAcceptEvent event);
typedef ConsentRejectCallback = void Function(ConsentRejectEvent event);
typedef ConsentSaveCallback = void Function(ConsentSaveEvent event);
typedef ConsentErrorCallback = void Function(ConsentIQError error);

const String defaultApiUrl = 'https://consent.iqworks.ai';

class ConsentIQConfig {
  const ConsentIQConfig({
    required this.propertyKey,
    this.apiUrl = defaultApiUrl,
    this.subjectId,
    this.autoGenerateSubjectId = true,
    this.language,
    this.autoShow = true,
    this.debug = false,
    this.identityToken,
    this.playIntegrityCloudProjectNumber,
    this.onConsentChange,
    this.onOpen,
    this.onAccept,
    this.onReject,
    this.onSave,
    this.onClose,
    this.onError,
  });

  /// The property's public key from the ConsentIQ dashboard.
  final String propertyKey;
  final String apiUrl;

  /// A subject id supplied by the app. When null and [autoGenerateSubjectId]
  /// is true, a UUID is generated once and persisted. It may not contain
  /// ':'. The SDK marks it as the app's own (`subjectSource: "site"`), so
  /// ConsentIQ keeps it apart from generated ids.
  final String? subjectId;
  final bool autoGenerateSubjectId;

  /// Overrides the property's default language.
  final String? language;

  /// Show the sheet on init when no consent has been recorded.
  final bool autoShow;
  final bool debug;

  /// Your server's signature for this person, sent with every submission
  /// unread. ConsentIQ verifies it and marks the record verified by your
  /// organization. Sign it on your server, never in the app.
  final String? identityToken;

  /// Only for an app also distributed outside Google Play: the Google Cloud
  /// project number linked to it. A Play app needs none.
  final int? playIntegrityCloudProjectNumber;

  /// Fires after every recorded write.
  final ConsentChangeCallback? onConsentChange;

  /// Fires whenever the sheet is shown, on init or through `showSheet()`.
  final void Function()? onOpen;
  final ConsentAcceptCallback? onAccept;
  final ConsentRejectCallback? onReject;
  final ConsentSaveCallback? onSave;

  /// Fires only when the visitor backs out of the sheet without answering.
  final void Function()? onClose;

  /// Fires when the SDK hits a failure it recovers from, such as the IAB TCF
  /// page failing to load, after which the consent sheet is used instead.
  final ConsentErrorCallback? onError;
}
