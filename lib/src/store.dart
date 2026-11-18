import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'http_client.dart';
import 'version.dart';
import 'plan_change.dart';
import 'brand_tokens.dart';
import 'marketing_consent.dart';

/// Onelo hosted Store (plans / checkout) flow.
///
/// Obtain via [Onelo.store]. Present the store by pushing [OneloStoreView], which
/// renders the plan selection IN AN IN-APP WEBVIEW and hands ONLY the Stripe CARD
/// page off to the SYSTEM BROWSER — a 1:1 port of Swift's `OneloAuthView`:
///   • plan selection + registration render in-app (branded, native-feeling);
///   • when the hosted page `window.open`s the checkout, [OneloStoreView]'s
///     `onCreateWindow` opens THAT (and only that) in the system browser, where
///     the buyer gets saved cards, wallets and reliable 3-D Secure;
///   • the card page redirects to `<scheme>://callback?code=…`, the OS deep-links
///     back into the app, [Onelo]'s app_links listener calls
///     [completeExternalCheckout], and the open [OneloStoreView] dismisses via
///     [onCheckoutReturn].
///
/// The developer needs only the callback scheme registered natively (the SAME one
/// OAuth already needs).
///
/// Example:
/// ```dart
/// Navigator.push(context, MaterialPageRoute(
///   builder: (_) => OneloStoreView(store: onelo.store,
///     onDismiss: () => Navigator.pop(context)),
/// ));
/// ```
class OneloStore {
  final String _apiUrl;
  final String _publishableKey;
  final String _callbackScheme;

  /// Returns the current access token, or null if not signed in. Sent (when
  /// present) so a returning buyer goes straight to checkout instead of re-auth.
  final Future<String?> Function() _getAccessToken;

  /// Exchanges the hosted-flow one-time `code` for a refreshed session (wired
  /// from [Onelo] to `OneloAuth.exchangeCode` → POST /api/sdk/auth/hosted-callback).
  final Future<void> Function(String code) _exchangeCode;

  /// Wired from `Onelo` to `OneloAuth.reportPlanChange` (#659).
  final void Function(PlanChange change)? _onPlanChange;

  /// The store view finished a code-less plan switch: reconcile the plan at
  /// once (#659) instead of waiting for the Event Stream.
  void reportSwitch(String reason) => _onPlanChange?.call(PlanChange.switched(reason));

  /// Supplies the stable per-install id sent as `X-Onelo-Instance-Id` (matches
  /// the other modules so the backend sees one instance identity).
  final Future<String> Function()? _getInstanceId;

  /// Supplies the app's bundle id / package name sent as `X-Bundle-Id`. The
  /// backend security gate 403s a LIVE app with registered bundle ids without it,
  /// so store-initiate / upgrade-initiate need it. Wired to OneloAuth.bundleId.
  final Future<String?> Function()? _getBundleId;

  /// Supplies the cached iOS App Attest JWT sent as `X-Attest-Token` (wired to
  /// OneloAttest.headerToken). Non-blocking; null / omitted off iOS.
  final Future<String?> Function()? _getAttestToken;

  /// Android twin of [_getAttestToken] — cached Play Integrity JWT sent as
  /// `X-Integrity-Token`. Wired to OneloAttest.integrityHeaderToken.
  final Future<String?> Function()? _getIntegrityToken;

  final http.Client _httpClient;

  /// #1077 — the App's language (`Onelo(language: …)`): the default `lang` of
  /// [initiateStoreFlow] and [initiateUpgradeFlow]. `null` sends the device
  /// language.
  final String? _language;

  /// Fires when the external-browser card checkout returns via the OS deep-link
  /// (see [completeExternalCheckout]). Broadcast so [OneloStoreView] can listen +
  /// dismiss. `true` = a purchase completed (code exchanged).
  final _checkoutReturn = StreamController<bool>.broadcast();

  OneloStore({
    required String apiUrl,
    required String publishableKey,
    required String callbackScheme,
    required Future<String?> Function() getAccessToken,
    required Future<void> Function(String code) exchangeCode,
    void Function(PlanChange change)? onPlanChange,
    Future<String> Function()? getInstanceId,
    Future<String?> Function()? getBundleId,
    Future<String?> Function()? getAttestToken,
    Future<String?> Function()? getIntegrityToken,
    http.Client? httpClient,
    String? language,
  })  : _apiUrl = apiUrl,
        _language = language,
        _publishableKey = publishableKey,
        _callbackScheme = callbackScheme,
        _getAccessToken = getAccessToken,
        _exchangeCode = exchangeCode,
        _onPlanChange = onPlanChange,
        _getInstanceId = getInstanceId,
        _getBundleId = getBundleId,
        _getAttestToken = getAttestToken,
        _getIntegrityToken = getIntegrityToken,
        _httpClient = httpClient ?? OneloHttpClient();

