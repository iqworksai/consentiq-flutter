import 'dart:async';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import 'captcha.dart';
import 'config.dart';
import 'consent_sheet.dart' show defaultPrimaryColor;
import 'countries.dart';
import 'device.dart';
import 'log.dart';
import 'page_consent.dart';
import 'web_view.dart';

/// A ready-made page consent form built on [PageConsent]: loads the page,
/// draws its items, notice link and email or phone field, and records the
/// decision. A page this SDK cannot draw (see [HostedPageReason]) goes to the
/// hosted page in the system browser, or to [onHostedPage] when given.
///
/// It scrolls on its own, so give it a bounded height, such as a [Scaffold]
/// body.
class PageConsentForm extends StatefulWidget {
  const PageConsentForm({
    super.key,
    required this.token,
    this.apiUrl = defaultApiUrl,
    this.language,
    this.identifier,
    this.identityToken,
    this.propertyKey,
    this.onRecorded,
    this.onError,
    this.onHostedPage,
    this.debug = false,
    this.client,
    this.captchaTokenSource,
  });

  /// The consent page's token.
  final String token;
  final String apiUrl;

  /// The language to open in (`hi-IN` opens `hi`). When null, the device's
  /// language unless the page turned the visitor's language off; the page's
  /// default when the page does not offer it.
  final String? language;

  /// The person's email or phone, when the app already knows it. The page's
  /// `identifierFieldMode` can then lock or hide the field.
  final String? identifier;

  /// Your server's signature for the person, sent unread.
  final String? identityToken;

  /// The property's public key; on iOS it adds an App Attest proof.
  final String? propertyKey;
  final ValueChanged<RecordedPageConsent>? onRecorded;

  /// Every failure to load or record, and `browser_unavailable` when a link
  /// could not open, after the form has shown it.
  final ValueChanged<PageConsentException>? onError;

  /// Called in place of opening [ConsentPage.hostedPageUrl] in the system
  /// browser.
  final ValueChanged<ConsentPage>? onHostedPage;
  final bool debug;
  final http.Client? client;
  final CaptchaTokenSource? captchaTokenSource;

  @override
  State<PageConsentForm> createState() => _PageConsentFormState();
}

class _PageConsentFormState extends State<PageConsentForm> {
  late PageConsent _pageConsent;
  late final TextEditingController _identifier =
      TextEditingController(text: widget.identifier ?? '');
  ConsentPage? _page;
  bool _loading = true;
  Map<String, bool> _choices = const {};
  DateTime? _noticeOpenedAt;
  String? _fieldError;
  String? _error;
  bool _submitting = false;
  bool _hostedOpened = false;
  Uri? _unopenedLink;
  RecordedPageConsent? _recorded;
  String? _country;
  int _loads = 0;
  int _person = 0;
  late final Future<bool> _televisionCheck = isTelevision();
  bool _television = false;

  @override
  void initState() {
    super.initState();
    _pageConsent = _create();
    unawaited(_load(widget.language, inBuild: true));
  }

  PageConsent _create() => PageConsent(
        token: widget.token,
        apiUrl: widget.apiUrl,
        identityToken: widget.identityToken,
        debug: widget.debug,
        propertyKey: widget.propertyKey,
        client: widget.client,
        captchaTokenSource: widget.captchaTokenSource,
      );

  @override
  void didUpdateWidget(PageConsentForm old) {
    super.didUpdateWidget(old);
    final newPerson = old.token != widget.token ||
        old.apiUrl != widget.apiUrl ||
        old.identifier != widget.identifier ||
        old.identityToken != widget.identityToken;
    if (newPerson ||
        old.propertyKey != widget.propertyKey ||
        old.client != widget.client) {
      _pageConsent.close();
      _pageConsent = _create();
    }
    if (newPerson) {
      _startOver();
      unawaited(_load(widget.language, inBuild: true));
    } else if (old.language != widget.language) {
      unawaited(_load(widget.language, inBuild: true));
    }
  }

