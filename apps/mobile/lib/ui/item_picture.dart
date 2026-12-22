import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../files/thumbnails.dart';
import '../providers.dart';
import '../theme/motion.dart';
import '../theme/passel_tokens.g.dart';

/// The picture of the image file [id], on its card: 4:3 across the width it is given, but no taller
/// than half of the app's window, and cropped from the centre. Until it arrives, and for good when
/// there is none, the image icon stands on a tonal surface in its place, so the card doesn't change
/// size with it.
///
/// It asks for the picture only while this is on the screen itself. Its pixels are held here alone
/// and go with the card, never in Flutter's image cache, which would keep them after the item is
/// deleted.
class ItemPicture extends ConsumerStatefulWidget {
  const ItemPicture({
    super.key,
    required this.id,
    required this.background,
    required this.foreground,
  });

  final String id;

  /// The colours of the surface, which shows through a transparent picture too, and of the icon.
  final Color background;
  final Color foreground;

  @override
  ConsumerState<ItemPicture> createState() => _ItemPictureState();
}

class _ItemPictureState extends ConsumerState<ItemPicture>
    with SingleTickerProviderStateMixin {
  // Kept for dispose, which can't read a provider
  late final Thumbnails _thumbnails;
  late final AnimationController _fade = AnimationController(vsync: this);

  // The picture as the API sent it, and decoded
  Uint8List? _bytes;
  ui.Image? _pixels;

  // What was last decoded, whether it worked or not, and for how many pixels on the screen
  (Uint8List, Size)? _decoded;
  bool _isDecoding = false;

  bool _isUnderPage = false;
  double _pixelRatio = 1;

  @override
  void initState() {
    super.initState();
    _thumbnails = ref.read(thumbnailsProvider.notifier);
    // Not watched in build, which is paused while another page covers the feed: the picture of a
    // deleted item must go then too
    final picture = thumbnailsProvider.select(
      (pictures) => pictures[widget.id],
    );
    _bytes = ref.read(picture);
    ref.listenManual(picture, (_, bytes) => setState(() => _hold(bytes)));
    _lookAfterEachFrame();
  }

  void _hold(Uint8List? bytes) {
    _bytes = bytes;
    if (bytes != null) return;

    // Forgotten: its item is gone, or others needed the room
    _pixels?.dispose();
    _pixels = null;
    _decoded = null;
    _fade.value = 0;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Flutter stops the animations of a page that another one covers
    _isUnderPage = !TickerMode.valuesOf(context).enabled;
    _pixelRatio = MediaQuery.devicePixelRatioOf(context);
  }

  @override
  void dispose() {
    _thumbnails.hidden(widget.id);
    _pixels?.dispose();
    _fade.dispose();
    super.dispose();
  }

  /// Everything that can move a card draws a frame: scrolling, an item arriving above it, a page
  /// over the feed. This asks for no frames of its own.
  void _lookAfterEachFrame() =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _look();
        _lookAfterEachFrame();
      });

  void _look() {
    final isOnScreen = _isOnScreen();
    final isPassing = Scrollable.recommendDeferredLoadingForContext(context);

    // A fast scroll shows each card for a moment only: one without its picture waits to ask. One that
    // has it says so all the same, so that the picture isn't given up for another's
    if (!isOnScreen) {
      _thumbnails.hidden(widget.id);
    } else if (!isPassing || _bytes != null) {
      _thumbnails.shown(widget.id);
    }

    if (isPassing) {
      // The list may slow down with no frame after its last one
      WidgetsBinding.instance.ensureVisualUpdate();
    } else {
      _decode();
    }
  }

  /// Whether any of this is in the part of the list on the screen: the list builds its cards a
  /// little before they get there.
  bool _isOnScreen() {
    if (_isUnderPage) return false;

    final box = context.findRenderObject()! as RenderBox;
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return true;

    final place = MatrixUtils.transformRect(
      box.getTransformTo(viewport),
      Offset.zero & box.size,
    );
    // One that the list keeps alive without showing it has no place
    return place.isFinite && place.overlaps(viewport.paintBounds);
  }

  /// Decodes the picture for the size it is shown at, away from the UI's thread.
  Future<void> _decode() async {
    final bytes = _bytes;
    if (bytes == null || _isDecoding) return;

    final size = (context.findRenderObject()! as RenderBox).size * _pixelRatio;
    if (_decoded == (bytes, size)) return;
    _decoded = (bytes, size);
    _isDecoding = true;

    ui.Image? pixels;
    try {
      pixels = await decodeToCover(bytes, size);
    } on Object {
      // Not an image this phone can show: the icon stays
    } finally {
      _isDecoding = false;
    }

    if (!mounted || !identical(bytes, _bytes)) {
      pixels?.dispose();
      if (mounted) unawaited(_decode());
      return;
    }
    if (pixels == null) return;

    final isFirst = _pixels == null;
    setState(() {
      _pixels?.dispose();
      _pixels = pixels;
    });
    if (!isFirst) return;

    if (_isOnScreen() && !SystemMotion.reduced(context)) {
      final spring = SpringCurve(PasselMotion.slowEffects);
      unawaited(_fade.animateTo(1, duration: spring.duration, curve: spring));
    } else {
      _fade.value = 1;
    }
  }

  @override
  Widget build(BuildContext context) {
    final pixels = _pixels;

    // The file's name is beside it for a screen reader
    return ExcludeSemantics(
      child: ConstrainedBox(
        // The window's own height, which an open keyboard leaves as it is. Held to the whole width,
        // the picture gives up 4:3 at the limit instead of getting narrower
        constraints: BoxConstraints(
          minWidth: double.infinity,
          maxHeight: MediaQuery.heightOf(context) / 2,
        ),
        child: AspectRatio(
          aspectRatio: 4 / 3,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(PasselShape.largeIncreased),
            child: ColoredBox(
              color: widget.background,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  FadeTransition(
                    opacity: ReverseAnimation(_fade),
                    child: Icon(
                      Icons.image_rounded,
                      size: 64,
                      color: widget.foreground,
                    ),
                  ),
                  if (pixels != null)
                    RawImage(image: pixels, fit: BoxFit.cover, opacity: _fade),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Decodes [bytes] for a picture that covers [size], in pixels on the screen. It is made smaller to
/// fit, and never larger than it is.
Future<ui.Image> decodeToCover(Uint8List bytes, Size size) async {
  final codec = await ui.instantiateImageCodecWithSize(
    await ui.ImmutableBuffer.fromUint8List(bytes),
    getTargetSize: (width, height) {
      final scale = min(1.0, max(size.width / width, size.height / height));
      return ui.TargetImageSize(
        width: max(1, (width * scale).round()),
        height: max(1, (height * scale).round()),
      );
    },
  );
  try {
    return (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
}
