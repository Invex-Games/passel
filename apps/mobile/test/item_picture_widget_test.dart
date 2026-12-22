import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:passel/api/api_exception.dart';
import 'package:passel/api/items.dart';
import 'package:passel/app.dart';
import 'package:passel/files/phone_files.dart';
import 'package:passel/files/thumbnails.dart';
import 'package:passel/providers.dart';
import 'package:passel/share/share_intents.dart';
import 'package:passel/theme/motion.dart';
import 'package:passel/theme/passel_tokens.g.dart';
import 'package:passel/ui/item_card.dart';
import 'package:passel/ui/item_picture.dart';

import 'support/fake_files.dart';
import 'support/fake_passel_api.dart';
import 'support/fake_pictures.dart';

/// The pictures on the cards of image files.
void main() {
  late FakePasselApi api;
  late KeptPictures kept;

  tearDown(() => SystemMotion.scale.value = 1);

  /// Shows the feed with [items] in it, on a phone of 400 by 800.
  Future<void> pumpFeed(
    WidgetTester tester,
    List<Item> items, {
    Size size = const Size(400, 800),
    double pixelRatio = 1,
    int? memoryLimit,
  }) async {
    tester.view.physicalSize = size * pixelRatio;
    tester.view.devicePixelRatio = pixelRatio;
    addTearDown(tester.view.reset);
    api = FakePasselApi();
    kept = KeptPictures();
    await tester.pumpWidget(
      ProviderScope(
        observers: [kept],
        overrides: [
          passelApiProvider.overrideWithValue(api),
          phoneFilesProvider.overrideWithValue(FakePhoneFiles()),
          sharesProvider.overrideWithValue(const Stream.empty()),
          randomProvider.overrideWithValue(FixedRandom()),
          if (memoryLimit != null)
            thumbnailsProvider.overrideWith(
              () => Thumbnails(memoryLimit: memoryLimit),
            ),
        ],
        child: const PasselApp(useDynamicColor: false),
      ),
    );
    await tester.pump();
    api.stream.resync();
    await tester.pump();
    api.pendingLists.single.succeed(page(items));
    await tester.pump();
    await tester.pump();
  }

  // Closes the stream and its timers before the test ends
  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  Finder card(String id) =>
      find.byWidgetPredicate((w) => w is ItemCard && w.item.id == id);
  Finder picture(String id) =>
      find.descendant(of: card(id), matching: find.byType(ItemPicture));
  Finder pixels(String id) =>
      find.descendant(of: card(id), matching: find.byType(RawImage));
  Finder icon(String id) =>
      find.descendant(of: card(id), matching: find.byIcon(Icons.image_rounded));

  double iconOpacity(WidgetTester tester, String id) => tester
      .widget<FadeTransition>(
        find
            .ancestor(of: icon(id), matching: find.byType(FadeTransition))
            .first,
      )
      .opacity
      .value;
  double opacity(WidgetTester tester, String id) =>
      tester.widget<RawImage>(pixels(id)).opacity!.value;

  /// The last request for the picture of [id].
  PendingThumbnail request(String id) =>
      api.thumbnails.lastWhere((t) => t.id == id);
  String asked() => api.thumbnails.map((t) => t.id).join(' ');

  /// Lets the engine decode what has arrived, which takes real time.
  Future<void> decode(WidgetTester tester, [int rounds = 20]) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 2)),
      );
      await tester.pump();
    }
  }

  /// Answers the last request for the picture of [id], and waits until it is on the card.
  Future<void> arrive(WidgetTester tester, String id, Uint8List bytes) async {
    request(id).succeed(bytes);
    await tester.pump();
    for (var i = 0; i < 100 && pixels(id).evaluate().isEmpty; i++) {
      await decode(tester, 1);
    }
    expect(pixels(id), findsOneWidget);
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  group('the card of an image', () {
    testWidgets('has a 4:3 picture across it, and the name under that', (
      tester,
    ) async {
      final photograph = await imageOf(tester, 1024, 768);
      await pumpFeed(tester, [photo('a')]);

      final box = tester.getRect(picture('a'));
      final around = tester.getRect(
        find.descendant(of: card('a'), matching: find.byType(Card)),
      );
      expect(box.width / box.height, closeTo(4 / 3, 0.001));
      expect(box.left, around.left + 20);
      expect(box.right, around.right - 20);
      expect(tester.getTopLeft(find.text('a.jpg')).dy, box.bottom + 16);
      expect(tester.getTopLeft(find.text('a.jpg')).dx, box.left);
      expect(find.text('Image, 178 KB'), findsOneWidget);
      expect(
        tester
            .widget<ClipRRect>(
              find.descendant(
                of: picture('a'),
                matching: find.byType(ClipRRect),
              ),
            )
            .borderRadius,
        BorderRadius.circular(PasselShape.largeIncreased),
      );

      // The icon stands in the middle until the picture is there, and nowhere else
      expect(icon('a'), findsOneWidget);
      expect(tester.getCenter(icon('a')), box.center);
      expect(iconOpacity(tester, 'a'), 1);

      await arrive(tester, 'a', photograph);
      await settle(tester);
      expect(tester.widget<RawImage>(pixels('a')).fit, BoxFit.cover);
      expect(tester.getRect(pixels('a')), box);
      expect(opacity(tester, 'a'), 1);
      // Nothing but the surface is behind a transparent picture
      expect(iconOpacity(tester, 'a'), 0);

      await unmount(tester);
    });

    testWidgets('never changes size, whatever the answer is', (tester) async {
      final tall = await imageOf(tester, 100, 1000);
      await pumpFeed(tester, [
        for (final id in ['a', 'b', 'c', 'd']) photo(id),
      ], size: const Size(400, 2400));

      Map<String, Rect> places() => {
        for (final id in ['a', 'b', 'c', 'd']) id: tester.getRect(card(id)),
      };
      final before = places();

      await arrive(tester, 'a', tall);
      request('b').fail(const ApiException(status: 404, message: 'None'));
      request('c').fail(const ApiException.network('gone'));
      request('d').succeed(utf8.encode('Not an image'));
      await decode(tester);
      await settle(tester);

      expect(places(), before);
      for (final id in ['b', 'c', 'd']) {
        expect(pixels(id), findsNothing);
        expect(iconOpacity(tester, id), 1);
      }
      expect(asked(), 'a b c d');

      await unmount(tester);
    });

    testWidgets('fits a narrow phone with text at twice its size', (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final photograph = await imageOf(tester, 40, 30);
      await pumpFeed(tester, [
        file(
          'a',
          name: '${'A very long name ' * 12}.jpg',
          mediaType: 'image/jpeg',
        ),
      ], size: const Size(320, 1600));
      final before = tester.getSize(card('a'));

      await arrive(tester, 'a', photograph);
      await settle(tester);

      // An overflow fails the test by itself
      expect(tester.getSize(card('a')), before);
      final box = tester.getSize(picture('a'));
      expect(box.width / box.height, closeTo(4 / 3, 0.001));

      await unmount(tester);
    });

    testWidgets(
      'says its name to a screen reader, and nothing of the picture',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final photograph = await imageOf(tester, 40, 30);
        await pumpFeed(tester, [photo('a')]);
        await arrive(tester, 'a', photograph);
        await settle(tester);

        expect(
          tester.getSemantics(find.text('a.jpg')),
          matchesSemantics(label: 'a.jpg\nImage, 178 KB'),
        );
        expect(
          find.descendant(
            of: picture('a'),
            matching: find.byWidgetPredicate(
              (w) => w is Semantics && w.properties.label != null,
            ),
          ),
          findsNothing,
        );

        semantics.dispose();
        await unmount(tester);
      },
    );
  });

  group('the height of a picture', () {
    /// Expects the picture of [id] across its whole card, [height] high.
    void expectHeight(WidgetTester tester, String id, double height) {
      final box = tester.getRect(picture(id));
      final around = tester.getRect(
        find.descendant(of: card(id), matching: find.byType(Card)),
      );
      final name = tester.getRect(find.text('$id.jpg'));
      expect(box.left, closeTo(around.left + 20, 0.001));
      expect(box.right, closeTo(around.right - 20, 0.001));
      expect(box.height, closeTo(height, 0.001));
      expect(name.top, closeTo(box.bottom + 16, 0.001));
    }

    double threeQuartersOfWidth(WidgetTester tester, String id) =>
        tester.getSize(picture(id)).width * 3 / 4;

    // A picture of each shape, and none: the size is the window's and the card's alone
    for (final (name, size, isLimited) in [
      ('on a phone held upright', const Size(400, 800), false),
      ('on a phone held sideways', const Size(800, 400), true),
      ('on a tablet held upright', const Size(800, 1280), false),
      ('on a tablet held sideways', const Size(1280, 800), true),
      ('in the upper half of a split screen', const Size(400, 420), true),
      ('beside another app on a tablet', const Size(640, 800), true),
      ('beside another app, in a narrow window', const Size(420, 800), false),
    ]) {
      testWidgets('$name is ${isLimited ? 'half the window' : '4:3'}, '
          'before and after it arrives', (tester) async {
        final images = [
          await imageOf(tester, 1024, 768),
          await imageOf(tester, 100, 1000),
          await imageOf(tester, 1000, 100),
        ];

        for (final image in [...images, null]) {
          await pumpFeed(tester, [photo('a')], size: size);
          final height = isLimited
              ? size.height / 2
              : threeQuartersOfWidth(tester, 'a');
          expect(height, lessThanOrEqualTo(size.height / 2));
          expectHeight(tester, 'a', height);
          final before = tester.getRect(card('a'));
          final box = tester.getRect(picture('a'));
          expect(tester.getCenter(icon('a')), box.center);

          if (image == null) {
            request('a').fail(const ApiException(status: 404, message: 'None'));
          } else {
            await arrive(tester, 'a', image);
            expect(tester.getRect(pixels('a')), box);
          }
          await settle(tester);
          expect(tester.getRect(card('a')), before);
          expect(tester.getRect(picture('a')), box);

          await unmount(tester);
        }
      });
    }

    testWidgets('follows the phone as it is turned, and the picture with it', (
      tester,
    ) async {
      final photograph = await imageOf(tester, 1024, 768);
      await pumpFeed(tester, [photo('a')]);
      await arrive(tester, 'a', photograph);
      await settle(tester);
      final upright = tester.getSize(card('a'));

      Size decoded() {
        final image = tester.widget<RawImage>(pixels('a')).image!;
        return Size(image.width.toDouble(), image.height.toDouble());
      }

      expectHeight(tester, 'a', threeQuartersOfWidth(tester, 'a'));

      // Sideways, it is there from the first frame, and then decoded for its new width
      tester.view.physicalSize = const Size(800, 400);
      await tester.pump();
      expectHeight(tester, 'a', 200);
      expect(tester.getRect(pixels('a')), tester.getRect(picture('a')));
      expect(opacity(tester, 'a'), 1);
      await decode(tester);
      final width = tester.getSize(picture('a')).width;
      expect(decoded(), Size(width, width * 3 / 4));
      expect(opacity(tester, 'a'), 1);

      tester.view.physicalSize = const Size(400, 800);
      await tester.pump();
      await decode(tester);
      expect(tester.getSize(card('a')), upright);
      expect(decoded(), tester.getSize(picture('a')));
      expect(asked(), 'a');

      await unmount(tester);
    });

    testWidgets('is the same with the keyboard open', (tester) async {
      await pumpFeed(tester, [photo('a')], size: const Size(1280, 800));
      expectHeight(tester, 'a', 400);
      final before = tester.getSize(card('a'));

      tester.view.viewInsets = const FakeViewPadding(bottom: 350);
      await tester.pump();
      // The feed did make room for it
      expect(tester.getSize(find.byType(CustomScrollView)).height, 450);
      expectHeight(tester, 'a', 400);
      expect(tester.getSize(card('a')), before);

      // One that arrives meanwhile is no smaller
      api.stream.created(photo('b'));
      await settle(tester);
      expectHeight(tester, 'b', 400);

      await unmount(tester);
    });
  });

  testWidgets('any other file has its icon beside its name, and no picture', (
    tester,
  ) async {
    await pumpFeed(tester, [
      file('a', name: 'menu.pdf'),
      note('b'),
      // A name says nothing of what the API can make a picture of
      file('c', name: 'c.jpg', mediaType: 'application/octet-stream'),
    ]);

    expect(find.byType(ItemPicture), findsNothing);
    expect(api.thumbnails, isEmpty);
    expect(
      tester.getRect(find.byIcon(Icons.picture_as_pdf_rounded)).right,
      lessThan(tester.getRect(find.text('menu.pdf')).left),
    );

    await unmount(tester);
  });

  group('a picture that arrives', () {
    testWidgets('fades in', (tester) async {
      final photograph = await imageOf(tester, 40, 30);
      await pumpFeed(tester, [photo('a')]);

      await arrive(tester, 'a', photograph);
      expect(opacity(tester, 'a'), 0);
      await tester.pump(const Duration(milliseconds: 60));
      expect(opacity(tester, 'a'), inExclusiveRange(0, 1));
      expect(
        iconOpacity(tester, 'a'),
        closeTo(1 - opacity(tester, 'a'), 0.001),
      );
      await settle(tester);
      expect(opacity(tester, 'a'), 1);

      await unmount(tester);
    });

    testWidgets('is there at once when motion is reduced', (tester) async {
      final photograph = await imageOf(tester, 40, 30);

      for (final reduce in [
        () => SystemMotion.scale.value = 0,
        () {
          SystemMotion.scale.value = 1;
          tester.platformDispatcher.accessibilityFeaturesTestValue =
              const FakeAccessibilityFeatures(disableAnimations: true);
        },
      ]) {
        reduce();
        await pumpFeed(tester, [photo('a')]);
        await arrive(tester, 'a', photograph);
        expect(opacity(tester, 'a'), 1);
        expect(tester.hasRunningAnimations, isFalse);
        await unmount(tester);
      }
      tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
    });

    testWidgets('is decoded no larger than it is shown', (tester) async {
      final large = await imageOf(tester, 1024, 1024);
      final small = await imageOf(tester, 60, 90);
      await pumpFeed(
        tester,
        [photo('a'), photo('b')],
        size: const Size(400, 1200),
        pixelRatio: 2,
      );
      final box = tester.getSize(picture('a')) * 2;

      await arrive(tester, 'a', large);
      await arrive(tester, 'b', small);

      Size decoded(String id) {
        final image = tester.widget<RawImage>(pixels(id)).image!;
        return Size(image.width.toDouble(), image.height.toDouble());
      }

      // Cropped to 4:3, a square covers the width
      expect(decoded('a'), Size.square(box.width));
      expect(decoded('b'), const Size(60, 90));

      // Turning the phone makes the card wider
      tester.view.physicalSize = const Size(900, 2400);
      await tester.pump();
      await decode(tester);
      expect(
        decoded('a'),
        Size.square((tester.getSize(picture('a')) * 2).width),
      );
      expect(decoded('a').width, greaterThan(box.width));
      expect(asked(), 'a b');

      await unmount(tester);
    });

    testWidgets("is not in Flutter's image cache", (tester) async {
      final photograph = await imageOf(tester, 40, 30);
      await pumpFeed(tester, [photo('a')]);
      await arrive(tester, 'a', photograph);

      final cache = PaintingBinding.instance.imageCache;
      expect(cache.currentSize + cache.liveImageCount, 0);
      expect(cache.pendingImageCount, 0);

      await unmount(tester);
    });

    testWidgets('is a WebP, as the API sends it', (tester) async {
      await pumpFeed(tester, [photo('a')]);

      // One pixel
      await arrive(
        tester,
        'a',
        base64.decode(
          'UklGRiIAAABXRUJQVlA4IBYAAAAwAQCdASoBAAEADsD+JaQAA3AAAAAA',
        ),
      );

      await unmount(tester);
    });
  });

  group('only a card on the screen', () {
    // Each card takes over 400 of the 800 there are, so two or three show at a time
    final photos = [for (var i = 0; i < 50; i++) photo('$i')];

    Future<void> scroll(WidgetTester tester, double by) async {
      await tester.drag(find.byType(CustomScrollView), Offset(0, -by));
      await tester.pump();
      await tester.pump();
    }

    testWidgets('asks, not one the list builds ahead', (tester) async {
      await pumpFeed(tester, photos);

      await scroll(tester, 150);

      // Built, but below the screen
      Finder built(String id) => find.byWidgetPredicate(
        (w) => w is ItemPicture && w.id == id,
        skipOffstage: false,
      );
      final ahead = photos
          .map((item) => item.id)
          .lastWhere((id) => built(id).evaluate().isNotEmpty);
      expect(tester.getRect(built(ahead)).top, greaterThan(800));
      expect(asked(), startsWith('0'));
      expect(asked().split(' '), isNot(contains(ahead)));

      await scroll(tester, 400);
      expect(api.pendingThumbnails, contains(ahead));

      await unmount(tester);
    });

    testWidgets('has its request go on: one that leaves gives it up', (
      tester,
    ) async {
      await pumpFeed(tester, photos);
      await scroll(tester, 2000);

      expect(request('0').isAborted, isTrue);
      expect(api.pendingThumbnails, isNotEmpty);
      for (final id in api.pendingThumbnails) {
        expect(tester.getRect(picture(id)).top, lessThan(800));
        expect(tester.getRect(picture(id)).bottom, greaterThan(0));
      }

      await unmount(tester);
    });

    testWidgets('asks again after a failure, once it is shown again', (
      tester,
    ) async {
      await pumpFeed(tester, photos);
      request('0').fail(const ApiException.network('gone'));
      await settle(tester);
      expect(asked().split(' ').where((id) => id == '0'), hasLength(1));

      await scroll(tester, 2000);
      await scroll(tester, -3000);
      expect(asked().split(' ').where((id) => id == '0'), hasLength(2));

      await unmount(tester);
    });

    testWidgets('shows the one it already has at once', (tester) async {
      final photograph = await imageOf(tester, 40, 30);
      await pumpFeed(tester, photos);
      await arrive(tester, '0', photograph);
      await settle(tester);

      await scroll(tester, 4000);
      expect(card('0'), findsNothing);

      await scroll(tester, -4500);
      await decode(tester);
      expect(pixels('0'), findsOneWidget);
      expect(asked().split(' ').where((id) => id == '0'), hasLength(1));

      await unmount(tester);
    });

    testWidgets('asks once a fast scroll slows down, and not on the way', (
      tester,
    ) async {
      await pumpFeed(tester, photos);
      await tester.fling(
        find.byType(CustomScrollView),
        const Offset(0, -600),
        9000,
      );
      final before = api.thumbnails.length;
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
      expect(api.thumbnails, hasLength(before));

      await tester.pumpAndSettle();
      expect(api.pendingThumbnails, isNotEmpty);
      expect(api.pendingThumbnails.toSet(), {
        for (final item in photos)
          if (picture(item.id).evaluate().isNotEmpty)
            if (tester.getRect(picture(item.id)) case final place
                when place.top < 800 && place.bottom > 0)
              item.id,
      });

      await unmount(tester);
    });

    testWidgets('keeps its picture in a fast scroll, when room is needed', (
      tester,
    ) async {
      final photograph = await imageOf(tester, 40, 30);
      // Room for one picture
      await pumpFeed(tester, photos, memoryLimit: photograph.length);
      await arrive(tester, '0', photograph);
      await settle(tester);
      await scroll(tester, 900);
      expect(picture('0'), findsNothing);

      // Back towards the top at speed: 0 comes in before the other has left
      await tester.fling(
        find.byType(CustomScrollView),
        const Offset(0, 300),
        9000,
      );
      await tester.pump();
      bool isBack() =>
          picture('0').evaluate().isNotEmpty &&
          tester.getRect(picture('0')).bottom > 0;
      for (var i = 0; i < 50 && !isBack(); i++) {
        await tester.pump(const Duration(milliseconds: 8));
      }
      expect(isBack(), isTrue);
      expect(
        Scrollable.recommendDeferredLoadingForContext(
          tester.element(picture('0')),
        ),
        isTrue,
      );
      final other = api.pendingThumbnails.first;
      request(other).succeed(photograph);
      await tester.pump();
      expect(kept.ids, '0$other');

      await tester.pumpAndSettle();
      await unmount(tester);
    });

    testWidgets('asks: another page over the feed gives it up', (tester) async {
      await pumpFeed(tester, [photo('a'), photo('b')]);
      request('a').fail(const ApiException.network('gone'));
      expect(asked(), 'a b');

      await tester.tap(find.byTooltip('More'));
      await settle(tester);
      await tester.tap(find.text('Devices'));
      await settle(tester);
      await settle(tester);
      expect(request('b').isAborted, isTrue);
      expect(api.pendingThumbnails, isEmpty);

      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(api.pendingThumbnails.toSet(), {'a', 'b'});

      await unmount(tester);
    });

    testWidgets('asks: leaving the app gives it up until it is back', (
      tester,
    ) async {
      await pumpFeed(tester, [photo('a')]);

      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pump();
      expect(api.pendingThumbnails, isEmpty);

      for (final state in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pump();
      expect(api.pendingThumbnails, ['a']);

      await unmount(tester);
    });

    testWidgets('asks: arriving ones push it off the screen', (tester) async {
      await pumpFeed(tester, [photo('a')]);
      expect(api.pendingThumbnails, ['a']);

      for (final id in ['b', 'c', 'd']) {
        api.stream.created(photo(id));
        await settle(tester);
      }

      expect(request('a').isAborted, isTrue);
      expect(api.pendingThumbnails, isNot(contains('a')));
      expect(api.pendingThumbnails, contains('d'));

      await unmount(tester);
    });
  });

  group('a picture goes', () {
    testWidgets('with its item, deleted while another page is over the feed', (
      tester,
    ) async {
      final photograph = await imageOf(tester, 40, 30);
      await pumpFeed(tester, [photo('a')]);
      await arrive(tester, 'a', photograph);
      expect(kept.ids, 'a');
      final image = tester.widget<RawImage>(pixels('a')).image!;

      await tester.tap(find.byTooltip('More'));
      await settle(tester);
      await tester.tap(find.text('Devices'));
      await settle(tester);
      await settle(tester);

      api.stream.deleted('a');
      await tester.pump();
      expect(kept.ids, '');
      expect(image.debugDisposed, isTrue);

      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(card('a'), findsNothing);

      await unmount(tester);
    });

    testWidgets('and its pixels are freed with the card', (tester) async {
      final photograph = await imageOf(tester, 40, 30);
      await pumpFeed(tester, [photo('a')]);
      await arrive(tester, 'a', photograph);
      final ui.Image image = tester.widget<RawImage>(pixels('a')).image!;
      expect(image.debugDisposed, isFalse);

      api.stream.deleted('a');
      await settle(tester);
      expect(image.debugDisposed, isTrue);

      await unmount(tester);
    });
  });
}