  // Nothing of the previous person survives, the loaded page included, so a
  // failed load of a new token never leaves the old page submittable.
  void _startOver() {
    _person++;
    _page = null;
    _choices = const {};
    _noticeOpenedAt = null;
    _identifier.text = widget.identifier ?? '';
    _recorded = null;
    _fieldError = null;
    _error = null;
    _submitting = false;
    _hostedOpened = false;
    _unopenedLink = null;
    _country = null;
  }

  IdentifierFieldMode _fieldMode(ConsentPage page) =>
      (widget.identifier ?? '').trim().isEmpty
          ? IdentifierFieldMode.editable
          : page.identifierFieldMode;

  @override
  void dispose() {
    _pageConsent.close();
    _identifier.dispose();
    super.dispose();
  }

  // From initState and didUpdateWidget a build follows anyway, and setState
  // there would mark a widget dirty mid-build.
  Future<void> _load(String? language, {bool inBuild = false}) async {
    final attempt = ++_loads;
    void reset() {
      _loading = true;
      _error = null;
    }

    inBuild ? reset() : setState(reset);
    try {
      final page = await _pageConsent.load(language: language);
      final television = await _televisionCheck;
      if (!mounted || attempt != _loads) return;
      _television = television;
      if (_recorded != null) {
        setState(() => _loading = false);
        return;
      }
      final seed = page.defaultCountry;
      setState(() {
        _page = page;
        _loading = false;
        _choices = {
          for (final item in page.items) item.id: _choices[item.id] ?? false,
        };
        _country ??= isoCountries.containsKey(seed) ? seed : null;
      });
      if (page.requiresHostedPage && !_hostedOpened) {
        _hostedOpened = true;
        unawaited(_openHosted(page));
      }
    } on PageConsentException catch (e) {
      if (!mounted || attempt != _loads) return;
      setState(() {
        _loading = false;
        final page = _page;
        if (page != null) _error = page.labels.errNetwork;
      });
      widget.onError?.call(e);
    }
  }

  Future<void> _openHosted(ConsentPage page) async {
    final handler = widget.onHostedPage;
    if (handler != null) {
      handler(page);
      return;
    }
    if (_television) return;
    final url = page.hostedPageUrl;
    if (await _launch(url, 'the hosted consent page')) {
      if (mounted && _unopenedLink == url) setState(() => _unopenedLink = null);
    } else {
      _cannotOpen(url, 'the hosted consent page');
    }
  }

  // The notice counts as opened only once the system has opened it. Android
  // TV's browser stub accepts every web link and opens nothing, so a TV never
  // opens one.
  Future<void> _openNotice(Uri uri) async {
    if (_television) return;
    if (!await _launch(uri, 'the privacy notice')) {
      _cannotOpen(uri, 'the privacy notice');
      return;
    }
    if (!mounted) return;
    setState(() {
      _noticeOpenedAt = pageConsentClock();
      _unopenedLink = null;
    });
  }

