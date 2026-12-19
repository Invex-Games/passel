import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:passel/errors/client_errors.dart';
import 'package:passel/errors/error_reporting.dart';

class _Throws extends StatelessWidget {
  const _Throws();

  @override
  Widget build(BuildContext context) =>
      throw StateError('Could not show "my secret note"');
}

void main() {
  late List<http.Request> requests;

  ClientErrorReporter reporter() {
    requests = [];
    return ClientErrorReporter(
      client: MockClient((request) async {
        requests.add(request);
        return http.Response('', 204);
      }),
      baseUri: Uri.parse('https://passel.link'),
      appVersion: '1.4.0',
    );
  }

  test('reports are off in a debug build', () {
    expect(errorReports, kReleaseMode);
  });

  testWidgets('an error while building a widget is reported once', (
    tester,
  ) async {
    final uninstall = installErrorReporting(reporter());
    try {
      await tester.pumpWidget(const _Throws());
      // The framework's own handler, which the test binding set, still ran
      expect(tester.takeException(), isA<StateError>());
      // The same error again, from the same place
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(const _Throws());
      expect(tester.takeException(), isA<StateError>());
      await tester.pump();
    } finally {
      uninstall();
    }

    final request = requests.single;
    expect(request.headers.keys.map((k) => k.toLowerCase()), ['content-type']);
    final body = jsonDecode(request.body) as Map<String, Object?>;
    expect(body['client'], 'android');
    expect(body['message'], 'StateError');
    expect(body['stack'], startsWith('#0      _Throws.build ([url]:'));
    expect(request.body, isNot(contains('secret')));
  });

  test(
    'an error that reaches the platform dispatcher is reported once',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final dispatcher = PlatformDispatcher.instance;
      final before = dispatcher.onError;
      var previousCalls = 0;
      dispatcher.onError = (error, stack) {
        previousCalls++;
        return true;
      };
      final uninstall = installErrorReporting(reporter());
      try {
        final stack = StackTrace.current;
        expect(dispatcher.onError!(StateError('a'), stack), isTrue);
        expect(dispatcher.onError!(StateError('b'), stack), isTrue);
        await pumpEventQueue();
      } finally {
        uninstall();
        dispatcher.onError = before;
      }

      expect(previousCalls, 2);
      expect(requests, hasLength(1));
      expect(
        (jsonDecode(requests.single.body) as Map<String, Object?>)['message'],
        'StateError',
      );
    },
  );
}
