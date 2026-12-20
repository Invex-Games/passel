import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:passel/api/outgoing.dart';

/// One shared case: its name, the text typed, and for a link the URL it is sent with.
typedef _Case = ({String name, String text, String? url});

/// The cases both clients share, in docs/api/fixtures, from the package's root, where
/// `flutter test` runs: the same text is the same kind on the web and on Android.
final _shared = jsonDecode(
  File('../../docs/api/fixtures/compose/link-or-note.json').readAsStringSync(),
) as Map<String, Object?>;

List<_Case> _cases(String kind) => [
  for (final c
      in (_shared[kind]! as List<Object?>).cast<Map<String, Object?>>())
    (
      name: c['name']! as String,
      text: c['text']! as String,
      url: c['url'] as String?,
    ),
];

void main() {
  group('Outgoing.fromText', () {
    test('reads the shared cases', () {
      expect(_cases('links'), isNotEmpty);
      expect(_cases('notes'), isNotEmpty);
    });

    for (final c in _cases('links')) {
      test('sends ${_show(c.text)} (${c.name}) as a link', () {
        expect(Outgoing.fromText(c.text), OutgoingLink(c.url!));
      });
    }

    for (final c in _cases('notes')) {
      test(
        'sends ${_show(c.text)} (${c.name}) as a note, exactly as typed',
        () {
          expect(Outgoing.fromText(c.text), OutgoingNote(c.text));
        },
      );
    }

    // Not in the shared cases, which JSON can't build
    test(
      'takes a URL of 2,048 characters as a link, and one longer as a note',
      () {
        const prefix = 'https://example.com/';
        final longest = prefix + 'a' * (maxUrlLength - prefix.length);
        expect(longest.length, maxUrlLength);

        expect(Outgoing.fromText(longest), OutgoingLink(longest));
        expect(Outgoing.fromText('${longest}a'), OutgoingNote('${longest}a'));
      },
    );

    test('trims a long run of spaces quickly', () {
      final text = 'x${' ' * 200000}x';
      final watch = Stopwatch()..start();
      expect(Outgoing.fromText(text), OutgoingNote(text));
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
    });
  });

  test('writes the contract body of each kind', () {
    expect(const OutgoingNote('Hi').toJson(), {'kind': 'note', 'text': 'Hi'});
    expect(const OutgoingLink('https://example.com').toJson(), {
      'kind': 'link',
      'url': 'https://example.com',
    });
  });
}

String _show(String text) => text
    .replaceAll('\n', r'\n')
    .replaceAll('\t', r'\t')
    .replaceAllMapped(
      RegExp(r'[\u0000-\u001F\u007F-\u00A0]'),
      (m) => '\\u${m[0]!.codeUnitAt(0).toRadixString(16).padLeft(4, '0')}',
    );