  /// Common security headers for the gated initiate endpoints: SDK version, the
  /// buyer's bearer token (when signed in), the per-install instance id, and the
  /// app bundle id. Shared by store-initiate + upgrade-initiate so both carry the
  /// SAME headers the backend security gate requires (X-Bundle-Id / instance id).
  Future<Map<String, String>> _securityHeaders() async {
    final headers = <String, String>{
      'X-Sdk-Version': oneloFlutterSdkVersion,
    };
    final token = await _getAccessToken();
    if (token != null) headers['Authorization'] = 'Bearer $token';
    final getId = _getInstanceId;
    if (getId != null) {
      try {
        headers['X-Onelo-Instance-Id'] = await getId();
      } catch (_) {}
    }
    final getBundle = _getBundleId;
    if (getBundle != null) {
      try {
        final bid = await getBundle();
        if (bid != null && bid.isNotEmpty) headers['X-Bundle-Id'] = bid;
      } catch (_) {}
    }
    // X-Attest-Token (iOS App Attest) on store-initiate / upgrade-initiate.
    // Non-blocking; omitted off iOS or before attestation completes.
    final getAttest = _getAttestToken;
    if (getAttest != null) {
      try {
        final at = await getAttest();
        if (at != null && at.isNotEmpty) headers['X-Attest-Token'] = at;
      } catch (_) {}
    }
    // X-Integrity-Token (Android Play Integrity) — Android twin of the block
    // above.
    final getIntegrity = _getIntegrityToken;
    if (getIntegrity != null) {
      try {
        final it = await getIntegrity();
        if (it != null && it.isNotEmpty) headers['X-Integrity-Token'] = it;
      } catch (_) {}
    }
    return headers;
  }

  /// The deep-link callback scheme this SDK uses (e.g. `myapp`) — the one the app
  /// registers natively and that the browser store checkout redirects back to.
  String get callbackScheme => _callbackScheme;

  /// Exchange a hosted-flow one-time `code` for a refreshed session. Public so a
  /// host that intercepts the store deep-link itself can complete the flow.
  Future<void> exchangeCode(String code) => _exchangeCode(code);

  /// Fires when the external-browser card checkout returns via the OS deep-link.
  /// [OneloStoreView] subscribes and dismisses itself. `true` = purchase completed.
  Stream<bool> get onCheckoutReturn => _checkoutReturn.stream;

  /// Called by [Onelo]'s app_links deep-link listener when the external browser
  /// card page redirects to `<scheme>://callback?code=…`. Exchanges the code for a
  /// refreshed session, then notifies any open [OneloStoreView] via
  /// [onCheckoutReturn]. Equivalent to Swift's `.onOpenURL → exchangeHostedCode`.
  Future<void> completeExternalCheckout(String code) async {
    try {
      await exchangeCode(code);
      if (!_checkoutReturn.isClosed) _checkoutReturn.add(true);
    } catch (_) {
      if (!_checkoutReturn.isClosed) _checkoutReturn.add(false);
      rethrow;
    }
  }

  /// Releases the return stream. Called by [Onelo.dispose].
  void dispose() => _checkoutReturn.close();

  /// Processes the store's return deep-link `<scheme>://callback?code=…`.
  /// Returns true when [uri] carries a `code` (a store/auth callback), false
  /// otherwise. Exchanges the one-time code for a refreshed session.
  Future<bool> handleStoreCallback(Uri uri) async {
    final code = uri.queryParameters['code'];
    if (code == null || code.isEmpty) return false;
    await exchangeCode(code);
    return true;
  }

  /// Fetches `GET /api/sdk/paywall/store-initiate` and returns the `store_url`.
  ///
  /// [lang] — the App's language for the hosted store. Omitted, the language
  /// the App passed to `Onelo(language:)` (#1077), else the device language
  /// (#1039); the backend picks the Page Language within the App Languages. The signed-in buyer's token
  /// (when available) is sent so a returning buyer skips re-auth; it is NOT
  /// required — the store also drives the pre-auth sign-up → buy path.
  ///
  /// Throws [OneloStoreInitiateException] on network or server errors.
  Future<String> initiateStoreFlow({String? lang}) async {
    final uri = Uri.parse('$_apiUrl/api/sdk/paywall/store-initiate').replace(
      queryParameters: {
        'key': _publishableKey,
        // The backend lowercases the scheme before storing, so the store's final
        // redirect is always lowercase. Send it lowercased so what we register
        // matches what comes back (same as the portal).
        'callback_scheme': _callbackScheme.toLowerCase(),
        'lang': lang ?? _language ?? OneloSignupMarketingConsent.deviceLanguage(),
      },
    );

    final headers = await _securityHeaders();

    final http.Response response;
    try {
      response = await _httpClient.get(uri, headers: headers);
    } catch (e) {
      throw OneloStoreInitiateException(
        'Network error while initiating store: $e',
      );
    }

    if (response.statusCode != 200) {
      throw OneloStoreInitiateException(
        'store-initiate returned ${response.statusCode}: ${response.body}',
        code: _extractErrorCode(response.body),
      );
    }

    final Map<String, dynamic> data;
    try {
      data = jsonDecode(response.body) as Map<String, dynamic>;
    } catch (_) {
      throw OneloStoreInitiateException('Invalid JSON from store-initiate');
    }
    OneloBrand.adopt(data); // #681: store-initiate carries brand_tokens

    final storeUrl = data['store_url'] as String?;
    if (storeUrl == null || storeUrl.isEmpty) {
      throw OneloStoreInitiateException(
        'store-initiate response missing store_url',
      );
    }

    return storeUrl;
  }

