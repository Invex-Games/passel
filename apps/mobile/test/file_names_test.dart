import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:passel/files/file_names.dart';

void main() {
  group('the name a file is sent under', () {
    test('is kept as it is when the API takes it', () {
      for (final name in [
        'Café menu.pdf',
        'What? "Yes": 1*2 <a|b>.txt',
        '写真 📷.jpg',
        '.gitignore',
        ' spaced ',
        'no extension',
      ]) {
        expect(sendableFileName(name), name);
      }
    });

    test('loses what the API refuses', () {
      expect(sendableFileName('Download/2026/menu.pdf'), 'menu.pdf');
      expect(sendableFileName(r'C:\menu.pdf'), 'C:_menu.pdf');
      expect(sendableFileName('a\nb\u0000c\u007fd\u0085.txt'), 'a_b_c_d_.txt');
    });

    test('is "file" when there is none, with the type\'s extension', () {
      for (final name in [null, '', '   ', '\u00a0\u3000', '.', '..', 'a/']) {
        expect(sendableFileName(name), 'file', reason: '"$name"');
        expect(sendableFileName(name, extension: 'jpg'), 'file.jpg');
      }
      expect(sendableFileName(null, extension: ''), 'file');
    });

    test('is cut before its extension at 255 UTF-16 units', () {
      final cut = sendableFileName('${'a' * 300}.jpeg');
      expect(cut, '${'a' * 250}.jpeg');

      // An emoji is two units, and never half of one stays
      final emoji = sendableFileName('${'📷' * 200}.png');
      expect(emoji, '${'📷' * 125}.png');
      expect(emoji.length, 254);

      // What follows a dot far from the end is no extension
      expect(sendableFileName('a.${'b' * 300}'), 'a.${'b' * 253}');
      expect(sendableFileName('a' * 255), 'a' * 255);
    });
  });

  group('the name a file is saved under', () {
    test('has what Android refuses replaced', () {
      expect(savedFileName('Café menu.pdf'), 'Café menu.pdf');
      expect(
        savedFileName('What? "Yes": 1*2 <a|b>/c\\d.txt'),
        'What_ _Yes__ 1_2 _a_b__c_d.txt',
      );
      expect(savedFileName('a\u0007b.txt'), 'a_b.txt');
      expect(savedFileName('  menu.pdf  '), 'menu.pdf');
    });

    test('is never a path or a folder', () {
      expect(savedFileName('.'), 'file');
      expect(savedFileName('..'), 'file');
      expect(savedFileName('   '), 'file');
      expect(savedFileName('../../etc/passwd'), '.._.._etc_passwd');
    });

    test('fits the file system, with its extension', () {
      final saved = savedFileName('${'é' * 255}.pdf');

      expect(utf8.encode(saved).length, lessThanOrEqualTo(maxSavedNameBytes));
      expect(saved, '${'é' * 118}.pdf');
    });
  });

  test('a message names a file in at most 40 characters', () {
    expect(shortFileName('menu.pdf'), 'menu.pdf');
    expect(shortFileName('${'a' * 36}.pdf'), '${'a' * 36}.pdf');
    expect(shortFileName('${'a' * 37}.pdf'), '${'a' * 35}….pdf');
    // Never half of a character
    expect(shortFileName('😀' * 30), '${'😀' * 19}…');
  });

  group('the name another app opens a file under', () {
    test('is the one it is saved under', () {
      for (final name in ['menu.pdf', 'What?.docx', 'html', 'a.html.zip']) {
        expect(openedFileName(name), savedFileName(name));
      }
    });

    test('makes text of what a browser would run', () {
      expect(openedFileName('page.html'), 'page.html.txt');
      expect(openedFileName('Logo: new.SVG'), 'Logo_ new.SVG.txt');
      expect(openedFileName('.htm'), '.htm.txt');
      expect(openedFileName('feed.xml '), 'feed.xml.txt');

      final long = openedFileName('${'é' * 255}.xhtml');
      expect(long, endsWith('.xhtml.txt'));
      expect(utf8.encode(long).length, lessThanOrEqualTo(255));
    });
  });
}
