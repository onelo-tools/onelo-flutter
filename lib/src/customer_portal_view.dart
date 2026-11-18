import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:url_launcher/url_launcher.dart';
import 'customer_portal.dart';
import 'webview_bridge.dart';
import 'brand_tokens.dart';
import 'texts.dart';

/// Full-screen widget that renders the Onelo hosted Customer Portal IN AN IN-APP
/// WEBVIEW and hands ONLY the Stripe CARD page (from a portal "Change plan") off to
/// the SYSTEM BROWSER — a 1:1 port of Swift's `OneloCustomerPortalView`.
///
/// Uses `flutter_inappwebview` for its [InAppWebView.onCreateWindow] callback (the
/// equivalent of Swift's `WKUIDelegate.createWebViewWith`): the portal management
/// screen (cancel, receipts, change-plan selection) stays in-app; when it
/// `window.open`s the checkout, THAT is opened in the system browser. Receipt /
/// Stripe-invoice links (foreign hosts) also open externally. The portal's "Done"
/// deep-link `<scheme>://callback?source=portal` is caught in-WebView; the card's
/// return from the external browser arrives via [Onelo]'s app_links listener →
/// [OneloCustomerPortal.completeExternalReturn] → [OneloCustomerPortal.onPortalReturn].
///
/// ```dart
/// Navigator.push(context, MaterialPageRoute(
///   builder: (_) => OneloCustomerPortalView(
///     portal: onelo.customerPortal,
///     onDismiss: () => Navigator.pop(context),
///   ),
/// ));
/// ```
class OneloCustomerPortalView extends StatefulWidget {
  final OneloCustomerPortal portal;

  /// Called when the portal flow is complete (Done, ✕, error Close, or the
  /// external card returned). The widget does NOT pop itself.
  final VoidCallback onDismiss;

  /// `OneloPortalIntent.changePlan` opens the portal straight into the plan
  /// picker (#606). `null` opens the management home.
  final OneloPortalIntent? intent;

  /// An already-minted hosted URL to load instead of a fresh portal — the
  /// store, plan switch or portal that [Onelo.openUpgrade] resolved (#606).
  /// Renewal still mints a portal.
  final String? url;

  const OneloCustomerPortalView({
    super.key,
    required this.portal,
    required this.onDismiss,
    this.intent,
    this.url,
  });

  @override
  State<OneloCustomerPortalView> createState() =>
      _OneloCustomerPortalViewState();
}

class _OneloCustomerPortalViewState extends State<OneloCustomerPortalView> {
  String? _portalUrl;
  String? _hostedHost;
  String? _errorMessage;
  StreamSubscription<void>? _returnSub;

  /// #40 Phase 2 — true once the hosted portal posts `onelo:ready`. From then on
  /// its OWN canonical ✕ owns the close affordance, so the native fail-safe ✕ is
  /// hidden.
  bool _hostedReady = false;

  /// #44 — armed ~3.5s after mount. The native fail-safe ✕ shows ONLY after this
  /// grace WITHOUT a ready signal (a stuck load), or on a load error, so a normal
  /// fast load (which posts `onelo:ready` first) never flashes it.
  bool _failsafeTimedOut = false;
  Timer? _failsafeTimer;

  /// #40 Phase 2 — the hosted portal mounted → hide the native fail-safe ✕.
  void _onHostedReady() {
    if (_hostedReady) return;
    _failsafeTimer?.cancel();
    if (mounted) setState(() => _hostedReady = true);
  }

  /// Single-shot dismiss guard — onDismiss (→ Navigator.pop) fires from the Done
  /// deep-link, the external-card return, ✕ and error Close; two in one turn would
  /// pop twice and unwind the host route.
  bool _dismissed = false;
  void _dismiss() {
    if (_dismissed || !mounted) return;
    _dismissed = true;
    // #606 — re-read the entitlement so the app sees a plan bought or changed
    // here. Fire-and-forget: the host pops the route right away.
    unawaited(widget.portal.notifyClosed());
    widget.onDismiss();
  }

  @override
  void initState() {
    super.initState();
    // "Change plan" → card completes in the EXTERNAL browser and returns via the
    // OS deep-link; Onelo's app_links listener → portal.completeExternalReturn.
    _returnSub = widget.portal.onPortalReturn.listen((_) => _dismiss());
    // #44 — arm the fail-safe ✕ only after a ~3.5s grace, so a normal fast load
    // (which posts `onelo:ready` first) never flashes it; a stuck load still gets
    // a way out.
    _failsafeTimer = Timer(const Duration(milliseconds: 3500), () {
      if (mounted && !_hostedReady) setState(() => _failsafeTimedOut = true);
    });
    _loadPortal();
  }

  Future<void> _loadPortal() async {
    try {
      final url = widget.url ??
          await widget.portal.initiateCustomerPortal(intent: widget.intent);
      if (!mounted) return;
      setState(() {
        _portalUrl = url;
        _hostedHost = Uri.tryParse(url)?.host;
      });
    } catch (e) {
      if (!mounted) return;
      // #1077 — the App User sees a message in the Page Language; the raw
      // error (status, body) is logged for the developer.
      setState(() => _errorMessage = oneloAppUserMessage(e, context: 'OneloCustomerPortalView'));
    }
  }

