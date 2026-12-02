import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mocktail/mocktail.dart';
import 'package:onelo/src/client.dart';
import 'package:onelo/src/event_stream.dart';
import 'package:onelo/src/features.dart';

/// #1387 — Plan Limits (`limits: {name: int}`) ride on every feature snapshot:
/// /resolve, SSE `connected` / `features_updated` and the full /poll.

class MockHttpClient extends Mock implements http.Client {}

class MockStorage extends Mock implements FlutterSecureStorage {}

class FakeUri extends Fake implements Uri {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => registerFallbackValue(FakeUri()));

  late MockHttpClient http_;
  late MockStorage storage;
  late Map<String, String> disk;

  /// Answers /resolve per `userId` in the request body.
  void answerResolve(FutureOr<http.Response> Function(String? userId) answer) {
    when(() => http_.post(any(), headers: any(named: 'headers'), body: any(named: 'body')))
        .thenAnswer((inv) async {
      final uri = inv.positionalArguments.first as Uri;
      if (uri.path.contains('batch-ping')) return http.Response('', 204);
      final body = jsonDecode(inv.namedArguments[#body] as String) as Map<String, dynamic>;
      return answer(body['userId'] as String?);
    });
  }

  void answerPoll(Map<String, dynamic> data) {
    when(() => http_.get(any(), headers: any(named: 'headers')))
        .thenAnswer((_) async => http.Response(jsonEncode(data), 200));
  }

  http.Response resolved(Map<String, dynamic> extra) =>
      http.Response(jsonEncode({'features': <String, dynamic>{}, ...extra}), 200);

  OneloClient makeClient() => OneloClient(
        publishableKey: 'onelo_pk_test_x',
        apiUrl: 'https://api.test',
        getInstanceId: () async => 'inst-1',
        httpClient: http_,
      );

  OneloFeatures make({OneloEventStream? stream}) => OneloFeatures(
        makeClient(),
        secureStorage: storage,
        eventStream: stream,
        autoLifecycleRefresh: false,
      );

  OneloEventStream makeStream() => OneloEventStream(
        client: http_, // never connects — tests drive it via debugEmit
        apiUrl: 'https://api.test',
        publishableKey: 'onelo_pk_test_x',
        instanceId: () async => 'inst-1',
      );

  setUp(() {
    http_ = MockHttpClient();
    storage = MockStorage();
    disk = {};
    when(() => storage.read(key: any(named: 'key')))
        .thenAnswer((inv) async => disk[inv.namedArguments[#key] as String]);
    when(() => storage.write(key: any(named: 'key'), value: any(named: 'value')))
        .thenAnswer((inv) async {
      disk[inv.namedArguments[#key] as String] = inv.namedArguments[#value] as String;
    });
    answerResolve((_) => resolved({}));
    answerPoll({'up_to_date': true});
  });

  group('/resolve', () {
    test('limits reach FeatureResolveResult and getLimit', () async {
      answerResolve((_) => resolved({
            'limits': {'projects': 50}
          }));
      final result = await makeClient().resolveFeatures(userId: 'u1');
      expect(result.limits['projects'], 50);

      final f = make();
      await f.load('u1');
      expect(f.getLimit('projects'), 50);
      expect(f.limits, {'projects': 50});
    });

    for (final body in <String, Map<String, dynamic>>{
      'no limits key': {},
      'empty limits': {'limits': <String, dynamic>{}},
      'limits is null': {'limits': null},
      'limits is a list': {'limits': [1, 2]},
      'limits is a number': {'limits': 5},
    }.entries) {
      test('${body.key} decodes to an empty map without error', () async {
        answerResolve((_) => resolved(body.value));
        final result = await makeClient().resolveFeatures(userId: 'u1');
        expect(result.limits, isEmpty);

        final f = make();
        await f.load('u1');
        expect(f.getLimit('projects'), isNull);
        expect(f.limits, isEmpty);
        expect(f.isReady, isTrue, reason: 'a bad limits value must not lose the features');
      });
    }

    test('only whole-number entries are kept', () async {
      answerResolve((_) => resolved({
            'limits': {'projects': 50, 'flag': true, 'ratio': 1.5, 'name': 'x', 'none': null, 'round': 50.0}
          }));
      final result = await makeClient().resolveFeatures(userId: 'u1');
      expect(result.limits, {'projects': 50});

      final f = make();
      await f.load('u1');
      expect(f.limits, {'projects': 50});
    });

    test('a resolve without limits keeps the last map; {} clears it', () async {
      Map<String, dynamic> next = {
        'limits': {'projects': 50}
      };
      answerResolve((_) => resolved(next));
      final f = make();
      await f.load('u1');
      expect(f.getLimit('projects'), 50);

      next = {};
      await f.refresh(force: true);
      expect(f.getLimit('projects'), 50);

      next = {'limits': <String, dynamic>{}};
      await f.refresh(force: true);
      expect(f.limits, isEmpty);
    });

    test("a late resolve of u1 does not overwrite u2's limits", () async {
      final u1Answer = Completer<http.Response>();
      answerResolve((uid) => uid == 'u1'
          ? u1Answer.future
          : Future.value(resolved({
              'limits': {'projects': 7}
            })));
      final f = make();
      unawaited(f.load('u1'));
      await Future<void>.delayed(Duration.zero);
      await f.load('u2');
      expect(f.getLimit('projects'), 7);

      u1Answer.complete(resolved({
        'limits': {'projects': 50}
      }));
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(f.getLimit('projects'), 7);
    });
  });

  group('SSE', () {
    test('connected / features_updated set limits; missing key and up_to_date keep them', () async {
      final stream = makeStream();
      final f = make(stream: stream);
      await f.load('u1');
      stream.stop();
      stream.debugSetBoundUserId('u1');

      stream.debugEmit('connected', {
        'config_version': 1,
        'features': <String, dynamic>{},
        'limits': {'projects': 50},
      });
      expect(f.getLimit('projects'), 50);

      var notified = 0;
      f.addListener(() => notified++);
      stream.debugEmit('features_updated', {
        'config_version': 2,
        'features': <String, dynamic>{},
        'limits': {'projects': 100},
      });
      expect(f.getLimit('projects'), 100);
      expect(notified, greaterThan(0));

      stream.debugEmit('features_updated', {'config_version': 3, 'features': <String, dynamic>{}});
      expect(f.getLimit('projects'), 100);

      stream.debugEmit('features_updated', {
        'config_version': 4,
        'features': <String, dynamic>{},
        'limits': null,
      });
      expect(f.getLimit('projects'), 100);

      stream.debugEmit('up_to_date', {'config_version': 5});
      expect(f.getLimit('projects'), 100);

      stream.debugEmit('features_updated', {
        'config_version': 6,
        'features': <String, dynamic>{},
        'limits': <String, dynamic>{},
      });
      expect(f.limits, isEmpty);
      await Future<void>.delayed(Duration.zero);
    });

    test('a frame from a connection bound to another identity is dropped', () async {
      final stream = makeStream();
      final f = make(stream: stream);
      await f.load('u1');
      stream.stop();
      stream.debugSetBoundUserId(null);
      stream.debugEmit('features_updated', {
        'config_version': 1,
        'features': <String, dynamic>{},
        'limits': {'projects': 50},
      });
      expect(f.getLimit('projects'), isNull);
    });
  });

  group('/poll', () {
    test('a full poll sets limits; up_to_date changes nothing', () async {
      final f = make();
      await f.load('u1');
      f.stopPolling();

      answerPoll({
        'config_version': 3,
        'features': <String, dynamic>{},
        'limits': {'projects': 50},
      });
      await f.pollNowForTesting();
      expect(f.getLimit('projects'), 50);

      answerPoll({'up_to_date': true, 'config_version': 3});
      await f.pollNowForTesting();
      expect(f.getLimit('projects'), 50);
    });
  });

  group('identity and cache', () {
    for (final next in <String?>['u2', null]) {
      test('load(${next ?? 'null'}) after u1 drops u1 limits', () async {
        final u2Answer = Completer<http.Response>();
        answerResolve((uid) => uid == 'u1'
            ? Future.value(resolved({
                'limits': {'projects': 50}
              }))
            : u2Answer.future);
        final f = make();
        await f.load('u1');
        expect(f.getLimit('projects'), 50);

        unawaited(f.load(next));
        await Future<void>.delayed(Duration.zero);
        expect(f.getLimit('projects'), isNull);
        expect(f.limits, isEmpty);

        u2Answer.complete(resolved({
          'limits': {'projects': 3}
        }));
        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);
        expect(f.getLimit('projects'), 3);
      });
    }

    test('invalidateCache clears limits', () async {
      answerResolve((_) => resolved({
            'limits': {'projects': 50}
          }));
      final f = make();
      await f.load('u1');
      f.invalidateCache();
      expect(f.limits, isEmpty);
      expect(f.getLimit('projects'), isNull);
    });

    test('limits persist in the identity disk entry and render before /resolve', () async {
      answerResolve((_) => resolved({
            'limits': {'projects': 50}
          }));
      await make().load('u1');
      final entry = jsonDecode(disk['onelo_features_onelo_pk_test_x_u1']!) as Map<String, dynamic>;
      expect(entry['limits'], {'projects': 50});

      final hang = Completer<http.Response>();
      answerResolve((_) => hang.future);
      final f = make();
      unawaited(f.load('u1'));
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(f.isReady, isFalse);
      expect(f.getLimit('projects'), 50);
    });

    test('an old disk entry without limits gives an empty map', () async {
      disk['onelo_features_onelo_pk_test_x_u1'] = jsonEncode({
        'config_version': 1,
        'features': {
          'a': {'status': 'enabled'}
        },
      });
      final hang = Completer<http.Response>();
      answerResolve((_) => hang.future);
      final f = make();
      unawaited(f.load('u1'));
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(f.isEnabled('a'), isTrue);
      expect(f.limits, isEmpty);
    });
  });

  test('the limits map is unmodifiable and mutating it leaves the SDK state', () async {
    answerResolve((_) => resolved({
          'limits': {'projects': 50}
        }));
    final f = make();
    await f.load('u1');
    expect(() => f.limits['projects'] = 1, throwsUnsupportedError);
    expect(() => f.limits.clear(), throwsUnsupportedError);
    expect(f.getLimit('projects'), 50);
  });
}