  Future<bool> _launch(Uri uri, String what) async {
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        return true;
      }
      debugPrint('$logPrefix Could not open $what');
    } catch (e) {
      debugPrint('$logPrefix Could not open $what: ${describeError(e)}');
    }
    return false;
  }

  void _cannotOpen(Uri uri, String what) {
    if (!mounted) return;
    setState(() => _unopenedLink = uri);
    widget.onError?.call(
      PageConsentException('browser_unavailable', 'Could not open $what'),
    );
  }

  Future<void> _submit(ConsentPage page, {required bool refusal}) async {
    if (_submitting) return;
    final labels = page.labels;
    final isPhone = page.identifierType == PageIdentifierType.phone;
    final hidden = _fieldMode(page) == IdentifierFieldMode.hidden;
    final identifier = _identifier.text.trim();
    final invalid = isPhone ? labels.errInvalidPhone : labels.errInvalidEmail;
    void showInvalid() => hidden ? _error = invalid : _fieldError = invalid;
    setState(() {
      _error = null;
      _fieldError = null;
    });
    // Too old for ConsentIQ to keep: Accept waits for the notice to open again.
    if (!refusal &&
        _noticeOpenedAt != null &&
        !isNoticeOpenFresh(_noticeOpenedAt)) {
      setState(() => _noticeOpenedAt = null);
      if (page.requireNoticeView) return;
    }
    if (!refusal &&
        page.items.any((i) => i.isRequired && !(_choices[i.id] ?? false))) {
      setState(() => _error = labels.errTickRequired);
      return;
    }
    if (!isValidPageIdentifier(identifier, page.identifierType)) {
      setState(showInvalid);
      return;
    }
    // A country the person never saw is never sent.
    final country = hidden ? '' : _country ?? '';
    final person = _person;
    setState(() => _submitting = true);
    try {
      final recorded = refusal
          ? await _pageConsent.refuse(
              page,
              identifier: identifier,
              phoneCountry: country,
            )
          : await _pageConsent.submit(
              page,
              identifier: identifier,
              consents: Map.of(_choices),
              noticeOpenedAt: _noticeOpenedAt,
              phoneCountry: country,
            );
      if (!mounted || person != _person) return;
      setState(() => _recorded = recorded);
      widget.onRecorded?.call(recorded);
    } on PageConsentException catch (e) {
      if (!mounted || person != _person) return;
      setState(() {
        switch (e.code) {
          case 'invalid_identifier':
            showInvalid();
          case 'captcha_failed':
            _error = labels.errCaptcha;
          case 'network':
            _error = labels.errNetwork;
          case 'required_consent_missing':
            _error = labels.errTickRequired;
          case 'notice_not_opened':
            _error = labels.errOpenNotice;
          default:
            _error = labels.errRecordFailed;
        }
      });
      widget.onError?.call(e);
    } finally {
      if (mounted && person == _person) {
        setState(() => _submitting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return HiddenWebViewHost(child: _body(context));
  }

  Widget _body(BuildContext context) {
    final page = _page;
    if (_loading && page == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (page == null) {
      return _LoadFailed(
        message: const PageConsentLabels().errNetwork,
        onRetry: () => _load(widget.language),
      );
    }
    final primary = page.brandColor ?? defaultPrimaryColor;
    final appTheme = Theme.of(context);
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
    );
    final theme = appTheme.copyWith(
      colorScheme: appTheme.colorScheme.copyWith(
        primary: primary,
        onPrimary: Colors.white,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: primary,
          foregroundColor: Colors.white,
          shape: shape,
          padding: const EdgeInsets.symmetric(vertical: 14),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: appTheme.colorScheme.onSurface,
          shape: shape,
          padding: const EdgeInsets.symmetric(vertical: 14),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(foregroundColor: primary),
      ),
    );
    return Directionality(
      textDirection: page.isRtl ? TextDirection.rtl : TextDirection.ltr,
      child: Theme(
        data: theme,
        child: Builder(
          builder: (context) => SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _header(context, page),
                const SizedBox(height: 16),
                ..._content(context, page),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(BuildContext context, ConsentPage page) {
    final theme = Theme.of(context);
    final logo = page.logoUrl;
    final showLanguages = !page.hideLanguageSwitcher &&
        page.languages.length > 1 &&
        _recorded == null;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (logo != null) ...[
          Image.network(
            logo,
            height: 40,
            errorBuilder: (_, __, ___) => const SizedBox.shrink(),
          ),
          const SizedBox(width: 12),
        ],
        Expanded(
          child: Text(
            page.companyName,
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        if (showLanguages)
          PopupMenuButton<String>(
            key: const ValueKey('consentiq-page-language'),
            icon: const Icon(Icons.translate),
            enabled: !_submitting && !_loading,
            initialValue: page.language,
            onSelected: _load,
            itemBuilder: (_) => [
              for (final language in page.languages)
                PopupMenuItem<String>(
                  value: language.code,
                  child: Text(language.nativeName),
                ),
            ],
          ),
      ],
    );
  }

  List<Widget> _content(BuildContext context, ConsentPage page) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final labels = page.labels;
    final secondary = theme.textTheme.bodyMedium?.copyWith(
      color: scheme.onSurfaceVariant,
    );

    final recorded = _recorded;
    if (recorded != null) {
      return [
        Icon(Icons.check_circle, size: 48, color: scheme.primary),
        const SizedBox(height: 12),
        Text(
          recorded.refusal ? labels.refusedTitle : labels.thankYou,
          textAlign: TextAlign.center,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          recorded.refusal ? labels.refusedBody : labels.recordedBody,
          textAlign: TextAlign.center,
          style: secondary,
        ),
      ];
    }

    if (page.requiresHostedPage) {
      if (_television && widget.onHostedPage == null) {
        return [
          if (page.intro.isNotEmpty) Text(page.intro, style: secondary),
          const SizedBox(height: 16),
          Text(labels.openToContinue),
          _LinkText(page.hostedPageUrl),
        ];
      }
      return [
        if (page.intro.isNotEmpty) Text(page.intro, style: secondary),
        const SizedBox(height: 16),
        FilledButton(
          key: const ValueKey('consentiq-page-hosted'),
          onPressed: () => _openHosted(page),
          child: Text(labels.openToContinue),
        ),
        if (_unopenedLink == page.hostedPageUrl) _LinkText(page.hostedPageUrl),
      ];
    }

    final isPhone = page.identifierType == PageIdentifierType.phone;
    final fieldMode = _fieldMode(page);
    final notice = page.noticeUrl;
    final noticeBlocks = page.requireNoticeView && _noticeOpenedAt == null;
    final noticeShown = _television || _unopenedLink == notice;
    final busy = _submitting || _loading;
    return [
      if (page.intro.isNotEmpty) ...[
        Text(page.intro, style: secondary),
        const SizedBox(height: 8),
      ],
      for (final item in page.items)
        _ItemRow(
          key: ValueKey('consentiq-page-item-${item.id}'),
          item: item,
          labels: labels,
          value: _choices[item.id] ?? false,
          onChanged: busy
              ? null
              : (value) => setState(
                    () => _choices = {..._choices, item.id: value},
                  ),
        ),
      if (page.statement.isNotEmpty) ...[
        const SizedBox(height: 8),
        Text(page.statement, style: theme.textTheme.bodySmall),
      ],
      if (notice != null) ...[
        const SizedBox(height: 4),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: _television
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Text(
                    labels.viewNotice,
                    key: const ValueKey('consentiq-page-notice-label'),
                    style: theme.textTheme.bodyMedium,
                  ),
                )
              : InkWell(
                  key: const ValueKey('consentiq-page-notice'),
                  onTap: () => _openNotice(notice),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Text(
                      labels.viewNotice,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.primary,
                        fontWeight: FontWeight.w500,
                        decoration: TextDecoration.underline,
                        decorationColor: scheme.primary,
                      ),
                    ),
                  ),
                ),
        ),
        if (noticeShown) ...[
          _LinkText(notice),
          // Without the notice opened here the form cannot record, so the
          // person can finish on the hosted page on another device.
          if (page.requireNoticeView)
            _LinkText(
              page.hostedPageUrl,
              textKey: const ValueKey('consentiq-page-hosted-link'),
            ),
        ],
      ],
      if (fieldMode != IdentifierFieldMode.hidden) ...[
        const SizedBox(height: 16),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isPhone) ...[
              _CountryPicker(
                value: _country,
                onChanged:
                    busy ? null : (code) => setState(() => _country = code),
              ),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: TextField(
                key: const ValueKey('consentiq-page-identifier'),
                controller: _identifier,
                enabled: !busy && fieldMode != IdentifierFieldMode.readonly,
                keyboardType:
                    isPhone ? TextInputType.phone : TextInputType.emailAddress,
                autocorrect: false,
                textInputAction: TextInputAction.done,
                decoration: InputDecoration(
                  labelText: isPhone ? labels.phone : labels.email,
                  hintText: isPhone
                      ? labels.phonePlaceholder
                      : labels.emailPlaceholder,
                  errorText: _fieldError,
                  border: const OutlineInputBorder(),
                ),
              ),
            ),
          ],
        ),
      ],
      if (_error != null) ...[
        const SizedBox(height: 12),
        Text(
          _error!,
          style: theme.textTheme.bodyMedium?.copyWith(color: scheme.error),
        ),
      ],
      const SizedBox(height: 16),
      FilledButton(
        key: const ValueKey('consentiq-page-accept'),
        onPressed:
            busy || noticeBlocks ? null : () => _submit(page, refusal: false),
        child: Text(_submitting ? labels.recording : labels.accept),
      ),
      if (noticeBlocks) ...[
        const SizedBox(height: 8),
        Text(
          labels.errOpenNotice,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
      if (page.recordRefusals) ...[
        const SizedBox(height: 8),
        OutlinedButton(
          key: const ValueKey('consentiq-page-reject'),
          onPressed: busy ? null : () => _submit(page, refusal: true),
          child: Text(labels.reject),
        ),
      ],
    ];
  }
}