  /// = Swift `decidePolicyFor`. The portal's return deep-link
  /// `<scheme>://callback?source=portal[&event=…]` (Done / hard account event) is
  /// caught here; the module decides whether to clear the session. Foreign http(s)
  /// hosts (receipt / invoice PDFs) open in the system browser.
  Future<NavigationActionPolicy> _shouldOverride(
    InAppWebViewController controller,
    NavigationAction action,
  ) async {
    final uri = action.request.url;
    if (uri == null) return NavigationActionPolicy.ALLOW;
    final scheme = uri.scheme.toLowerCase();

    if (scheme == widget.portal.callbackScheme.toLowerCase()) {
      await widget.portal.handlePortalCallback(uri);
      _dismiss();
      return NavigationActionPolicy.CANCEL;
    }

    // THE CARD PAGE ("Change plan" → checkout) → system browser. It's reached via a
    // TOP-LEVEL nav (not window.open), so match by URL: the Onelo-branded card page
    // (`/store/pay`, `/paywall`, same host) or Stripe Hosted Checkout
    // (`*.stripe.com`). The portal management screen + plan selection stay in-app.
    if ((scheme == 'http' || scheme == 'https') && _isCheckoutUrl(uri)) {
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
        return NavigationActionPolicy.CANCEL;
      }
    }

    // Foreign http(s) links (Stripe receipt / invoice PDFs, target=_blank) → system
    // browser so they don't strand the portal WebView. Same-host stays in-app.
    if ((scheme == 'http' || scheme == 'https') &&
        _hostedHost != null &&
        uri.host.isNotEmpty &&
        uri.host != _hostedHost) {
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
        return NavigationActionPolicy.CANCEL;
      }
    }
    return NavigationActionPolicy.ALLOW;
  }

  /// The Stripe payment surface — the Onelo-branded card page (`/store/pay`,
  /// `/paywall`) or Stripe Hosted Checkout (`*.stripe.com`). Diverted to the
  /// system browser; the portal management screen + plan selection stay in-app.
  bool _isCheckoutUrl(Uri uri) {
    if (uri.host.toLowerCase().contains('stripe.com')) return true;
    final p = uri.path;
    return p.startsWith('/store/pay') || p.startsWith('/paywall');
  }

  /// = Swift `createWebViewWith`. The portal `window.open`s the Stripe card page
  /// (a "Change plan"): open it in the system browser, refuse the in-app popup.
  Future<bool> _onCreateWindow(
    InAppWebViewController controller,
    CreateWindowAction action,
  ) async {
    final uri = action.request.url;
    if (uri != null && await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
    return false;
  }

  @override
  void dispose() {
    _returnSub?.cancel();
    _failsafeTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // #681 — every piece of chrome from the brand tokens; rebuilt when an
    // initiate response refreshes them.
    return ValueListenableBuilder<OneloBrandTokens>(
      valueListenable: OneloBrand.notifier,
      builder: (context, t, _) => _buildChrome(t),
    );
  }

  Widget _buildChrome(OneloBrandTokens t) {
    return Scaffold(
      backgroundColor: t.pageBgColor,
      body: SafeArea(
        child: Stack(
          children: [
            if (_portalUrl != null)
              InAppWebView(
                initialUrlRequest: URLRequest(url: WebUri(_portalUrl!)),
                // Marks this as a native container (window.OneloFlutter) + overrides
                // window.open to divert the Stripe card ("Change plan") to the system
                // browser (immune to flutter_inappwebview's null-URL onCreateWindow bug).
                // withReadyRelay: forward the hosted portal's `onelo:ready`
                // postMessage → the oneloReady handler → hide the native ✕.
                // withRenewRelay: the page asks for a fresh portal when its
                // token dies (#613 / #614); the SDK answers with one.
                initialUserScripts: oneloBridgeUserScripts(withReadyRelay: true, withRenewRelay: true),
                onWebViewCreated: (controller) {
                  registerOneloExternalOpenHandler(controller);
                  registerOneloReadyHandler(controller, _onHostedReady);
                  registerOneloRenewHandler(controller, (requestId) async {
                    // Only a page still on the portal's origin may receive a
                    // fresh portal (a bearer credential).
                    final current = await controller.getUrl();
                    if (!oneloSameOrigin(current?.uriValue, _portalUrl)) return null;
                    return widget.portal.renewReply(requestId);
                  });
                },
                initialSettings: InAppWebViewSettings(
                  transparentBackground: true,
                  supportMultipleWindows: true,
                  javaScriptCanOpenWindowsAutomatically: true,
                  useShouldOverrideUrlLoading: true,
                ),
                shouldOverrideUrlLoading: _shouldOverride,
                onCreateWindow: _onCreateWindow,
                onReceivedError: (controller, request, error) {
                  if (mounted && request.isForMainFrame == true) {
                    debugPrint('[OneloCustomerPortalView] load failed: ${error.description}');
                    setState(() => _errorMessage = OneloText.connectionProblem.text);
                  }
                },
              ),

            if (_portalUrl == null && _errorMessage == null)
              Center(child: CircularProgressIndicator(color: t.brandColor, backgroundColor: t.spinnerTrackColor)),

            if (_errorMessage != null)
              OneloBrandedErrorView(
                tokens: t,
                message: _errorMessage!,
                buttonLabel: OneloText.close.text,
                onPressed: _dismiss,
              ),

            // #40 Phase 2 + #44 — the native ✕ is a FAIL-SAFE only. The canonical
            // ✕ is rendered by the hosted portal page; this one shows ONLY while
            // that can't exist yet: after a ~3.5s grace WITHOUT `onelo:ready` (a
            // stuck load) OR on a load error. Hidden the moment the hosted page
            // posts `onelo:ready`. Portal close still routes through `source=portal`
            // (handled in _shouldOverride) — only the ✕'s VISIBILITY changed here.
            if (!_hostedReady && (_failsafeTimedOut || _errorMessage != null))
              Positioned(
                top: 8,
                right: 8,
                child: IconButton(
                  icon: Icon(Icons.close, color: t.textColor, semanticLabel: OneloText.close.text),
                  onPressed: _dismiss,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