  /// Fetches `GET /api/sdk/paywall/upgrade-initiate` and returns the `upgrade_url`
  /// for a plan-blocked feature tap. The BACKEND decides the destination (single
  /// source of truth for billing state): an active subscriber gets the hosted
  /// "change plan" checkout with [plan] pinned (server-side proration, one click
  /// to confirm — the link NEVER executes the change); a user without a
  /// subscription gets the hosted store. Requires a signed-in session — the
  /// caller ([Onelo.openUpgrade]) checks that first.
  ///
  /// [plan] — the plan SLUG to pin (from `feature.requiredPlan` / an upsell CTA).
  /// [lang] — the App's language for the page. Omitted, the language the App
  /// passed to `Onelo(language:)` (#1077), else the device language (#1039).
  ///
  /// Throws [OneloStoreInitiateException] on network or server errors. 1:1 with
  /// Swift `Onelo.openUpgrade(forPlan:)` + Android `openUpgrade` (same endpoint).
  Future<String> initiateUpgradeFlow({required String plan, String? lang}) async {
    final uri = Uri.parse('$_apiUrl/api/sdk/paywall/upgrade-initiate').replace(
      queryParameters: {
        'key': _publishableKey,
        'plan': plan,
        // Lowercased for the same reason as the store: the backend lowercases the
        // scheme before storing, so the final redirect is lowercase.
        'callback_scheme': _callbackScheme.toLowerCase(),
        'lang': lang ?? _language ?? OneloSignupMarketingConsent.deviceLanguage(),
      },
    );

    final headers = await _securityHeaders();

    final http.Response response;
    try {
      response = await _httpClient.get(uri, headers: headers);
    } catch (e) {
      throw OneloStoreInitiateException(
        'Network error while initiating upgrade: $e',
      );
    }

    if (response.statusCode != 200) {
      throw OneloStoreInitiateException(
        'upgrade-initiate returned ${response.statusCode}: ${response.body}',
        code: _extractErrorCode(response.body),
      );
    }

    final Map<String, dynamic> data;
    try {
      data = jsonDecode(response.body) as Map<String, dynamic>;
    } catch (_) {
      throw OneloStoreInitiateException('Invalid JSON from upgrade-initiate');
    }
    OneloBrand.adopt(data); // #681: upgrade-initiate carries brand_tokens

    final upgradeUrl = data['upgrade_url'] as String?;
    if (upgradeUrl == null || upgradeUrl.isEmpty) {
      throw OneloStoreInitiateException(
        'upgrade-initiate response missing upgrade_url',
      );
    }

    return upgradeUrl;
  }

  /// Machine-readable error code from an error body, or null.
  ///
  /// FastAPI wraps a dict `detail` as `{"detail": {"error": …}}`, hand-rolled
  /// handlers return a flat `{"error": …}`, and `HTTPException(detail="…")` yields
  /// a plain string — all three reach the SDK, so read them in that order.
  static String? _extractErrorCode(String body) {
    try {
      final data = jsonDecode(body);
      if (data is! Map) return null;
      final flat = data['error'];
      if (flat is String) return flat;
      final detail = data['detail'];
      if (detail is Map && detail['error'] is String) {
        return detail['error'] as String;
      }
      if (detail is String) return detail;
      return null;
    } catch (_) {
      return null;
    }
  }
}

/// Thrown when the store-initiate request fails (network or server error).
class OneloStoreInitiateException implements Exception {
  final String message;

  /// Backend error code when the response carried one, e.g.
  /// `in_app_store_not_allowed` (409 — the tenant's Access Gate hides the in-app
  /// store because the app ships through an Apple store, guideline 3.1.1).
  /// Null for network failures and unparsable bodies; unknown codes pass through
  /// verbatim so a new backend code never breaks the SDK.
  final String? code;

  const OneloStoreInitiateException(this.message, {this.code});

  /// True when the store is unavailable because of the Apple in-app store gate.
  bool get isInAppStoreNotAllowed => code == 'in_app_store_not_allowed';

  @override
  String toString() => code == null
      ? 'OneloStoreInitiateException: $message'
      : 'OneloStoreInitiateException($code): $message';
}
