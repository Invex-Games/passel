/// Files' names, where the API's rules, this phone's and other apps' differ.
library;

import 'dart:convert';

/// The API's longest file name (`SendItemValidation.MaxNameLength`), in UTF-16 code units.
const maxFileNameLength = 255;

/// The longest name saved here, in bytes of UTF-8. Android's file systems take 255; the rest is
/// room for the " (1)" it adds when there is a file of that name already.
const maxSavedNameBytes = 240;

/// The name for a file that has none, or none that can be used.
const fallbackFileName = 'file';

// What the API counts as a control character, as .NET's char.IsControl does: C0, DEL and C1
final _control = RegExp(r'[\u0000-\u001F\u007F-\u009F]');

// What Android's own file code replaces, for the FAT rules shared storage follows, on top of the
// above
final _refusedHere = RegExp(r'["*/:<>?\\|]');

final _onlySpace = RegExp(
  r'^[\p{Zs}\p{Zl}\p{Zp}\t\n\v\f\r\u0085\uFEFF]*$',
  unicode: true,
);

/// The name to send a file under: [name], as the app it came from calls it, within the API's rules
/// (docs/api/README.md, "Items"). A path gives its last part, characters the API refuses become
/// `_`, and one too long is cut before its extension. A file with no name of its own is `file`,
/// with [extension] when its type has one.
String sendableFileName(String? name, {String? extension}) {
  final last = (name ?? '').split('/').last;
  final clean = last.replaceAll(_control, '_').replaceAll(r'\', '_');

  if (_onlySpace.hasMatch(clean) || clean == '.' || clean == '..') {
    return extension == null || extension.isEmpty
        ? fallbackFileName
        : '$fallbackFileName.$extension';
  }

  return _cut(clean, maxFileNameLength, (text) => text.length);
}

/// The name to save a received file under: [name] with every character Android's file systems
/// refuse replaced by `_`, cut before its extension to a length they take. The extension stays,
/// since it is what tells other apps the type.
String savedFileName(String name) {
  final clean = name
      .replaceAll(_control, '_')
      .replaceAll(_refusedHere, '_')
      .trim();

  if (clean.isEmpty || clean == '.' || clean == '..') return fallbackFileName;

  return _cut(clean, maxSavedNameBytes, (text) => utf8.encode(text).length);
}

// The extensions Android takes for HTML, XHTML, SVG, XML and XSLT, which a browser runs the scripts of
const _runByBrowsers = {
  'html', 'htm', 'shtml', 'xhtml', 'xht', 'svg', 'svgz', 'xml', 'xsd', 'xsl', //
  'xslt',
};

/// The name of the copy of a received file that another app opens: its [savedFileName], with `.txt`
/// after an extension whose files a browser would run. The API says such a file is text, so that
/// none does (docs/decisions/0019-files.md), but Android and the app it opens in go by the extension.
String openedFileName(String name) {
  final saved = savedFileName(name);
  final extension = saved.split('.').last.toLowerCase();
  return saved.contains('.') && _runByBrowsers.contains(extension)
      ? '$saved.txt'
      : saved;
}

/// [name] as a message names the file: at most 40 characters, with an ellipsis where it was cut.
String shortFileName(String name) =>
    _cut(name, 40, (text) => text.length, mark: '…');

/// Cuts [name] to at most [most], as [measure] counts it, keeping its extension and whole
/// characters, with [mark] where it was cut.
String _cut(
  String name,
  int most,
  int Function(String text) measure, {
  String mark = '',
}) {
  if (measure(name) <= most) return name;

  // An extension longer than this isn't one
  final dot = name.lastIndexOf('.');
  final extension = dot > 0 && name.length - dot <= 16
      ? name.substring(dot)
      : '';
  final stem = name.substring(0, name.length - extension.length).runes.toList();
  final room = most - measure(mark) - measure(extension);

  var used = 0;
  var kept = 0;
  while (kept < stem.length) {
    used += measure(String.fromCharCode(stem[kept]));
    if (used > room) break;
    kept++;
  }

  return String.fromCharCodes(stem.take(kept)) + mark + extension;
}
