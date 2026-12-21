import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:passel/api/items.dart';
import 'package:passel/api/outgoing.dart';
import 'package:passel/app.dart';
import 'package:passel/providers.dart';
import 'package:passel/share/share_intents.dart';
import 'package:passel/theme/motion.dart';
import 'package:passel/theme/passel_tokens.g.dart';
import 'package:passel/ui/item_card.dart';

import 'support/fake_auth.dart' show tooManyRequests;
import 'support/fake_passel_api.dart';

void main() {
  late FakePasselApi api;
  late StreamController<Share> shares;

  Future<void> pumpApp(WidgetTester tester) async {
    api = FakePasselApi();
    shares = StreamController<Share>();
    addTearDown(shares.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          passelApiProvider.overrideWithValue(api),
          sharesProvider.overrideWithValue(shares.stream),
          randomProvider.overrideWithValue(FixedRandom()),
        ],
        child: const PasselApp(useDynamicColor: false),
      ),
    );
    await tester.pump();
  }

  Future<void> resyncWith(WidgetTester tester, List<NoteItemArgs> notes) async {
    api.stream.resync();
    await tester.pump();
    api.pendingLists.single.succeed(
      page([for (final n in notes) note(n.id, n.text)]),
    );
    await tester.pump();
  }

  // Lets an animation that starts on the next frame run to its end. pumpAndSettle would wait
  // forever on the progress indicators.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
  }

  // Closes the stream and its timers before the test ends
  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  testWidgets('uses the brand palette without dynamic colour, light and dark', (
    tester,
  ) async {
    await pumpApp(tester);

    var scheme = Theme.of(tester.element(find.text('Passel').first))
        .colorScheme;
    expect(scheme.primaryContainer, PasselColorsLight.primaryContainer);
    expect(scheme.surfaceContainerHigh, PasselColorsLight.surfaceContainerHigh);

    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await settle(tester);

    scheme = Theme.of(tester.element(find.text('Passel').first)).colorScheme;
    expect(scheme.primaryContainer, PasselColorsDark.primaryContainer);
    expect(scheme.brightness, Brightness.dark);
    expect(
      Theme.of(tester.element(find.text('Passel').first))
          .textTheme
          .bodyLarge
          ?.fontFamily,
      passelFontFamily,
    );

    await unmount(tester);
  });

  testWidgets(
    'shows progress until the first page, then the items newest first',
    (tester) async {
      await pumpApp(tester);

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('Live'), findsOneWidget);

      await resyncWith(tester, [('b', 'Second'), ('a', 'First')]);

      expect(find.byType(CircularProgressIndicator), findsNothing);
      final second = tester.getTopLeft(find.text('Second'));
      final first = tester.getTopLeft(find.text('First'));
      expect(second.dy, lessThan(first.dy));

      await unmount(tester);
    },
  );

  testWidgets('shows the empty feed', (tester) async {
    await pumpApp(tester);
    await resyncWith(tester, []);

    expect(find.text('Nothing here yet'), findsOneWidget);

    await unmount(tester);
  });

  testWidgets('a live arrival springs in on top', (tester) async {
    await pumpApp(tester);
    await resyncWith(tester, [('a', 'First')]);
    expect(
      find.byType(SpringArrival),
      findsNothing,
      reason: 'the first page arrives without motion',
    );

    api.stream.created(note('b', 'Arrived'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));

    expect(find.byType(SpringArrival), findsOneWidget);
    final opacity = tester.widget<Opacity>(
      find.descendant(
        of: find.byType(SpringArrival),
        matching: find.byType(Opacity),
      ),
    );
    expect(opacity.opacity, lessThan(1));

    await tester.pump(const Duration(seconds: 2));
    expect(
      tester
          .widget<Opacity>(
            find.descendant(
              of: find.byType(SpringArrival),
              matching: find.byType(Opacity),
            ),
          )
          .opacity,
      1,
    );

    await unmount(tester);
  });

  testWidgets('an earlier arrival keeps its state when another arrives', (
    tester,
  ) async {
    await pumpApp(tester);
    await resyncWith(tester, [('a', 'First')]);

    Finder arrivalOf(String text) => find.ancestor(
      of: find.text(text),
      matching: find.byType(SpringArrival),
    );

    api.stream.created(note('b', 'Arrived'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    final before = tester.state(arrivalOf('Arrived'));

    api.stream.created(note('c', 'Arrived later'));
    await tester.pump();

    expect(
      tester.state(arrivalOf('Arrived')),
      same(before),
      reason: 'moving down the list must not restart its animation',
    );

    await unmount(tester);
  });

  testWidgets('an arrival scrolled out and back does not spring in again', (
    tester,
  ) async {
    await pumpApp(tester);
    await resyncWith(tester, [for (var i = 0; i < 40; i++) ('n$i', 'Note $i')]);

    api.stream.created(note('b', 'Arrived'));
    await settle(tester);

    final scrollable = tester.state<ScrollableState>(
      find.byType(Scrollable).first,
    );
    scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
    await tester.pump();
    expect(find.text('Arrived'), findsNothing, reason: 'its card is disposed');

    scrollable.position.jumpTo(0);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));

    final opacity = tester.widget<Opacity>(
      find.descendant(
        of: find.ancestor(
          of: find.text('Arrived'),
          matching: find.byType(SpringArrival),
        ),
        matching: find.byType(Opacity),
      ),
    );
    expect(opacity.opacity, 1);

    await unmount(tester);
  });

  testWidgets('with animations turned off, an arrival appears at once', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

    await pumpApp(tester);
    await resyncWith(tester, [('a', 'First')]);

    api.stream.created(note('b', 'Arrived'));
    await tester.pump();

    final opacity = tester.widget<Opacity>(
      find.descendant(
        of: find.byType(SpringArrival),
        matching: find.byType(Opacity),
      ),
    );
    expect(opacity.opacity, 1);

    await unmount(tester);
  });

  testWidgets('a system animation scale of 0 turns arrivals off too', (
    tester,
  ) async {
    SystemMotion.scale.value = 0;
    addTearDown(() => SystemMotion.scale.value = 1);

    await pumpApp(tester);
    await resyncWith(tester, [('a', 'First')]);

    api.stream.created(note('b', 'Arrived'));
    await tester.pump();

    final opacity = tester.widget<Opacity>(
      find.descendant(
        of: find.byType(SpringArrival),
        matching: find.byType(Opacity),
      ),
    );
    expect(opacity.opacity, 1);

    await unmount(tester);
  });

  testWidgets('sends a note from the sheet', (tester) async {
    await pumpApp(tester);
    await resyncWith(tester, [('a', 'First')]);

    await tester.tap(find.text('Send'));
    await settle(tester);

    expect(find.text('Send a note'), findsOneWidget);
    final sendButton = find.widgetWithText(FilledButton, 'Send');
    expect(
      tester.widget<FilledButton>(sendButton).onPressed,
      isNull,
      reason: 'nothing to send yet',
    );

    await tester.enterText(find.byType(TextField), '   ');
    await tester.pump();
    expect(
      tester.widget<FilledButton>(sendButton).onPressed,
      isNull,
      reason: 'whitespace only',
    );

    await tester.enterText(find.byType(TextField), 'Pick up milk');
    await tester.pump();
    await tester.tap(sendButton);
    await tester.pump();

    expect(
      api.sendRequests.single.argument,
      const OutgoingNote('Pick up milk'),
    );

    api.sendRequests.single.succeed(note('b', 'Pick up milk'));
    await tester.pump();
    await settle(tester);

    expect(find.text('Send a note'), findsNothing);
    expect(find.text('Sent'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ItemCard),
        matching: find.text('Pick up milk'),
      ),
      findsOneWidget,
    );

    await unmount(tester);
  });

  testWidgets("the sheet scrolls when it doesn't fit above the keyboard", (
    tester,
  ) async {
    // A landscape phone with the keyboard up leaves about 130 points for the sheet
    tester.view.devicePixelRatio = 3;
    tester.view.physicalSize = const Size(2400, 1000);
    addTearDown(tester.view.reset);

    await pumpApp(tester);
    await resyncWith(tester, [('a', 'First')]);

    await tester.tap(find.text('Send'));
    await settle(tester);
    tester.view.viewInsets = const FakeViewPadding(bottom: 600);
    await tester.enterText(
      find.byType(TextField),
      List.generate(8, (i) => 'Line ${i + 1}').join('\n'),
    );
    await settle(tester);

    expect(tester.takeException(), isNull);

    final sendButton = find.widgetWithText(FilledButton, 'Send');
    await tester.ensureVisible(sendButton);
    await tester.pump();
    await tester.tap(sendButton);
    await tester.pump();

    expect(api.sendRequests, hasLength(1));

    // The keyboard closes with the sheet
    tester.view.resetViewInsets();
    api.sendRequests.single.succeed(note('b', 'Line 1'));
    await settle(tester);

    await unmount(tester);
  });

  testWidgets(
    'a send that succeeds after the sheet is dismissed leaves the feed',
    (tester) async {
      await pumpApp(tester);
      await resyncWith(tester, [('a', 'First')]);

      await tester.tap(find.text('Send'));
      await settle(tester);
      await tester.enterText(find.byType(TextField), 'Pick up milk');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Send'));
      await tester.pump();

      // Dismissed while sending, and the response arrives as the sheet leaves
      tester.state<NavigatorState>(find.byType(Navigator).first).pop();
      await tester.pump();
      api.sendRequests.single.succeed(note('b', 'Pick up milk'));
      await tester.pump();
      await settle(tester);

      expect(tester.takeException(), isNull);
      expect(find.text('Send a note'), findsNothing);
      expect(find.byType(FloatingActionButton), findsOneWidget);

      await unmount(tester);
    },
  );

  testWidgets('a failed send keeps the text and says so, without retrying', (
    tester,
  ) async {
    await pumpApp(tester);
    await resyncWith(tester, [('a', 'First')]);

    await tester.tap(find.text('Send'));
    await settle(tester);
    await tester.enterText(find.byType(TextField), 'Pick up milk');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await tester.pump();

    api.sendRequests.single.fail(serverError);
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));

    expect(find.text('Send a note'), findsOneWidget);
    expect(find.textContaining('Not sent'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Pick up milk'), findsOneWidget);
    expect(api.sendRequests, hasLength(1));

    await unmount(tester);
  });

  testWidgets('a send refused with 429 says how long to wait, keeps the text, '
      'and sends it again when asked', (tester) async {
    await pumpApp(tester);
    await resyncWith(tester, [('a', 'First')]);

    await tester.tap(find.text('Send'));
    await settle(tester);
    await tester.enterText(find.byType(TextField), 'Pick up milk');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await tester.pump();

    api.sendRequests.single.fail(tooManyRequests(12));
    await tester.pump();
    await tester.pump(const Duration(minutes: 1));

    expect(
      find.text(
        'Not sent: that is more than 60 sends in a minute. Try again in 12 seconds.',
      ),
      findsOneWidget,
    );
    expect(find.widgetWithText(TextField, 'Pick up milk'), findsOneWidget);
    expect(api.sendRequests, hasLength(1), reason: 'never retried on its own');

    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await tester.pump();
    expect(api.sendRequests, hasLength(2));
    expect(api.sendRequests.last.argument, const OutgoingNote('Pick up milk'));

    api.sendRequests.last.succeed(note('b', 'Pick up milk'));
    await tester.pump();
    await settle(tester);
    expect(find.text('Send a note'), findsNothing);
    expect(find.text('Sent'), findsOneWidget);

    await unmount(tester);
  });

  testWidgets('a send held back by a refresh refused with 429 says so', (
    tester,
  ) async {
    await pumpApp(tester);
    await resyncWith(tester, [('a', 'First')]);

    await tester.tap(find.text('Send'));
    await settle(tester);
    await tester.enterText(find.byType(TextField), 'Pick up milk');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await tester.pump();

    api.sendRequests.single.fail(tooManyRequests(30).asUnsent());
    await tester.pump();

    expect(
      find.text(
        'Not sent: too many requests from this network. Try again in 30 seconds.',
      ),
      findsOneWidget,
    );
    expect(find.widgetWithText(TextField, 'Pick up milk'), findsOneWidget);
    expect(find.text('Signed out'), findsNothing);

    await unmount(tester);
  });

  testWidgets('sends a link when the text is one URL', (tester) async {
    await pumpApp(tester);
    await resyncWith(tester, [('a', 'First')]);

    await tester.tap(find.text('Send'));
    await settle(tester);

    await tester.enterText(
      find.byType(TextField),
      '  https://example.com/article?id=42\n',
    );
    await tester.pump();
    expect(find.text('Send a link'), findsOneWidget);

    await tester.enterText(
      find.byType(TextField),
      'Read https://example.com/article?id=42',
    );
    await tester.pump();
    expect(find.text('Send a note'), findsOneWidget, reason: 'words around it');

    await tester.enterText(
      find.byType(TextField),
      '  https://example.com/article?id=42\n',
    );
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await tester.pump();

    expect(
      api.sendRequests.single.argument,
      const OutgoingLink('https://example.com/article?id=42'),
      reason: 'the trimmed URL',
    );

    api.sendRequests.single.succeed(
      LinkItem(
        id: 'b',
        createdAt: DateTime.utc(2026, 12, 20),
        url: 'https://example.com/article?id=42',
      ),
    );
    await settle(tester);

    await unmount(tester);
  });

  testWidgets('a share opens the sheet with its text, to send as it is', (
    tester,
  ) async {
    await pumpApp(tester);
    await resyncWith(tester, [('a', 'First')]);

    shares.add(const Share('https://example.com/shared'));
    await settle(tester);

    expect(find.text('Send a link'), findsOneWidget);
    expect(find.text('https://example.com/shared'), findsOneWidget);
    expect(api.sendRequests, isEmpty, reason: 'the user sends it');

    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await tester.pump();

    expect(
      api.sendRequests.single.argument,
      const OutgoingLink('https://example.com/shared'),
    );

    api.sendRequests.single.succeed(
      LinkItem(
        id: 'b',
        createdAt: DateTime.utc(2026, 12, 20),
        url: 'https://example.com/shared',
      ),
    );
    await tester.pump();
    await settle(tester);

    expect(find.text('Send a link'), findsNothing);
    expect(find.text('Sent'), findsOneWidget);

    await unmount(tester);
  });

  testWidgets('a shared link refused with 429 keeps the link and its title, '
      'to send again', (tester) async {
    await pumpApp(tester);
    await resyncWith(tester, [('a', 'First')]);

    shares.add(
      const Share('https://example.com/shared', subject: 'A shared page'),
    );
    await settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await tester.pump();

    api.sendRequests.single.fail(tooManyRequests(45));
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));

    expect(find.textContaining('Try again in 45 seconds'), findsOneWidget);
    expect(find.text('Send a link'), findsOneWidget);
    expect(find.text('https://example.com/shared'), findsOneWidget);
    expect(find.text('A shared page'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await tester.pump();
    expect(
      api.sendRequests.last.argument,
      const OutgoingLink('https://example.com/shared', title: 'A shared page'),
    );
    expect(api.sendRequests, hasLength(2));

    api.sendRequests.last.succeed(
      LinkItem(
        id: 'b',
        createdAt: DateTime.utc(2026, 12, 20),
        url: 'https://example.com/shared',
        title: 'A shared page',
      ),
    );
    await tester.pump();
    await settle(tester);

    await unmount(tester);
  });

  testWidgets('a shared link shows its subject as the title, and sends it', (
    tester,
  ) async {
    await pumpApp(tester);
    await resyncWith(tester, [('a', 'First')]);

    shares.add(
      const Share(
        'https://example.com/shared',
        subject: '  An example page\u0000 ',
      ),
    );
    await settle(tester);

    expect(find.text('Send a link'), findsOneWidget);
    // As it will be sent: trimmed, without the null character
    expect(find.text('An example page'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await tester.pump();

    expect(
      api.sendRequests.single.argument,
      const OutgoingLink(
        'https://example.com/shared',
        title: 'An example page',
      ),
    );

    api.sendRequests.single.succeed(
      LinkItem(
        id: 'b',
        createdAt: DateTime.utc(2026, 12, 20),
        url: 'https://example.com/shared',
        title: 'An example page',
      ),
    );
    await settle(tester);

    await unmount(tester);
  });

  testWidgets('a shared title goes only with the link it was shared with', (
    tester,
  ) async {
    await pumpApp(tester);
    await resyncWith(tester, [('a', 'First')]);

    shares.add(
      const Share('https://example.com/shared', subject: 'An example page'),
    );
    await settle(tester);
    expect(find.byKey(const Key('send-sheet-title')), findsOneWidget);

    // A note: no title
    await tester.enterText(
      find.byType(TextField),
      'Look at https://example.com/shared',
    );
    await tester.pump();
    expect(find.text('Send a note'), findsOneWidget);
    expect(find.byKey(const Key('send-sheet-title')), findsNothing);

    // Another link: no title
    await tester.enterText(find.byType(TextField), 'https://example.com/other');
    await tester.pump();
    expect(find.text('Send a link'), findsOneWidget);
    expect(find.byKey(const Key('send-sheet-title')), findsNothing);

    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await tester.pump();
    expect(
      api.sendRequests.single.argument,
      const OutgoingLink('https://example.com/other'),
    );

    api.sendRequests.single.succeed(
      LinkItem(
        id: 'b',
        createdAt: DateTime.utc(2026, 12, 20),
        url: 'https://example.com/other',
      ),
    );
    await settle(tester);

    await unmount(tester);
  });

  testWidgets('the shared link typed back has its title again', (tester) async {
    await pumpApp(tester);
    await resyncWith(tester, [('a', 'First')]);

    shares.add(
      const Share('https://example.com/shared', subject: 'An example page'),
    );
    await settle(tester);

    await tester.enterText(find.byType(TextField), 'https://example.com/x');
    await tester.pump();
    await tester.enterText(
      find.byType(TextField),
      ' https://example.com/shared ',
    );
    await tester.pump();

    expect(find.text('An example page'), findsOneWidget);

    await unmount(tester);
  });

  testWidgets('a shared note shows no title, and sends none', (tester) async {
    await pumpApp(tester);
    await resyncWith(tester, [('a', 'First')]);

    shares.add(const Share('Some shared words', subject: 'A subject'));
    await settle(tester);

    expect(find.text('Send a note'), findsOneWidget);
    expect(find.text('A subject'), findsNothing);

    await tester.tap(find.widgetWithText(FilledButton, 'Send'));
    await tester.pump();
    expect(
      api.sendRequests.single.argument,
      const OutgoingNote('Some shared words'),
    );

    api.sendRequests.single.succeed(note('b', 'Some shared words'));
    await settle(tester);

    await unmount(tester);
  });

  testWidgets('a subject that is only the URL shows no title', (tester) async {
    await pumpApp(tester);
    await resyncWith(tester, [('a', 'First')]);

    shares.add(
      const Share(
        'https://example.com/shared',
        subject: 'https://example.com/shared',
      ),
    );
    await settle(tester);

    expect(find.byKey(const Key('send-sheet-title')), findsNothing);

    await unmount(tester);
  });

  testWidgets('a share while the sheet is open replaces it', (tester) async {
    await pumpApp(tester);
    await resyncWith(tester, [('a', 'First')]);

    await tester.tap(find.text('Send'));
    await settle(tester);
    await tester.enterText(find.byType(TextField), 'A draft');
    await tester.pump();

    shares.add(const Share('Shared text'));
    await settle(tester);

    expect(find.byType(TextField), findsOneWidget, reason: 'one sheet');
    expect(find.text('Shared text'), findsOneWidget);
    expect(find.text('A draft'), findsNothing);

    // The sheet that closed doesn't count as the open one
    shares.add(const Share('Shared again'));
    await settle(tester);

    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('Shared again'), findsOneWidget);

    await unmount(tester);
  });

  testWidgets('shows that it is signed out after a 401, and can try again', (
    tester,
  ) async {
    await pumpApp(tester);
    api.stream.resync();
    await tester.pump();
    api.pendingLists.single.fail(unauthorized);
    await tester.pump();

    expect(find.text('Signed out'), findsOneWidget);
    expect(find.textContaining('did not accept this device'), findsOneWidget);

    await tester.tap(find.text('Try again'));
    await tester.pump();
    expect(api.streams, hasLength(2));
    expect(find.text('Live'), findsOneWidget);

    await unmount(tester);
  });
}

typedef NoteItemArgs = (String id, String text);

extension on (String, String) {
  String get id => $1;
  String get text => $2;
}