class _ItemRow extends StatelessWidget {
  const _ItemRow({
    super.key,
    required this.item,
    required this.labels,
    required this.value,
    required this.onChanged,
  });

  final PageConsentItem item;
  final PageConsentLabels labels;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final description = item.description;
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      value: value,
      onChanged: onChanged,
      title: Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(item.label),
          if (item.isRequired) _Tag(labels.tagRequired),
        ],
      ),
      subtitle: description == null && item.dataItems.isEmpty
          ? null
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (description != null) Text(description),
                if (item.dataItems.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      '${labels.dataItems}: ${item.dataItems.join(', ')}',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
              ],
            ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border.all(color: scheme.primary),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        child: Text(
          text,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: scheme.primary,
                fontWeight: FontWeight.w600,
              ),
        ),
      ),
    );
  }
}

final List<MapEntry<String, String>> _countriesByName =
    isoCountries.entries.toList()..sort((a, b) => a.value.compareTo(b.value));

/// The phone's country, shown by its ISO code and listed by name.
class _CountryPicker extends StatelessWidget {
  const _CountryPicker({required this.value, required this.onChanged});

  final String? value;
  final ValueChanged<String?>? onChanged;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 104,
      child: InputDecorator(
        decoration: const InputDecoration(
          border: OutlineInputBorder(),
          contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        ),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            key: const ValueKey('consentiq-page-country'),
            value: value,
            isExpanded: true,
            menuMaxHeight: 400,
            onChanged: onChanged,
            selectedItemBuilder: (_) => [
              for (final entry in _countriesByName) Text(entry.key),
            ],
            items: [
              for (final entry in _countriesByName)
                DropdownMenuItem<String>(
                  value: entry.key,
                  child: Text('${entry.value} (${entry.key})'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A link the system could not open, for the person to copy or type
/// elsewhere.
class _LinkText extends StatelessWidget {
  const _LinkText(
    this.uri, {
    this.textKey = const ValueKey('consentiq-page-link'),
  });

  final Uri uri;
  final Key textKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border.all(color: theme.colorScheme.outlineVariant),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: SelectableText(
            uri.toString(),
            key: textKey,
            textDirection: TextDirection.ltr,
            style: theme.textTheme.bodySmall,
          ),
        ),
      ),
    );
  }
}

class _LoadFailed extends StatelessWidget {
  const _LoadFailed({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 8),
            IconButton(
              key: const ValueKey('consentiq-page-retry'),
              icon: const Icon(Icons.refresh),
              onPressed: onRetry,
            ),
          ],
        ),
      ),
    );
  }
}
