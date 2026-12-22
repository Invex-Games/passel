import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:passel/api/api_exception.dart';
import 'package:passel/api/items.dart';
import 'package:passel/app.dart';
import 'package:passel/files/phone_files.dart';
import 'package:passel/providers.dart';
import 'package:passel/share/share_intents.dart';
import 'package:passel/ui/item_card.dart';

import 'support/fake_auth.dart' show tooManyRequests;
import 'support/fake_files.dart';
import 'support/fake_passel_api.dart';

/// Deleting an item from its card.
void main() {
  late FakePasselApi api;
  late FakePhoneFiles phone;

  // Lets what was just answered reach the screen, and the animations it starts run to their end.
  // pumpAndSettle would wait forever on the progress indicators.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  /// Shows the feed with [items] in it.
  Future<void> pumpFeed(WidgetTester tester, List<Item> items) async {
    api = FakePasselApi();
    phone = FakePhoneFiles();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          passelApiProvider.overrideWithValue(api),
          phoneFilesProvider.overrideWithValue(phone),
          sharesProvider.overrideWithValue(const Stream.empty()),
          randomProvider.overrideWithValue(FixedRandom()),
        ],
        child: const PasselApp(useDynamicColor: false),
      ),
    );
    await tester.pump();
    api.stream.resync();
    await tester.pump();
    api.pendingLists.single.succeed(page(items));
    await tester.pump();
  }

  // Closes the stream and its timers before the test ends
  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  LinkItem link(String id, {String? title}) => LinkItem(
    id: id,
    createdAt: DateTime.utc(2026, 12, 22),
    url: 'https://example.com/$id',
    title: title,
  );

  Finder card(Item item) =>
      find.byWidgetPredicate((w) => w is ItemCard && w.item.id == item.id);
  Finder deleteOn(Item item) =>
      find.descendant(of: card(item), matching: find.byType(IconButton));
  final confirm = find.widgetWithText(FilledButton, 'Delete');
  final dialog = find.byType(AlertDialog);

  /// Asks to delete [item], and says yes.
  Future<void> delete(WidgetTester tester, Item item) async {
    await tester.tap(deleteOn(item));
    await settle(tester);
    await tester.tap(confirm);
    await settle(tester);
  }

  /// Fails every try of a deletion that the app makes on its own.
  Future<void> failEach(WidgetTester tester, ApiException error) async {
    while (!api.deleteItemRequests.last.isAnswered) {
      api.deleteItemRequests.last.fail(error);
      await tester.pump();
      await tester.pump(const Duration(seconds: 5));
    }
    await settle(tester);
  }

  testWidgets(
    'asks first, in the item\'s own words, and Cancel sends nothing',
    (tester) async {
      final items = [note('n'), link('l'), file('f')];
      tester.view.physicalSize = const Size(400, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pumpFeed(tester, items);

      for (final (item, title) in [
        (items[0], 'Delete this note?'),
        (items[1], 'Delete this link?'),
        (items[2], 'Delete this file?'),
      ]) {
        await tester.tap(deleteOn(item));
        await settle(tester);

        expect(find.text(title), findsOneWidget);
        expect(
          find.text(
            "It goes from all your devices, and can't be brought back.",
          ),
          findsOneWidget,
        );
        await tester.tap(find.text('Cancel'));
        await settle(tester);
        expect(dialog, findsNothing);
        expect(card(item), findsOneWidget);
      }

      // Tapping beside it is a no too
      await tester.tap(deleteOn(items[0]));
      await settle(tester);
      await tester.tapAt(const Offset(5, 5));
      await settle(tester);
      expect(dialog, findsNothing);
      expect(api.deleteItemRequests, isEmpty);

      await unmount(tester);
    },
  );

  testWidgets('the card shows it, takes no second one, and leaves once the API '
      'confirms, with no stream', (tester) async {
    final item = note('a');
    await pumpFeed(tester, [note('b'), item]);
    unawaited(api.stream.close());
    await tester.pump();

    await delete(tester, item);

    expect(api.deleteItemRequests.single.argument, 'a');
    expect(
      find.descendant(of: card(item), matching: find.text('Deleting')),
      findsOneWidget,
    );
    expect(tester.widget<IconButton>(deleteOn(item)).onPressed, isNull);
    await tester.tap(deleteOn(item), warnIfMissed: false);
    await settle(tester);
    expect(dialog, findsNothing);

    api.deleteItemRequests.single.succeed(null);
    await settle(tester);
    expect(card(item), findsNothing);
    expect(card(note('b')), findsOneWidget);
    expect(find.text('Note deleted'), findsOneWidget);

    await unmount(tester);
  });

  testWidgets(
    'one that fails stays, says why, and tries again without asking',
    (tester) async {
      final item = file('a');
      await pumpFeed(tester, [item]);

      for (final (error, why) in [
        (
          const ApiException.network('Connection refused'),
          'Not deleted: Passel could not be reached. Try again.',
        ),
        (
          ApiException.fromResponse(503, ''),
          'Not deleted: Passel had a problem (503)',
        ),
        (
          tooManyRequests(42).asUnsent(),
          'Not deleted: too many requests from this network. Try again in 42 '
              'seconds.',
        ),
      ]) {
        if (api.deleteItemRequests.isEmpty) {
          await delete(tester, item);
        } else {
          await tester.tap(find.text('Try again'));
          await settle(tester);
          expect(dialog, findsNothing);
        }
        expect(find.text('Try again'), findsNothing);
        expect(find.text('Deleting'), findsOneWidget);

        await failEach(tester, error);
        expect(card(item), findsOneWidget);
        expect(find.text(why), findsOneWidget);
        expect(find.text('Deleting'), findsNothing);
      }

      await tester.tap(find.text('Try again'));
      await settle(tester);
      api.deleteItemRequests.last.succeed(null);
      await settle(tester);
      expect(card(item), findsNothing);
      expect(find.text('File deleted'), findsOneWidget);

      await unmount(tester);
    },
  );

  testWidgets('goes on while the card is scrolled away', (tester) async {
    final items = [for (var i = 0; i < 40; i++) note('n$i')];
    await pumpFeed(tester, items);

    await delete(tester, items.first);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -4000));
    await settle(tester);
    expect(card(items.first), findsNothing);
    await failEach(tester, ApiException.fromResponse(500, ''));

    await tester.drag(find.byType(CustomScrollView), const Offset(0, 4000));
    await settle(tester);
    expect(find.textContaining('Not deleted: '), findsOneWidget);

    await unmount(tester);
  });

  testWidgets('works from a keyboard alone, with Cancel first', (tester) async {
    final item = note('a');
    await pumpFeed(tester, [item]);

    bool isOnDelete() => Focus.of(
      tester.element(
        find.descendant(of: deleteOn(item), matching: find.byType(Icon)),
      ),
    ).hasPrimaryFocus;

    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await settle(tester);
    }

    for (var i = 0; i < 10 && !isOnDelete(); i++) {
      await press(LogicalKeyboardKey.tab);
    }
    expect(isOnDelete(), isTrue);

    await press(LogicalKeyboardKey.enter);
    expect(dialog, findsOneWidget);
    await press(LogicalKeyboardKey.enter);
    expect(dialog, findsNothing);
    expect(api.deleteItemRequests, isEmpty, reason: 'Enter was on Cancel');
    expect(isOnDelete(), isTrue, reason: 'the focus comes back');

    await press(LogicalKeyboardKey.enter);
    await press(LogicalKeyboardKey.tab);
    await press(LogicalKeyboardKey.enter);
    api.deleteItemRequests.single.succeed(null);
    await settle(tester);
    expect(card(item), findsNothing);

    await unmount(tester);
  });

  testWidgets('a screen reader is told what each button deletes', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    tester.view.physicalSize = const Size(400, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final milk = note('n', 'Milk,\n  eggs and ${'very ' * 20}fresh bread');
    await pumpFeed(tester, [
      milk,
      link('l'),
      link('t', title: 'The example'),
      file('f', name: 'menu.pdf'),
    ]);

    for (final label in [
      'Delete note Milk, eggs and very very very very very…',
      'Delete link https://example.com/l',
      'Delete link The example',
      'Delete menu.pdf',
    ]) {
      expect(
        tester.getSemantics(find.bySemanticsLabel(label)),
        isSemantics(
          label: label,
          isButton: true,
          isEnabled: true,
          hasTapAction: true,
        ),
      );
    }

    await delete(tester, milk);
    expect(
      tester.getSemantics(
        find.bySemanticsLabel(RegExp('^Deleting note Milk, eggs')),
      ),
      isSemantics(isButton: true, isEnabled: false, hasTapAction: false),
    );

    await failEach(tester, serverError);
    expect(
      tester.getSemantics(find.textContaining('Not deleted: ')),
      isSemantics(isLiveRegion: true),
    );
    expect(
      find.bySemanticsLabel(RegExp(r'^Try deleting note Milk.* again$')),
      findsOneWidget,
    );

    semantics.dispose();
    await unmount(tester);
  });

  testWidgets('a file deleted while it is being saved says so, though its card '
      'is gone', (tester) async {
    final item = file('f', name: 'menu.pdf');
    await pumpFeed(tester, [item]);
    await tester.tap(find.text('Save'));
    await tester.pump();
    final body = StreamController<List<int>>();
    api.downloads.single.succeed(body.stream);
    await tester.pump();
    body.add([1, 2]);
    await tester.pump();

    // Asked for from here, while it is being saved. The save goes on until it is certain
    await delete(tester, item);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(phone.writers.single.isDiscarded, isFalse);

    api.stream.deleted('f');
    await settle(tester);

    expect(card(item), findsNothing);
    expect(phone.writers.single.isDiscarded, isTrue);
    expect(find.text('Not saved: "menu.pdf" was deleted.'), findsOneWidget);
    expect(find.text('Saved'), findsNothing);
    expect(phone.screenOn, [true, false]);

    // The API's own answer comes after the stream's, and changes nothing
    api.deleteItemRequests.single.succeed(null);
    await settle(tester);

    await unmount(tester);
  });

  testWidgets('a card fits the narrowest phone with text at twice its size', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    api = FakePasselApi();
    final item = NoteItem(
      id: 'a',
      createdAt: DateTime.utc(2024, 9, 28),
      text: 'Milk',
    );
    // The card alone: app_bar_test.dart has the app bar above it
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          passelApiProvider.overrideWithValue(api),
          randomProvider.overrideWithValue(FixedRandom()),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: ItemCard(item: item),
            ),
          ),
        ),
      ),
    );

    // An overflow fails the test by itself
    await tester.tap(deleteOn(item));
    await settle(tester);
    await tester.ensureVisible(confirm);
    await tester.tap(confirm);
    await settle(tester);
    await failEach(tester, serverError);
    expect(find.textContaining('Not deleted: '), findsOneWidget);

    await unmount(tester);
  });
}
