import 'dart:async';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import 'captcha.dart';
import 'config.dart';
import 'consent_sheet.dart' show defaultPrimaryColor;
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

  /// The person's email or phone, when the app already knows it.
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
  int _loads = 0;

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
    if (old.token != widget.token ||
        old.apiUrl != widget.apiUrl ||
        old.identityToken != widget.identityToken ||
        old.propertyKey != widget.propertyKey ||
        old.client != widget.client) {
      _pageConsent.close();
      _pageConsent = _create();
      _recorded = null;
      _noticeOpenedAt = null;
      _hostedOpened = false;
      unawaited(_load(widget.language, inBuild: true));
    } else if (old.language != widget.language) {
      unawaited(_load(widget.language, inBuild: true));
    }
  }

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
      if (!mounted || attempt != _loads) return;
      setState(() {
        _page = page;
        _loading = false;
        _choices = {
          for (final item in page.items)
            item.id: item.isRequired || (_choices[item.id] ?? false),
        };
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
    final url = page.hostedPageUrl;
    if (await _launch(url, 'the hosted consent page')) {
      if (mounted && _unopenedLink == url) setState(() => _unopenedLink = null);
    } else {
      _cannotOpen(url, 'the hosted consent page');
    }
  }

  // The notice counts as opened only once the system has opened it.
  Future<void> _openNotice(Uri uri) async {
    if (!await _launch(uri, 'the privacy notice')) {
      _cannotOpen(uri, 'the privacy notice');
      return;
    }
    if (!mounted) return;
    setState(() {
      _noticeOpenedAt ??= DateTime.now();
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
    final identifier = _identifier.text.trim();
    setState(() {
      _error = null;
      _fieldError = null;
    });
    if (!isValidPageIdentifier(identifier, page.identifierType)) {
      setState(() => _fieldError =
          isPhone ? labels.errInvalidPhone : labels.errInvalidEmail);
      return;
    }
    setState(() => _submitting = true);
    try {
      final recorded = refusal
          ? await _pageConsent.refuse(page, identifier: identifier)
          : await _pageConsent.submit(
              page,
              identifier: identifier,
              consents: Map.of(_choices),
              noticeOpenedAt: _noticeOpenedAt,
            );
      if (!mounted) return;
      setState(() => _recorded = recorded);
      widget.onRecorded?.call(recorded);
    } on PageConsentException catch (e) {
      if (!mounted) return;
      setState(() {
        switch (e.code) {
          case 'invalid_identifier':
            _fieldError =
                isPhone ? labels.errInvalidPhone : labels.errInvalidEmail;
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
      if (mounted) setState(() => _submitting = false);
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
    final notice = page.noticeUrl;
    final noticeBlocks = page.requireNoticeView && _noticeOpenedAt == null;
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
          value: item.isRequired || (_choices[item.id] ?? false),
          onChanged: item.isRequired || busy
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
          child: InkWell(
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
        if (_unopenedLink == notice) _LinkText(notice),
      ],
      const SizedBox(height: 16),
      TextField(
        key: const ValueKey('consentiq-page-identifier'),
        controller: _identifier,
        enabled: !busy,
        keyboardType:
            isPhone ? TextInputType.phone : TextInputType.emailAddress,
        autocorrect: false,
        textInputAction: TextInputAction.done,
        decoration: InputDecoration(
          labelText: isPhone ? labels.phone : labels.email,
          hintText: isPhone ? labels.phonePlaceholder : labels.emailPlaceholder,
          errorText: _fieldError,
          border: const OutlineInputBorder(),
        ),
      ),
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

/// A link the system could not open, for the person to copy or type
/// elsewhere.
class _LinkText extends StatelessWidget {
  const _LinkText(this.uri);

  final Uri uri;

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
            key: const ValueKey('consentiq-page-link'),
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
