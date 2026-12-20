import 'package:flutter_test/flutter_test.dart';
import 'package:passel/api/outgoing.dart';

void main() {
  const url = 'https://example.com/article?id=42';

  group('linkTitle', () {
    test('keeps a title as it is', () {
      expect(linkTitle('An example article', url), 'An example article');
    });

    test('is null with no subject, or one that is empty or whitespace', () {
      expect(linkTitle(null, url), isNull);
      expect(linkTitle('', url), isNull);
      expect(linkTitle('  \t\n ', url), isNull);
    });

    test('removes the whitespace around it, as .NET counts whitespace', () {
      expect(linkTitle('  Title \n', url), 'Title');
      // Next line, no-break space, line separator, paragraph separator and ideographic space
      expect(linkTitle('\u0085\u00A0Title\u2028\u2029\u3000', url), 'Title');
      expect(linkTitle('\u0085\u00A0\u2028', url), isNull);
    });

    test('keeps U+FEFF, which .NET does not count as whitespace', () {
      expect(linkTitle('\uFEFFTitle', url), '\uFEFFTitle');
    });

    test('keeps whitespace inside it', () {
      expect(linkTitle('Two  words\tapart', url), 'Two  words\tapart');
    });

    test('drops null characters, which the API refuses', () {
      expect(linkTitle('Ti\u0000tle', url), 'Title');
      expect(linkTitle('\u0000', url), isNull);
      expect(linkTitle(' \u0000 Title', url), 'Title');
    });

    test(
      'is null when it is only the URL again, with or without its scheme',
      () {
        expect(linkTitle(url, url), isNull);
        expect(linkTitle(' $url ', url), isNull);
        expect(linkTitle('example.com/article?id=42', url), isNull);
        expect(
          linkTitle('example.com/', 'HTTP://example.com/'),
          isNull,
          reason: 'the scheme in any case',
        );
        expect(
          linkTitle('example.com', url),
          'example.com',
          reason: 'not the URL',
        );
      },
    );

    test('compares a long URL before cutting it', () {
      final longUrl = 'https://example.com/${'a' * 400}';
      expect(linkTitle(longUrl, longUrl), isNull);
    });

    test('cuts it to 256 UTF-16 code units', () {
      expect(linkTitle('a' * 256, url), 'a' * 256);
      expect(linkTitle('a' * 300, url), 'a' * 256);
    });

    test('does not split a surrogate pair at the cut', () {
      final title = '${'a' * 255}\u{1F600}b';
      expect(linkTitle(title, url), 'a' * 255);

      final fits = '${'a' * 254}\u{1F600}b';
      expect(linkTitle(fits, url), '${'a' * 254}\u{1F600}');
    });

    test('removes whitespace the cut leaves at the end', () {
      expect(linkTitle('${'a' * 250}${' ' * 10}b', url), 'a' * 250);
    });

    test('is never too long or whitespace only for the API', () {
      for (final subject in [
        '${' ' * 300}x',
        '${'\u00A0' * 256}x',
        '${'x' * 256}\u{1F600}',
        '\u0000' * 300,
      ]) {
        final title = linkTitle(subject, url);
        if (title != null) {
          expect(title.length, lessThanOrEqualTo(maxTitleLength));
          expect(title.trim(), isNotEmpty);
          expect(title, isNot(contains('\u0000')));
        }
      }
    });
  });

  group('Outgoing.fromText with a subject', () {
    test('a link takes the subject as its title', () {
      expect(
        Outgoing.fromText(' $url\n', subject: ' An example article '),
        const OutgoingLink(url, title: 'An example article'),
      );
    });

    test('a note ignores it', () {
      expect(
        Outgoing.fromText('Read $url', subject: 'An example article'),
        OutgoingNote('Read $url'),
      );
    });

    test('a subject that is the URL gives no title', () {
      expect(Outgoing.fromText(url, subject: url), const OutgoingLink(url));
    });
  });

  group('OutgoingLink.toJson', () {
    test('sends the title', () {
      expect(const OutgoingLink(url, title: 'Title').toJson(), {
        'kind': 'link',
        'url': url,
        'title': 'Title',
      });
    });

    test('leaves out a title it does not have', () {
      expect(const OutgoingLink(url).toJson(), {'kind': 'link', 'url': url});
    });
  });
}
