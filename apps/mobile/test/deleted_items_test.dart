import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:passel/push/deleted_items.dart';

/// The list of deleted items as the app keeps it, on this machine's disk.
void main() {
  late Directory parent;

  setUp(() => parent = Directory.systemTemp.createTempSync('deleted-items'));
  tearDown(() => parent.deleteSync(recursive: true));

  FileDeletedItems items({DateTime Function()? now}) =>
      FileDeletedItems(parent: () async => parent, now: now);

  Directory directory() =>
      Directory('${parent.path}/${FileDeletedItems.directoryName}');

  Set<String> stored() => {
    if (directory().existsSync())
      for (final entry in directory().listSync()) entry.uri.pathSegments.last,
  };

  /// Puts [id] in the list as if it had been added [age] ago.
  void addedBefore(String id, Duration age) => File('${directory().path}/$id')
    ..createSync(recursive: true)
    ..setLastModifiedSync(DateTime.now().subtract(age));

  test('remembers an id for another isolate and a later run', () async {
    final first = items();
    expect(await first.contains('a'), isFalse);

    await first.add('a');

    expect(await first.contains('a'), isTrue);
    expect(await items().contains('a'), isTrue);
    expect(await items().contains('b'), isFalse);
  });

  test('keeps the ids and nothing else', () async {
    await items().add('x7Kp2mQ9vR4tL8wN3bZ6cHf');

    final file = directory().listSync().single as File;
    expect(file.uri.pathSegments.last, 'x7Kp2mQ9vR4tL8wN3bZ6cHf');
    expect(file.lengthSync(), 0);
  });

  test('tells ids apart that differ only in case', () async {
    await items().add('ab');

    // As on Android's file system, and not on every machine that runs the tests
    if (File('${directory().path}/AB').existsSync()) return;
    expect(await items().contains('AB'), isFalse);
  });

  test('loses nothing when two isolates add at once', () async {
    final path = parent.path;

    Future<void> addFrom(String prefix) => Isolate.run(() async {
      final items = FileDeletedItems(parent: () async => Directory(path));
      await Future.wait([for (var i = 0; i < 100; i++) items.add('$prefix$i')]);
    });

    await Future.wait([addFrom('a'), addFrom('b')]);

    expect(stored(), hasLength(200));
  });

  test('takes nothing but an id near a path', () async {
    final all = items();

    for (final id in [
      '',
      '.',
      '..',
      '../a',
      'a/b',
      r'a\b',
      'a.b',
      'a\n',
      'a' * 33,
    ]) {
      await all.add(id);
      expect(await all.contains(id), isFalse, reason: id);
      await all.remove(id);
    }

    expect(stored(), isEmpty);
    expect(parent.listSync(recursive: true).whereType<File>(), isEmpty);
  });

  test('forgets one, or all, there or not', () async {
    final all = items();
    await all.clear();
    await all.remove('a');

    await all.add('a');
    await all.add('b');
    await all.add('c');
    await all.remove('b');
    expect(stored(), {'a', 'c'});

    await all.clear();
    expect(stored(), isEmpty);
  });

  test('drops the oldest past the limit, never the newest', () async {
    // The newest first, so that their order isn't the names' or the disk's
    for (var i = 0; i < FileDeletedItems.limit; i++) {
      addedBefore('id$i', Duration(minutes: i + 1));
    }

    final all = items();
    await all.add('id0');
    expect(stored(), hasLength(FileDeletedItems.limit));

    await all.add('new');

    expect(stored(), {
      'new',
      for (var i = 0; i < FileDeletedItems.trimTo - 1; i++) 'id$i',
    });
  });

  test('keeps the one just added when the clock has gone back', () async {
    // Every other one is from later, by the phone's clock
    for (var i = 0; i < FileDeletedItems.limit; i++) {
      addedBefore('id$i', Duration(minutes: -i - 1));
    }

    await items().add('new');

    expect(stored(), contains('new'));
    expect(stored(), hasLength(FileDeletedItems.trimTo));
  });

  test('drops an id once no push for it can still come', () async {
    addedBefore('old', FileDeletedItems.keepFor + const Duration(minutes: 1));
    addedBefore('late', FileDeletedItems.keepFor - const Duration(minutes: 1));

    await items().add('new');

    expect(stored(), {'late', 'new'});
    // FCM's four weeks, and the time for the last tries of the API
    expect(FileDeletedItems.keepFor, greaterThan(const Duration(days: 28)));
  });

  test('drops old ids in a run that goes on for days too', () async {
    var now = DateTime.now();
    final all = items(now: () => now);
    addedBefore('old', FileDeletedItems.keepFor - const Duration(days: 1));

    await all.add('a');
    expect(stored(), {'old', 'a'});

    now = now.add(const Duration(days: 2));
    await all.add('b');
    expect(stored(), {'a', 'b'});
  });

  test('an id told of again keeps its time', () async {
    addedBefore('a', const Duration(days: 20));

    await items().add('a');
    await items(now: () => DateTime.now().add(const Duration(days: 11)))
        .add('b');

    expect(stored(), {'b'});
  });

  test('a failure is thrown, and the next addition goes on', () async {
    var broken = true;
    final all = FileDeletedItems(
      parent: () async => broken ? throw StateError('No storage') : parent,
    );

    await expectLater(all.add('a'), throwsStateError);
    await expectLater(all.contains('a'), throwsStateError);

    broken = false;
    await all.add('b');
    expect(stored(), {'b'});
  });
}
