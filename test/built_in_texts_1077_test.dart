// #1077 — the Flutter SDK's own texts follow the App User's Page Language
// (ADR-0043). The SDK never chooses it: `/api/sdk/config` is asked with the
// App's language (or the device language) plus the device locales as
// Accept-Language and answers `page_language`, chosen in Python. Same
// scenarios as Swift (#1074) and Android (#1075).
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:onelo/onelo.dart';
import 'package:onelo/src/client.dart';
import 'package:onelo/src/texts.dart';

class FakeSecureStorage implements FlutterSecureStorage {
  final Map<String, String> data = {};

  @override
  Future<String?> read({required String key, IOSOptions? iOptions, AndroidOptions? aOptions, LinuxOptions? lOptions, WebOptions? webOptions, MacOsOptions? mOptions, WindowsOptions? wOptions}) async => data[key];

  @override
  Future<void> write({required String key, required String? value, IOSOptions? iOptions, AndroidOptions? aOptions, LinuxOptions? lOptions, WebOptions? webOptions, MacOsOptions? mOptions, WindowsOptions? wOptions}) async {
    if (value == null) {
      data.remove(key);
    } else {
      data[key] = value;
    }
  }

  @override
  Future<void> delete({required String key, IOSOptions? iOptions, AndroidOptions? aOptions, LinuxOptions? lOptions, WebOptions? webOptions, MacOsOptions? mOptions, WindowsOptions? wOptions}) async => data.remove(key);

  @override
  Future<bool> containsKey({required String key, IOSOptions? iOptions, AndroidOptions? aOptions, LinuxOptions? lOptions, WebOptions? webOptions, MacOsOptions? mOptions, WindowsOptions? wOptions}) async => data.containsKey(key);

  @override
  Future<Map<String, String>> readAll({IOSOptions? iOptions, AndroidOptions? aOptions, LinuxOptions? lOptions, WebOptions? webOptions, MacOsOptions? mOptions, WindowsOptions? wOptions}) async => Map.unmodifiable(data);

  @override
  Future<void> deleteAll({IOSOptions? iOptions, AndroidOptions? aOptions, LinuxOptions? lOptions, WebOptions? webOptions, MacOsOptions? mOptions, WindowsOptions? wOptions}) async => data.clear();

  @override
  AndroidOptions get aOptions => AndroidOptions.defaultOptions;
  @override
  IOSOptions get iOptions => IOSOptions.defaultOptions;
  @override
  LinuxOptions get lOptions => LinuxOptions.defaultOptions;
  @override
  MacOsOptions get mOptions => MacOsOptions.defaultOptions;
  @override
  WebOptions get webOptions => WebOptions.defaultOptions;
  @override
  WindowsOptions get wOptions => WindowsOptions.defaultOptions;
  @override
  void registerListener({required String key, required ValueChanged<String?> listener}) {}
  @override
  void unregisterListener({required String key, required ValueChanged<String?> listener}) {}
  @override
  void unregisterAllListenersForKey({required String key}) {}
  @override
  void unregisterAllListeners() {}
  @override
  Future<bool> isCupertinoProtectedDataAvailable() => Future.value(false);
  @override
  Stream<bool> get onCupertinoProtectedDataAvailabilityChanged => const Stream.empty();
}

/// Answers `/api/sdk/config` with [config] (or [configStatus]) and
/// `/flow/init` with [flowStatus]; records every request.
class _Backend {
  _Backend({this.config = const {}, this.configStatus = 200, this.flowStatus = 403});

  final Map<String, dynamic> config;
  final int configStatus;
  final int flowStatus;
  final List<http.Request> requests = [];

