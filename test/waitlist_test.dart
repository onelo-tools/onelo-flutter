import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mocktail/mocktail.dart';
import 'package:onelo/src/waitlist.dart';
import 'package:onelo/src/client.dart';
import 'package:onelo/src/types.dart';
import 'package:onelo/src/marketing_consent.dart';

class MockOneloClient extends Mock implements OneloClient {}
class MockHttpClient extends Mock implements http.Client {}
class FakeUri extends Fake implements Uri {}

void main() {
  setUpAll(() => registerFallbackValue(FakeUri()));

  group('OneloWaitlist.join', () {
    test('delegates to OneloClient.joinWaitlist', () async {
      final mockClient = MockOneloClient();
      when(() => mockClient.joinWaitlist('beta', 'user@example.com', consent: any(named: 'consent'), language: any(named: 'language')))
        .thenAnswer((_) async => const WaitlistResult(success: true, position: 1, alreadyJoined: false));
      final waitlist = OneloWaitlist(mockClient);
      final result = await waitlist.join('beta', email: 'user@example.com');
      expect(result.success, isTrue);
      expect(result.position, equals(1));
      verify(() => mockClient.joinWaitlist('beta', 'user@example.com', consent: null, language: null)).called(1);
    });

    test('surfaces alreadyJoined flag', () async {
      final mockClient = MockOneloClient();
      when(() => mockClient.joinWaitlist(any(), any(), consent: any(named: 'consent'), language: any(named: 'language')))
        .thenAnswer((_) async => const WaitlistResult(success: false, alreadyJoined: true));
      final waitlist = OneloWaitlist(mockClient);
      final result = await waitlist.join('beta', email: 'user@example.com');
      expect(result.alreadyJoined, isTrue);
    });
  });

  group('OneloWaitlist.join — consent flags (#818)', () {
    test('passes the checkboxes the form showed', () async {
      final mockClient = MockOneloClient();
      const consent = OneloWaitlistConsent(marketing: true);
      when(() => mockClient.joinWaitlist('beta', 'user@example.com', consent: consent, language: null))
          .thenAnswer((_) async => const WaitlistResult(success: true, position: 2, alreadyJoined: false));
      final result = await OneloWaitlist(mockClient).join('beta', email: 'user@example.com', consent: consent);
      expect(result.success, isTrue);
      verify(() => mockClient.joinWaitlist('beta', 'user@example.com', consent: consent, language: null)).called(1);
    });

    test('the wire value carries only the given checkboxes', () {
      expect(const OneloWaitlistConsent(marketing: true).wireValue, {'marketing': true});
      expect(const OneloWaitlistConsent(marketing: false, custom: true).wireValue, {'marketing': false, 'custom': true});
      expect(const OneloWaitlistConsent().wireValue, isNull);
    });
  });

  // #1038 — a join sends the App's language, else the device language; the
  // backend stores the join's Page Language. Same scenarios in every SDK.
  group('OneloWaitlist.join — language (#1038)', () {
    test('passes the App\'s language through', () async {
      final mockClient = MockOneloClient();
      when(() => mockClient.joinWaitlist(any(), any(), consent: any(named: 'consent'), language: any(named: 'language')))
          .thenAnswer((_) async => const WaitlistResult(success: true, position: 1, alreadyJoined: false));
      await OneloWaitlist(mockClient).join('beta', email: 'user@example.com', language: 'pt-PT');
      verify(() => mockClient.joinWaitlist('beta', 'user@example.com', consent: null, language: 'pt-PT')).called(1);
    });

    test('the client sends the device language when the App passes none, and a passed one unchanged', () async {
      final mock = MockHttpClient();
      final bodies = <Map<String, dynamic>>[];
      when(() => mock.post(any(), headers: any(named: 'headers'), body: any(named: 'body')))
          .thenAnswer((inv) async {
        bodies.add(jsonDecode(inv.namedArguments[#body] as String) as Map<String, dynamic>);
        return http.Response('{"ok":true,"position":1}', 200);
      });
      final client = OneloClient(publishableKey: 'pk_test', apiUrl: 'https://example.com', httpClient: mock);
      await client.joinWaitlist('beta', 'a@b.c');
      await client.joinWaitlist('beta', 'a@b.c', consent: const OneloWaitlistConsent(marketing: true), language: 'pl');
      expect(bodies[0]['language'], OneloSignupMarketingConsent.deviceLanguage());
      expect(bodies[1]['language'], 'pl');
      expect(bodies[1]['consent'], {'marketing': true});
    });
  });
}
