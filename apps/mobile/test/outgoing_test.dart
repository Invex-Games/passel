import 'package:flutter_test/flutter_test.dart';
import 'package:passel/api/outgoing.dart';

void main() {
  group('Outgoing.fromText', () {
    // The same vectors as the web app's rule: the same text is the same kind on every client
    const links = {
      'https://example.com': 'https://example.com',
      'http://example.com/a?b=c#d': 'http://example.com/a?b=c#d',
      'HTTPS://Example.com/Path': 'HTTPS://Example.com/Path',
      '  https://example.com/page\n': 'https://example.com/page',
      'https://example.com:8443/x': 'https://example.com:8443/x',
      'https://user@example.com/': 'https://user@example.com/',
      'https://user:pass@example.com:8443/x':
          'https://user:pass@example.com:8443/x',
      'https://192.168.1.10/': 'https://192.168.1.10/',
      '\u00A0https://example.com/\u3000': 'https://example.com/',
      'https://[::1]:5080/': 'https://[::1]:5080/',
      'https://example.com./': 'https://example.com./',
      'https://example.com/%zz': 'https://example.com/%zz',
      'https://bücher.example/': 'https://bücher.example/',
      'https://ex_ample.com/': 'https://ex_ample.com/',
      'https://-a.com/': 'https://-a.com/',
    };

    for (final MapEntry(key: text, value: url) in links.entries) {
      test('sends ${_show(text)} as a link', () {
        expect(Outgoing.fromText(text), OutgoingLink(url));
      });
    }

    const notes = [
      'Pick up milk',
      '',
      '   ',
      'javascript:alert(1)',
      'https://example.com/\u0085',
      'https://example.com/\u0007',
      'https://example.com\nhttps://example.org',
      'example.com',
      'www.example.com/page',
      'http://',
      'https://',
      'http:example.com',
      'http:/example.com',
      'ftp://example.com/file',
      'mailto:someone@example.com',
      'https://example.com https://example.org',
      'An article\nhttps://example.com/article',
      'https://example.com/a b',
      'https://example.com/a\tb',
      'https://example.com/a\u00A0b',
      'https://example.com/\u0085x',
      'https://example.com/\u0000',
      'https://example.com:99999/',
      'https://:80/',
      'https://exa mple.com',
      'https://exa%zzmple.com/',
      'https://exa!mple.com/',
      r'https://exa$mple.com/',
      "https://exa'mple.com/",
      'https://exa(mple).com/',
      'https://exa*mple.com/',
      'https://exa+mple.com/',
      'https://exa,mple.com/',
      'https://exa;mple.com/',
      'https://exa=mple.com/',
      'https://exa~mple.com/',
      'https://exa&mple.com/',
      'https://ex%41mple.com/',
      'https://a..b/',
      'https://.example.com/',
      'https://example.com../',
    ];

    for (final text in notes) {
      test('sends ${_show(text)} as a note, exactly as typed', () {
        expect(Outgoing.fromText(text), OutgoingNote(text));
      });
    }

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

    test('keeps a note exactly as typed, spaces and all', () {
      expect(Outgoing.fromText('  Line 1\n'), const OutgoingNote('  Line 1\n'));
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