  late final http.Client client = MockClient((req) async {
    requests.add(req);
    final path = req.url.path;
    if (path.endsWith('/api/sdk/config')) return http.Response(jsonEncode(config), configStatus);
    if (path.endsWith('/flow/init')) return http.Response('{"detail":"nope"}', flowStatus);
    if (path.endsWith('/store-initiate')) return http.Response('{"store_url":"https://st.test/store"}', 200);
    if (path.endsWith('/upgrade-initiate')) return http.Response('{"upgrade_url":"https://st.test/up"}', 200);
    if (path.endsWith('/waitlist/join')) return http.Response('{"ok":true,"position":1}', 200);
    return http.Response('{}', 200);
  });

  http.Request last(String suffix) => requests.lastWhere((r) => r.url.path.endsWith(suffix));
}

OneloAuth _auth(_Backend backend, {String? language, FakeSecureStorage? storage}) => OneloAuth(
      config: OneloConfig(
        publishableKey: 'pk_test',
        apiUrl: 'https://example.com',
        callbackScheme: 'myapp',
        language: language,
      ),
      storage: storage ?? FakeSecureStorage(),
      httpClient: backend.client,
    );

void main() {
  tearDown(OneloPageLanguage.reset);

  group('the text table', () {
    test('every built-in text exists in all eight languages', () {
      expect(OneloPageLanguage.supported, ['en', 'pl', 'de', 'fr', 'es', 'it', 'pt', 'nl']);
      for (final lang in OneloPageLanguage.supported) {
        final row = OneloText.table[lang];
        expect(row, isNotNull, reason: lang);
        for (final key in OneloText.values) {
          expect(row![key], isNotNull, reason: '$lang.${key.name}');
          expect(row[key]!.trim(), isNotEmpty, reason: '$lang.${key.name}');
        }
      }
    });

    test('placeholders survive translation', () {
      for (final lang in OneloPageLanguage.supported) {
        expect(OneloText.badgeAvailableIn.textIn(lang), contains('{plan}'), reason: lang);
      }
    });

    test('Onelo\'s own words are translated, not copied from English', () {
      for (final lang in OneloPageLanguage.supported.where((l) => l != 'en')) {
        for (final key in [OneloText.close, OneloText.tryAgain, OneloText.somethingWentWrong, OneloText.badgeComingSoon]) {
          expect(key.textIn(lang), isNot(key.textIn('en')), reason: '$lang.${key.name}');
        }
      }
    });

    test('the badges use the hosted pages\' words, the same as Swift and Android', () {
      // hosted-notice-i18n.ts lockComingSoon/lockAvailableIn; store-i18n.ts changePlan.
      const pinned = {
        'en': ['New', 'Beta', 'Coming soon', 'Available in {plan}', 'Change plan'],
        'de': ['Neu', 'Beta', 'Demnächst verfügbar', 'Verfügbar im Plan {plan}', 'Plan ändern'],
        'es': ['Nuevo', 'Beta', 'Próximamente', 'Disponible en el plan {plan}', 'Cambiar plan'],
      };
      pinned.forEach((lang, words) {
        expect([
          OneloText.badgeNew.textIn(lang),
          OneloText.badgeBeta.textIn(lang),
          OneloText.badgeComingSoon.textIn(lang),
          OneloText.badgeAvailableIn.textIn(lang),
          OneloText.badgeUpgrade.textIn(lang),
        ], words, reason: lang);
      });
    });

    test('the badges match the hosted page in the other languages', () {
      expect(OneloText.badgeComingSoon.textIn('de'), 'Demnächst verfügbar');
      expect(OneloText.badgeAvailableIn.textIn('pl'), 'Dostępne w planie {plan}');
      expect(OneloText.badgeAvailableIn.textIn('fr'), 'Disponible avec le plan {plan}');
      expect(OneloText.badgeComingSoon.textIn('pt'), 'Brevemente');
    });

    test('German says "Sie"', () {
      expect(OneloText.connectionProblem.textIn('de'), contains('Sie'));
      expect(OneloText.couldNotStartSignIn.textIn('de'), contains('Sie'));
    });

    test('a language Onelo does not translate into falls back to English', () {
      expect(OneloText.close.textIn('ja'), 'Close');
      expect(OneloText.close.textIn('not a tag'), 'Close');
    });
  });

  group('OneloPageLanguage', () {
    test('starts English', () {
      expect(OneloPageLanguage.current, 'en');
      expect(OneloText.tryAgain.text, 'Try again');
    });

    test('adopts by primary subtag', () {
      expect(OneloPageLanguage.adopt('pt-PT'), 'pt');
      expect(OneloPageLanguage.current, 'pt');
      expect(OneloPageLanguage.adopt('PL_pl'), 'pl');
      expect(OneloPageLanguage.current, 'pl');
    });

    test('a missing or malformed answer changes nothing', () {
      OneloPageLanguage.adopt('de');
      expect(OneloPageLanguage.adopt(null), isNull);
      expect(OneloPageLanguage.adopt(''), isNull);
      expect(OneloPageLanguage.adopt('1234'), isNull);
      expect(OneloPageLanguage.adopt(42), isNull);
      expect(OneloPageLanguage.current, 'de');
    });

    test('Accept-Language lists the device locales with falling weights', () {
      expect(OneloPageLanguage.acceptLanguage(['pl-PL', 'en-GB', 'de']), 'pl-PL, en-GB;q=0.9, de;q=0.8');
      expect(OneloPageLanguage.acceptLanguage(['und', '']), isNull);
      expect(OneloPageLanguage.acceptLanguage([]), isNull);
    });
  });

  group('/api/sdk/config', () {
    test('asks with the App\'s language and the device locales', () async {
      final backend = _Backend();
      await _auth(backend, language: 'de').initialize();
      final req = backend.last('/api/sdk/config');
      expect(req.url.queryParameters['lang'], 'de');
      expect(req.headers['Accept-Language'], isNotNull);
      expect(req.headers['Accept-Language'], startsWith(OneloPageLanguage.deviceLanguageTags().first));
    });

    test('asks with the device language when the App passes none', () async {
      final backend = _Backend();
      await _auth(backend).initialize();
      expect(backend.last('/api/sdk/config').url.queryParameters['lang'],
          OneloSignupMarketingConsent.deviceLanguage());
    });

    test('the sign-in flow asks with the App\'s language too', () async {
      final backend = _Backend();
      await _auth(backend, language: 'fr').initialize();
      expect(backend.last('/api/sdk/flow/init').url.queryParameters['lang'], 'fr');
    });

    test('adopts page_language, keeps it for the next launch, exposes it', () async {
      final storage = FakeSecureStorage();
      final backend = _Backend(config: {'page_language': 'pl'});
      final auth = _auth(backend, storage: storage);
      expect(auth.pageLanguage, 'en');
      await auth.initialize();
      expect(auth.pageLanguage, 'pl');
      expect(storage.data[OneloPageLanguage.storageKey], 'pl');
      // The retry screen of the sign-in gate speaks it.
      expect(auth.initiateError, OneloText.couldNotStartSignIn.textIn('pl'));
      expect(auth.initiateError, isNot(contains("Couldn't")));
    });

    test('an answer without page_language keeps the language it had', () async {
      OneloPageLanguage.adopt('it');
      final backend = _Backend(config: {'page_language': null});
      await _auth(backend).initialize();
      expect(OneloPageLanguage.current, 'it');
    });

    test('the next launch paints in the kept language before config answers', () async {
      final storage = FakeSecureStorage()..data[OneloPageLanguage.storageKey] = 'nl';
      // Config fails (offline): the kept language still holds.
      final backend = _Backend(configStatus: 500, flowStatus: 500);
      final auth = _auth(backend, storage: storage);
      await auth.initialize();
      expect(auth.pageLanguage, 'nl');
      expect(auth.initiateError, OneloText.signInTemporarilyUnavailable.textIn('nl'));
    });

    test('initiateError follows a later language change', () async {
      final backend = _Backend(config: {'page_language': 'es'});
      final auth = _auth(backend);
      await auth.initialize();
      expect(auth.initiateError, OneloText.couldNotStartSignIn.textIn('es'));
      OneloPageLanguage.adopt('de');
      expect(auth.initiateError, OneloText.couldNotStartSignIn.textIn('de'));
    });
  });

  group('the App\'s language is the default for the hosted pages', () {
    test('store, upgrade and waitlist', () async {
      final backend = _Backend();
      final onelo = Onelo.withAuth(
        publishableKey: 'pk_test',
        apiUrl: 'https://example.com',
        callbackScheme: 'myapp',
        auth: _auth(backend, language: 'it'),
        autoLifecycleRefresh: false,
        httpClient: backend.client,
      );
      await onelo.store.initiateStoreFlow();
      expect(backend.last('/store-initiate').url.queryParameters['lang'], 'it');
      await onelo.store.initiateUpgradeFlow(plan: 'pro');
      expect(backend.last('/upgrade-initiate').url.queryParameters['lang'], 'it');
      // A language passed for one call still wins.
      await onelo.store.initiateStoreFlow(lang: 'pt-PT');
      expect(backend.last('/store-initiate').url.queryParameters['lang'], 'pt-PT');
      await onelo.waitlist.join('beta', email: 'a@b.c');
      expect(jsonDecode(backend.last('/waitlist/join').body)['language'], 'it');
      await onelo.dispose();
    });

    test('a client without an App language still sends the device language', () async {
      final backend = _Backend();
      final client = OneloClient(publishableKey: 'pk', apiUrl: 'https://example.com', httpClient: backend.client);
      await client.joinWaitlist('beta', 'a@b.c');
      expect(jsonDecode(backend.last('/waitlist/join').body)['language'],
          OneloSignupMarketingConsent.deviceLanguage());
    });
  });

  group('feature badges', () {
    test('follow the Page Language; the plan name stays as written', () {
      OneloPageLanguage.adopt('de');
      expect(const ResolvedFeature(status: FeatureStatus.newFeature).badgeLabel, 'Neu');
      expect(const ResolvedFeature(status: FeatureStatus.comingSoon).badgeLabel, 'Demnächst verfügbar');
      expect(const ResolvedFeature(status: FeatureStatus.upsell, requiredPlanLabel: 'Pro Max').badgeLabel,
          'Verfügbar im Plan Pro Max');
      expect(const ResolvedFeature(status: FeatureStatus.upsell).badgeLabel, 'Plan ändern');
      expect(const ResolvedFeature(status: FeatureStatus.greyed).badgeLabel, '🔒');
      expect(const ResolvedFeature(status: FeatureStatus.enabled).badgeLabel, isNull);
    });

    test('English before any answer', () {
      expect(const ResolvedFeature(status: FeatureStatus.comingSoon).badgeLabel, 'Coming soon');
      expect(const ResolvedFeature(status: FeatureStatus.upsell, requiredPlan: 'pro').badgeLabel, 'Available in pro');
    });
  });

  group('verification messages', () {
    test('those an App User may see are translated; developer ones stay English', () {
      OneloPageLanguage.adopt('fr');
      expect(OneloVerificationException.fromResponse(429, const {}).message,
          OneloText.errorVerificationRateLimited.textIn('fr'));
      expect(OneloVerificationException.fromResponse(400, const {'error': 'invalid_token'}).message,
          OneloText.errorInvalidVerificationToken.textIn('fr'));
      expect(OneloVerificationException.fromResponse(401, const {}).message, 'L’utilisateur n’est pas connecté');
      expect(OneloVerificationException.fromResponse(409, const {}).message, startsWith('Email verification is off'));
      expect(OneloVerificationException.fromResponse(500, const {}).message, contains('HTTP 500'));
    });
  });

  group('App-User messages on the store and portal windows', () {
    setUp(() => OneloPageLanguage.adopt('pl'));

    test('never show the raw exception', () {
      final msg = oneloAppUserMessage(
          const OneloStoreInitiateException('store-initiate returned 500: {"detail":"boom"}'),
          context: 'test');
      expect(msg, OneloText.somethingWentWrong.textIn('pl'));
      expect(msg, isNot(contains('500')));
    });

    test('name the store states an App User can act on', () {
      expect(
          oneloAppUserMessage(
              const OneloStoreInitiateException('x', code: 'in_app_store_not_allowed'), context: 'test'),
          OneloText.inAppStoreNotAllowed.textIn('pl'));
      expect(oneloAppUserMessage(const OneloStoreInitiateException('x', code: 'store_not_configured'), context: 'test'),
          OneloText.storeNotConfigured.textIn('pl'));
    });

    test('say so on a connection failure', () {
      expect(
          oneloAppUserMessage(const OneloStoreInitiateException('Network error while initiating store: x'),
              context: 'test'),
          OneloText.connectionProblem.textIn('pl'));
      expect(
          oneloAppUserMessage(const OneloPortalInitiateException('Network error while initiating customer portal: x'),
              context: 'test'),
          OneloText.connectionProblem.textIn('pl'));
      expect(oneloAppUserMessage(http.ClientException('down'), context: 'test'),
          OneloText.connectionProblem.textIn('pl'));
    });

    test('a signed-out portal and anything else', () {
      expect(oneloAppUserMessage(const OneloNotSignedInException('User is not signed in.'), context: 'test'),
          OneloText.errorNotAuthenticated.textIn('pl'));
      expect(oneloAppUserMessage(const OneloPortalInitiateException('portal-initiate returned 403: {}'), context: 'test'),
          OneloText.somethingWentWrong.textIn('pl'));
      expect(oneloAppUserMessage(StateError('x'), context: 'test'), OneloText.somethingWentWrong.textIn('pl'));
    });
  });

  group('screens', () {
    testWidgets('the branded error view says "Try again" in the Page Language', (tester) async {
      OneloPageLanguage.adopt('nl');
      await tester.pumpWidget(MaterialApp(
        home: OneloBrandedErrorView(tokens: OneloBrandTokens.neutral, message: 'm', onPressed: () {}),
      ));
      expect(find.text('Opnieuw proberen'), findsOneWidget);
      expect(find.text('Try again'), findsNothing);
    });

    testWidgets('a label the caller passes is shown as given', (tester) async {
      OneloPageLanguage.adopt('nl');
      await tester.pumpWidget(MaterialApp(
        home: OneloBrandedErrorView(
            tokens: OneloBrandTokens.neutral, message: 'm', buttonLabel: 'Back', onPressed: () {}),
      ));
      expect(find.text('Back'), findsOneWidget);
    });

    testWidgets('the store window shows an App-User message and "Close" in the Page Language', (tester) async {
      OneloPageLanguage.adopt('de');
      final store = OneloStore(
        apiUrl: 'https://api.example.test',
        publishableKey: 'onelo_pk_test',
        callbackScheme: 'myapp',
        getAccessToken: () async => null,
        exchangeCode: (_) async {},
        httpClient: MockClient((_) async => http.Response('{"detail":"store_not_configured"}', 409)),
      );
      await tester.pumpWidget(MaterialApp(home: OneloStoreView(store: store, onDismiss: () {})));
      await tester.pumpAndSettle();
      expect(find.text(OneloText.storeNotConfigured.textIn('de')), findsOneWidget);
      expect(find.text('Schließen'), findsOneWidget);
      expect(find.textContaining('OneloStoreInitiateException'), findsNothing);
      expect(find.bySemanticsLabel('Schließen'), findsWidgets);
      store.dispose();
    });
  });
}
