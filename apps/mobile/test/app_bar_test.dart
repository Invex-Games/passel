import 'dart:async';
import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:passel/api/api_exception.dart';
import 'package:passel/api/devices.dart';
import 'package:passel/feed/feed_state.dart';
import 'package:passel/providers.dart';
import 'package:passel/push/push_store.dart';
import 'package:passel/theme/passel_theme.dart';
import 'package:passel/theme/passel_tokens.g.dart';
import 'package:passel/ui/account_screen.dart';
import 'package:passel/ui/devices_screen.dart';
import 'package:passel/ui/feed_screen.dart';

import 'support/fake_passel_api.dart';
import 'support/fake_push.dart';

/// Whether the app bars fit, on every screen that has one, on narrow phones with large text.
void main() {
  late FakePasselApi api;

  // The request for the event stream, while a test keeps the feed connecting
  Completer<Stream<List<int>>>? opening;

  // The tests' own font has only square letters, far wider than Passel's
  setUpAll(() async {
    final font = File('assets/fonts/RobotoFlex.ttf').readAsBytesSync();
    final loader = FontLoader(passelFontFamily)
      ..addFont(Future.value(ByteData.sublistView(font)));
    await loader.load();
  });

  void setPhone(WidgetTester tester, double width, double textScale) {
    tester.view.physicalSize = Size(width, 640);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 24);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> pumpHome(WidgetTester tester, Widget home) async {
    api = FakePasselApi();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          passelApiProvider.overrideWithValue(api),
          randomProvider.overrideWithValue(FixedRandom()),
          pushStoreProvider.overrideWithValue(MemoryPushStore()),
          deviceNamesProvider.overrideWithValue(const FixedDeviceNames(null)),
        ],
        child: MaterialApp(
          theme: passelTheme(brandColorScheme(Brightness.light)),
          home: home,
        ),
      ),
    );
    await tester.pump();
  }

  /// The feed with enough items to scroll, and its connection at [status].
  Future<void> pumpFeed(WidgetTester tester, StreamStatus status) async {
    await pumpHome(tester, const FeedScreen());
    api.stream.resync();
    await tester.pump();
    api.pendingLists.single.succeed(
      page([for (var i = 0; i < 12; i++) note('n$i', 'Note $i')]),
    );
    await tester.pump();
    if (status == StreamStatus.live) return;

    if (status != StreamStatus.reconnecting) {
      api.openFailures.add(
        const ApiException(status: 401, message: 'Signed out'),
      );
    }
    await api.stream.close();
    await settle(tester);
    if (status == StreamStatus.reconnecting) return;

    // The next attempt is refused
    await tester.pump(const Duration(seconds: 3));
    await settle(tester);
    if (status == StreamStatus.signedOut) return;

    final request = opening = Completer<Stream<List<int>>>();
    api.openOverride = () => request.future;
    await tester.tap(find.text('Try again'));
    await settle(tester);
  }

  /// A page over another one, so that its app bar has the button that goes back.
  Future<void> pumpPage(WidgetTester tester, Widget page) async {
    await pumpHome(tester, const Scaffold());
    unawaited(
      tester
          .state<NavigatorState>(find.byType(Navigator))
          .push(MaterialPageRoute<void>(builder: (_) => page)),
    );
    await settle(tester);
  }

  Future<void> pumpDevices(WidgetTester tester) async {
    final now = DateTime.utc(2026, 12, 21);
    await pumpPage(tester, DevicesScreen(now: () => now));
    api.deviceListRequests.single.succeed([
      for (var i = 0; i < 8; i++)
        Device(
          id: 'd$i',
          name: 'Phone $i',
          kind: 'android',
          signedInAt: now,
          lastSeenAt: now,
          current: false,
          push: false,
        ),
    ]);
    await settle(tester);
  }

  Future<void> collapse(WidgetTester tester) async {
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -300));
    await settle(tester);
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    // Answered now, as the request's timeout would outlive the test
    opening?.complete(const Stream.empty());
    opening = null;
    await tester.pump();
  }

  final toolbar = find.byType(NavigationToolbar);

  /// The title in the line of the buttons, which shows once the page is scrolled.
  Finder collapsedTitle(String title) =>
      find.descendant(of: toolbar, matching: find.text(title));

  Finder expandedTitle(String title) => find.descendant(
    of: find.byType(FlexibleSpaceBarSettings),
    matching: find.byElementPredicate(
      (e) =>
          e.widget is Text &&
          (e.widget as Text).data == title &&
          e.findAncestorWidgetOfExactType<NavigationToolbar>() == null,
    ),
  );

  void expectWhole(WidgetTester tester, Finder text) {
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(of: text, matching: find.byType(RichText)),
    );
    expect(paragraph.didExceedMaxLines, isFalse, reason: '$text is cut off');
    expect(
      paragraph.size.width,
      greaterThanOrEqualTo(paragraph.getMaxIntrinsicWidth(double.infinity)),
      reason: '$text is on one line',
    );
  }

  /// That what the app bar shows is whole, inside [bar], and that none of it overlaps.
  void expectFits(WidgetTester tester, Rect bar, List<Finder> shown) {
    final rects = [for (final finder in shown) tester.getRect(finder)];
    for (final (i, rect) in rects.indexed) {
      expect(bar.expandToInclude(rect), bar, reason: '${shown[i]} is inside');
      for (final (j, other) in rects.indexed.skip(i + 1)) {
        expect(
          rect.overlaps(other),
          isFalse,
          reason: '${shown[i]} and ${shown[j]} overlap',
        );
      }
    }
  }

  /// Checks the app bar at the top of the page, and again once it is scrolled. [others] is what it
  /// shows beside the [title].
  Future<void> expectBarFits(
    WidgetTester tester,
    String title,
    List<Finder> others,
  ) async {
    final bar = find.byType(AppBar);

    expectWhole(tester, expandedTitle(title));
    expectFits(tester, tester.getRect(bar), [expandedTitle(title), ...others]);

    await collapse(tester);
    expect(tester.getSize(bar).height, 64 + 24, reason: 'it is collapsed');
    expectWhole(tester, collapsedTitle(title));
    expectFits(tester, tester.getRect(bar), [collapsedTitle(title), ...others]);
  }

  /// The feed's connection badge, all of it.
  Finder badge(String label) =>
      find.ancestor(of: find.text(label), matching: find.byType(Container));

  const labels = {
    StreamStatus.live: 'Live',
    StreamStatus.connecting: 'Connecting',
    StreamStatus.reconnecting: 'Reconnecting',
    StreamStatus.signedOut: 'Signed out',
  };

  for (final (width, textScale) in [
    (320.0, 1.0),
    (320.0, 1.15),
    (320.0, 1.3),
    (320.0, 2.0),
    (360.0, 2.0),
    (411.0, 2.0),
  ]) {
    group(
      '${width.toInt()} px wide with text at $textScale times its size',
      () {
        for (final MapEntry(key: status, value: label) in labels.entries) {
          testWidgets('the feed\'s app bar fits, "$label"', (tester) async {
            setPhone(tester, width, textScale);
            await pumpFeed(tester, status);

            expectWhole(tester, find.text(label));
            await expectBarFits(tester, 'Passel', [
              badge(label),
              find.byTooltip('More'),
            ]);
            expectWhole(tester, find.text(label));

            await unmount(tester);
          });
        }

        testWidgets('the account page\'s app bar fits', (tester) async {
          setPhone(tester, width, textScale);
          await pumpPage(tester, const AccountScreen());

          await expectBarFits(tester, 'Account', [find.byTooltip('Back')]);

          await unmount(tester);
        });

        testWidgets('the device list\'s app bar fits', (tester) async {
          setPhone(tester, width, textScale);
          await pumpDevices(tester);

          await expectBarFits(tester, 'Devices', [find.byTooltip('Back')]);

          await unmount(tester);
        });
      },
    );
  }

  testWidgets('the feed\'s app bar fits in bold text too', (tester) async {
    setPhone(tester, 320, 2);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(boldText: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await pumpFeed(tester, StreamStatus.reconnecting);

    await expectBarFits(tester, 'Passel', [
      badge('Reconnecting'),
      find.byTooltip('More'),
    ]);

    await unmount(tester);
  });

  testWidgets('the badge has its full size wherever there is room for it', (
    tester,
  ) async {
    // How large it shows, of the size it is laid out at
    void expectScale(Matcher matcher) {
      final full = tester.getSize(badge('Reconnecting'));
      expect(tester.getRect(badge('Reconnecting')).width / full.width, matcher);
    }

    setPhone(tester, 411, 1);
    await pumpFeed(tester, StreamStatus.reconnecting);
    expectScale(equals(1));
    await collapse(tester);
    expectScale(equals(1));
    await unmount(tester);

    // At the top of the page the title is on a line of its own
    setPhone(tester, 320, 2);
    await pumpFeed(tester, StreamStatus.reconnecting);
    expectScale(equals(1));
    await collapse(tester);
    // As large as with text at its normal size, all the same
    expectScale(inInclusiveRange(0.49, 0.6));

    await unmount(tester);
  });
}
