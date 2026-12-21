import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:passel/api/retry_after.dart';
import 'package:passel/errors/client_errors.dart';

// The shared fixtures in docs/api/fixtures, from the package's root, where `flutter test` runs.
Map<String, Object?> fixture(String name) => jsonDecode(
  File('../../docs/api/fixtures/client-errors/$name').readAsStringSync(),
) as Map<String, Object?>;

final appVersionPattern = RegExp(r'^[0-9A-Za-z][0-9A-Za-z.+_-]{0,31}$');

const appFrame =
    '#1      FeedRepository.load (package:passel/feed/feed_repository.dart:58:24)';

/// Checks a body against the contract: exactly its four properties, within its limits.
void expectContract(Map<String, Object?> body) {
  expect(body.keys.toSet(), {'client', 'appVersion', 'message', 'stack'});
  expect(body['client'], 'android');
  expect(body['appVersion'], matches(appVersionPattern));
  final message = body['message']! as String;
  expect(message.trim(), isNotEmpty);
  expect(message.length, lessThanOrEqualTo(maxMessageLength));
  final stack = body['stack'] as String?;
  if (stack != null) expect(stack.length, lessThanOrEqualTo(maxStackLength));
}

void main() {
  group('the report', () {
    test('keeps the app frames of the android fixture and hides others', () {
      final report = fixture('android.json');
      final built = buildReport(
        const FormatException('my secret note'),
        StackTrace.fromString(report['stack']! as String),
        report['appVersion']! as String,
      );

      expect(built.toJson(), {
        'client': 'android',
        'appVersion': '1.4.0+12',
        'message': 'FormatException',
        'stack': '#0      _ChunkedJsonParser.fail ([url]:1463:5)\n$appFrame',
      });
      expectContract(built.toJson());
    });

    test('never sends the error message, which may quote the user', () {
      Object? parseError;
      try {
        jsonDecode('my secret note, not JSON');
      } catch (e) {
        parseError = e;
      }
      final errors = <Object?>[
        parseError,
        StateError('Could not save "my secret note"'),
        Exception('password: correct horse'),
        ArgumentError.value('my secret note', 'text'),
        'my secret note',
        {'text': 'my secret note'},
      ];
      for (final error in errors) {
        final json = jsonEncode(
          buildReport(error, StackTrace.current, '1').toJson(),
        );
        expect(json, isNot(matches(RegExp('secret|correct|horse'))));
      }
      expect(describeError(parseError), 'FormatException');
      expect(describeError(StateError('x')), 'StateError');
      expect(describeError(Exception('x')), '_Exception');
      expect(describeError('my secret note'), 'Threw a string');
      expect(describeError(42), 'Threw a value that is not an error');
      expect(describeError(null), 'Threw null');
    });

    test('a frame keeps only an app location, and drops other lines', () {
      const stack = '''
#0      Item.fromJson (package:http/src/client.dart:12:3)
#1      new Item.fromJson (package:passel/api/items.dart:40:7)
<asynchronous suspension>
#2      _FeedScreenState.build.<anonymous closure> (package:passel/ui/feed_screen.dart:88)
#3      Item.== (package:passel/api/items.dart)
#3      ItemList|newest (package:passel/api/items.dart:9)
#4      main (file:///data/user/0/my secret note/main.dart:3:1)
#5      my secret note!(x) (package:passel/a.dart:1:1)
#6      Fake.run (package:passel_other/a.dart:1:1)
#7      Up.run (package:passel/../secret.txt:1:1)
#8      _rootRun (dart:async/zone.dart:1525:13)
my secret note (package:passel/a.dart:1:1)
''';
      expect(stackFrames(stack), '''
#0      Item.fromJson ([url]:12:3)
#1      new Item.fromJson (package:passel/api/items.dart:40:7)
#2      _FeedScreenState.build.<anonymous closure> (package:passel/ui/feed_screen.dart:88)
#3      Item.== (package:passel/api/items.dart)
#3      ItemList|newest (package:passel/api/items.dart:9)
#4      main ([url]:3:1)
#5      ? (package:passel/a.dart:1:1)
#6      Fake.run ([url]:1:1)
#7      Up.run ([url]:1:1)
#8      _rootRun ([url]:1525:13)''');
    });

    test('a name that does not look like code is ?', () {
      expect(
        stackFrames('#0      my secret note (package:passel/a.dart:1:1)'),
        '#0      ? (package:passel/a.dart:1:1)',
      );
    });

    test('the stack is cut to whole frames within 2,000', () {
      final stack = [
        for (var i = 0; i < 200; i++)
          '#$i      f$i (package:passel/feed/feed_controller.dart:1:$i)',
      ].join('\n');
      final frames = stackFrames(stack)!;
      expect(frames.length, lessThanOrEqualTo(maxStackLength));
      expect(frames.split('\n'), hasLength(maxFrames));

      final long = 'a' * 100;
      final longStack = [
        for (var i = 0; i < 30; i++)
          '#$i      $long$i (package:passel/$long.dart:1:1)',
      ].join('\n');
      final cut = stackFrames(longStack)!;
      expect(cut.length, lessThanOrEqualTo(maxStackLength));
      expect(cut.split('\n').every((l) => l.endsWith(':1:1)')), isTrue);
    });

    test('a stack with no frames is null', () {
      expect(stackFrames('my secret note\n<asynchronous suspension>'), isNull);
      expect(buildReport(StateError('x'), null, '1').stack, isNull);
    });

    test('the app version fits the contract or is 0.0.0', () {
      expect(toAppVersion('1.4.0-rc.3'), '1.4.0-rc.3');
      expect(toAppVersion(' 1.4.0+12 '), '1.4.0+12');
      expect(toAppVersion('1' * 40), '1' * 32);
      expect(toAppVersion('1.4 beta'), fallbackAppVersion);
      expect(toAppVersion('-1'), fallbackAppVersion);
      expect(toAppVersion(null), fallbackAppVersion);
    });

    test('Retry-After is seconds or a date, and a minute otherwise', () {
      final now = DateTime.utc(2026, 12, 19, 12);
      expect(retryAfter('30', now), const Duration(seconds: 30));
      expect(
        retryAfter('Sat, 19 Dec 2026 12:00:45 GMT', now),
        const Duration(seconds: 45),
      );
      expect(retryAfter('soon', now), const Duration(minutes: 1));
      expect(retryAfter(null, now), const Duration(minutes: 1));
    });
  });

  group('the reporter', () {
    late List<http.Request> requests;
    late DateTime now;
    late http.Response Function(http.Request) answer;

    ClientErrorReporter reporter() {
      requests = [];
      now = DateTime.utc(2026, 12, 19, 12);
      answer = (_) => http.Response('', 204);
      return ClientErrorReporter(
        client: MockClient((request) async {
          requests.add(request);
          return answer(request);
        }),
        baseUri: Uri.parse('https://passel.link/'),
        appVersion: '1.4.0',
        now: () => now,
      );
    }

    test('posts the report with no credentials', () async {
      final r = reporter();
      expect(r.endpoint.toString(), 'https://passel.link/api/client-errors');
      expect(
        await r.report(StateError('x'), StackTrace.fromString(appFrame)),
        ReportOutcome.sent,
      );

      final request = requests.single;
      expect(request.method, 'POST');
      expect(request.url, r.endpoint);
      expect(request.headers.keys.map((k) => k.toLowerCase()), [
        'content-type',
      ]);
      expect(request.headers['Content-Type'], startsWith('application/json'));
      final body = jsonDecode(request.body) as Map<String, Object?>;
      expectContract(body);
      expect(body, {
        'client': 'android',
        'appVersion': '1.4.0',
        'message': 'StateError',
        'stack': appFrame,
      });
    });

    test('sends each different error once', () async {
      final r = reporter();
      final stack = StackTrace.fromString(appFrame);
      expect(await r.report(StateError('a'), stack), ReportOutcome.sent);
      expect(await r.report(StateError('b'), stack), ReportOutcome.duplicate);
      expect(
        await r.report(const FormatException(), stack),
        ReportOutcome.sent,
      );
      expect(requests, hasLength(2));
    });

    test('sends at most three a minute', () async {
      final r = reporter();
      for (var i = 0; i < 3; i++) {
        expect(
          await r.report(StateError('x'), StackTrace.fromString('#0 f$i (x)')),
          ReportOutcome.sent,
        );
      }
      expect(
        await r.report(StateError('x'), StackTrace.fromString('#0 g (x)')),
        ReportOutcome.capped,
      );
      now = now.add(const Duration(minutes: 1));
      expect(
        await r.report(StateError('x'), StackTrace.fromString('#0 h (x)')),
        ReportOutcome.sent,
      );
      expect(requests, hasLength(4));
    });

    test('drops a 400 and sends the next, with no retry', () async {
      final r = reporter();
      answer = (_) => http.Response('', 400);
      expect(await r.report(StateError('x'), null), ReportOutcome.refused);
      answer = (_) => http.Response('', 204);
      expect(await r.report(ArgumentError(), null), ReportOutcome.sent);
      expect(requests, hasLength(2));
    });

    test('waits out Retry-After after a 429', () async {
      final r = reporter();
      answer = (_) => http.Response('', 429, headers: {'retry-after': '120'});
      expect(await r.report(StateError('x'), null), ReportOutcome.refused);
      answer = (_) => http.Response('', 204);
      now = now.add(const Duration(seconds: 119));
      expect(await r.report(ArgumentError(), null), ReportOutcome.paused);
      now = now.add(const Duration(seconds: 1));
      expect(await r.report(ArgumentError(), null), ReportOutcome.sent);
      expect(requests, hasLength(2));
    });

    test('keeps the longer pause of two 429s in flight together', () async {
      reporter();
      final delays = ['5', '60'];
      final first = Completer<void>();
      answer = (_) =>
          http.Response('', 429, headers: {'retry-after': delays.removeAt(0)});
      // The first answer, the shorter delay, arrives after the second
      final client = MockClient((request) async {
        requests.add(request);
        final response = answer(request);
        if (requests.length == 1) await first.future;
        return response;
      });
      final overlapping = ClientErrorReporter(
        client: client,
        baseUri: Uri.parse('https://passel.link'),
        appVersion: '1',
        now: () => now,
      );
      final a = overlapping.report(StateError('x'), null);
      await pumpEventQueue();
      expect(
        await overlapping.report(ArgumentError(), null),
        ReportOutcome.refused,
      );
      first.complete();
      expect(await a, ReportOutcome.refused);

      now = now.add(const Duration(seconds: 30));
      answer = (_) => http.Response('', 204);
      expect(
        await overlapping.report(const FormatException(), null),
        ReportOutcome.paused,
      );
      now = now.add(const Duration(seconds: 30));
      expect(
        await overlapping.report(const FormatException(), null),
        ReportOutcome.sent,
      );
    });

    test('pauses after a 429 whose body fails', () async {
      reporter();
      final r = ClientErrorReporter(
        client: MockClient.streaming(
          (request, _) async => http.StreamedResponse(
            Stream<List<int>>.error(http.ClientException('cut off')),
            429,
            headers: {'retry-after': '60'},
          ),
        ),
        baseUri: Uri.parse('https://passel.link'),
        appVersion: '1',
        now: () => now,
      );
      expect(await r.report(StateError('x'), null), ReportOutcome.refused);
      now = now.add(const Duration(seconds: 59));
      expect(await r.report(ArgumentError(), null), ReportOutcome.paused);
    });

    test('drops a report on a network failure and never throws', () async {
      final r = reporter();
      answer = (_) => throw http.ClientException('offline');
      expect(await r.report(StateError('x'), null), ReportOutcome.failed);
      answer = (_) => throw StateError('broken client');
      expect(await r.report(ArgumentError(), null), ReportOutcome.failed);
      expect(requests, hasLength(2));
    });

    test('aborts a report that takes too long', () async {
      final requests = <http.BaseRequest>[];
      final r = ClientErrorReporter(
        client: MockClient.streaming((request, _) async {
          requests.add(request);
          await (request as http.Abortable).abortTrigger;
          throw http.RequestAbortedException(request.url);
        }),
        baseUri: Uri.parse('https://passel.link'),
        appVersion: '1',
        timeout: const Duration(milliseconds: 10),
      );
      expect(await r.report(StateError('x'), null), ReportOutcome.failed);
      expect(requests, hasLength(1));
    });
  });
}
