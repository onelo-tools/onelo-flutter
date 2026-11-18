// #1039 — every SDK sends the device language when it opens a hosted page and
// the App passes none; a language the App passes is sent unchanged. The backend
// picks the Page Language within the App Languages (#1036); the SDK never
// chooses. Same scenarios in every SDK.
//
// The device language comes from the SDK's one helper, which reads the real
// PlatformDispatcher (a test cannot set it), so the tests compare against it.
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:onelo/src/auth.dart';
import 'package:onelo/src/marketing_consent.dart';
import 'package:onelo/src/store.dart';
import 'package:onelo/src/types.dart';

/// Minimal in-memory FlutterSecureStorage so OneloAuth can hold a session
/// without the platform channel.
class FakeSecureStorage implements FlutterSecureStorage {
  final Map<String, String> _data = {};

  @override
  Future<String?> read({required String key, IOSOptions? iOptions, AndroidOptions? aOptions, LinuxOptions? lOptions, WebOptions? webOptions, MacOsOptions? mOptions, WindowsOptions? wOptions}) async => _data[key];

  @override
  Future<void> write({required String key, required String? value, IOSOptions? iOptions, AndroidOptions? aOptions, LinuxOptions? lOptions, WebOptions? webOptions, MacOsOptions? mOptions, WindowsOptions? wOptions}) async {
    if (value == null) {
      _data.remove(key);
    } else {
      _data[key] = value;
    }
  }

  @override
  Future<void> delete({required String key, IOSOptions? iOptions, AndroidOptions? aOptions, LinuxOptions? lOptions, WebOptions? webOptions, MacOsOptions? mOptions, WindowsOptions? wOptions}) async => _data.remove(key);

  @override
  Future<bool> containsKey({required String key, IOSOptions? iOptions, AndroidOptions? aOptions, LinuxOptions? lOptions, WebOptions? webOptions, MacOsOptions? mOptions, WindowsOptions? wOptions}) async => _data.containsKey(key);

  @override
  Future<Map<String, String>> readAll({IOSOptions? iOptions, AndroidOptions? aOptions, LinuxOptions? lOptions, WebOptions? webOptions, MacOsOptions? mOptions, WindowsOptions? wOptions}) async => Map.unmodifiable(_data);

  @override
  Future<void> deleteAll({IOSOptions? iOptions, AndroidOptions? aOptions, LinuxOptions? lOptions, WebOptions? webOptions, MacOsOptions? mOptions, WindowsOptions? wOptions}) async => _data.clear();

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


/// Records every request; answers store-initiate / upgrade-initiate with a URL
/// and flow/init with `authorized`.
class _Recorder {
  final List<Uri> uris = [];
  late final http.Client client = MockClient((req) async {
    uris.add(req.url);
    final path = req.url.path;
    if (path.endsWith('/store-initiate')) return http.Response('{"store_url":"https://st.test/store"}', 200);
    if (path.endsWith('/upgrade-initiate')) return http.Response('{"upgrade_url":"https://st.test/up"}', 200);
    if (path.endsWith('/flow/init')) return http.Response('{"action":"authorized"}', 200);
    return http.Response('{}', 200);
  });

  String? langSentTo(String suffix) =>
      uris.lastWhere((u) => u.path.endsWith(suffix)).queryParameters['lang'];
}

OneloStore _store(http.Client client) => OneloStore(
      apiUrl: 'https://api.example.test',
      publishableKey: 'onelo_pk_test',
      callbackScheme: 'myapp',
      getAccessToken: () async => null,
      exchangeCode: (_) async {},
      httpClient: client,
    );

void main() {
  final device = OneloSignupMarketingConsent.deviceLanguage();

  test('the device language is a real tag', () {
    expect(device, isNotEmpty);
    expect(device, isNot('und'));
  });

  group('Store (store-initiate)', () {
    test('sends the device language when the App passes none', () async {
      final r = _Recorder();
      await _store(r.client).initiateStoreFlow();
      expect(r.langSentTo('/api/sdk/paywall/store-initiate'), device);
    });

    test('sends the language the App passes unchanged', () async {
      final r = _Recorder();
      await _store(r.client).initiateStoreFlow(lang: 'pt-BR');
      expect(r.langSentTo('/api/sdk/paywall/store-initiate'), 'pt-BR');
    });
  });

  group('Upgrade (upgrade-initiate)', () {
    test('sends the device language when the App passes none', () async {
      final r = _Recorder();
      await _store(r.client).initiateUpgradeFlow(plan: 'pro');
      expect(r.langSentTo('/api/sdk/paywall/upgrade-initiate'), device);
    });

    test('sends the language the App passes unchanged', () async {
      final r = _Recorder();
      await _store(r.client).initiateUpgradeFlow(plan: 'pro', lang: 'pl');
      expect(r.langSentTo('/api/sdk/paywall/upgrade-initiate'), 'pl');
    });
  });

  group('Sign-in (flow/init)', () {
    test('sends the device language', () async {
      final r = _Recorder();
      final auth = OneloAuth(
        config: const OneloConfig(publishableKey: 'pk_test', apiUrl: 'https://example.com', callbackScheme: 'myapp'),
        storage: FakeSecureStorage(),
        httpClient: r.client,
      );
      await auth.initialize();
      expect(r.langSentTo('/api/sdk/flow/init'), device);
    });
  });
}
