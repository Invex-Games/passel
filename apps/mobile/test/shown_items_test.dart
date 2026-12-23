import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:passel/push/shown_items.dart';

/// The background isolate's word to the main one, over real isolates and their ports.
void main() {
  Future<void> tellFromAnother(String itemId) =>
      Isolate.run(() => tellShown(itemId));

  test('the main isolate hears what another isolate shows', () async {
    final heard = <String>[];
    final listening = shownItems().listen(heard.add);
    addTearDown(listening.cancel);

    await tellFromAnother('a');
    await tellFromAnother('b');
    await pumpEventQueue();

    expect(heard, ['a', 'b']);
  });

  test(
    'a main isolate that has ended is no error, and the next one hears',
    () async {
      final ended = shownItems().listen((_) => fail('It has ended'));
      await ended.cancel();
      await tellFromAnother('a');

      final heard = <String>[];
      final listening = shownItems().listen(heard.add);
      addTearDown(listening.cancel);
      await tellFromAnother('b');
      await pumpEventQueue();

      expect(heard, ['b']);
    },
  );
}
