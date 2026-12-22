import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// The ids of the pictures the provider last said it has, heard without listening to it, which would
/// have it hear more than it does with no card on the screen.
final class KeptPictures extends ProviderObserver {
  String ids = '';

  @override
  void didUpdateProvider(
    ProviderObserverContext context,
    Object? previousValue,
    Object? newValue,
  ) {
    if (newValue case final Map<String, Uint8List> pictures) {
      ids = (pictures.keys.toList()..sort()).join();
    }
  }
}

/// An image of [width] by [height] pixels, all of [color], as the API might send it: the app decodes
/// whatever arrives. Drawing it takes real time.
Future<Uint8List> imageOf(
  WidgetTester tester,
  int width,
  int height, {
  ui.Color color = const ui.Color(0xFF884400),
}) async => (await tester.runAsync(() async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(color, ui.BlendMode.src);
  final image = await recorder.endRecording().toImage(width, height);
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return png!.buffer.asUint8List();
}))!;
