import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../api/items.dart';
import '../feed/item_deletions.dart';
import '../providers.dart';
import '../theme/motion.dart';
import '../theme/passel_tokens.g.dart';
import 'file_actions.dart';
import 'file_looks.dart';
import 'item_deletion.dart';
import 'item_picture.dart';

/// One item in the feed: a note on the secondary container, a link on the tertiary one, and a file,
/// which can be saved and opened, on the primary one, with a picture when it is an image. Each can be
/// deleted.
class ItemCard extends ConsumerWidget {
  const ItemCard({super.key, required this.item});

  final Item item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final deletion = ref.watch(
      itemDeletionsProvider.select((deletions) => deletions[item.id]),
    );

    final (
      Color background,
      Color foreground,
      IconData icon,
      String kind,
    ) = switch (item) {
      NoteItem() => (
        scheme.secondaryContainer,
        scheme.onSecondaryContainer,
        Icons.notes_rounded,
        'Note',
      ),
      LinkItem() => (
        scheme.tertiaryContainer,
        scheme.onTertiaryContainer,
        Icons.link_rounded,
        'Link',
      ),
      FileItem() => (
        scheme.primaryContainer,
        scheme.onPrimaryContainer,
        Icons.attach_file_rounded,
        'File',
      ),
    };

    return Card(
      color: background,
      child: Padding(
        // The Delete button's own room stands in for some of the space around it
        padding: const EdgeInsets.fromLTRB(20, 4, 8, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 18, color: foreground),
                const SizedBox(width: 8),
                Text(kind, style: text.labelLarge?.copyWith(color: foreground)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    deletion is Deleting
                        ? 'Deleting'
                        : formatWhen(item.createdAt, DateTime.now()),
                    textAlign: TextAlign.end,
                    style: text.labelMedium?.copyWith(
                      color: foreground.withValues(alpha: 0.8),
                    ),
                  ),
                ),
                DeleteButton(item: item, foreground: foreground),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: _content(context, foreground),
            ),
            if (deletion case DeletionFailed(:final message))
              Padding(
                padding: const EdgeInsets.only(top: 16, right: 12),
                child: DeletionProblem(item: item, message: message),
              ),
          ],
        ),
      ),
    );
  }

  Widget _content(BuildContext context, Color foreground) {
    final text = Theme.of(context).textTheme;
    final tonal = foreground.withValues(alpha: 0.12);

    return switch (item) {
      NoteItem(:final text) => SelectableText(
        text,
        style: Theme.of(context).textTheme.titleLarge
            ?.copyWith(color: foreground),
      ),
      LinkItem(:final url, :final title) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title != null)
            Text(title, style: text.titleLarge?.copyWith(color: foreground)),
          SelectableText(
            url,
            style: text.bodyLarge?.copyWith(color: foreground),
          ),
        ],
      ),
      final FileItem file => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FileSummary(
            name: file.name,
            mediaType: file.mediaType,
            size: file.size,
            background: tonal,
            foreground: foreground,
            picture: file.isImage
                ? ItemPicture(
                    key: ValueKey(file.id),
                    id: file.id,
                    background: tonal,
                    foreground: foreground,
                  )
                : null,
          ),
          const SizedBox(height: 16),
          FileActions(item: file),
        ],
      ),
    };
  }
}

/// When an item was sent, for display: "Just now", minutes, hours, then the date.
String formatWhen(DateTime when, DateTime now) {
  final local = when.toLocal();
  final ago = now.difference(local);

  if (ago.inMinutes < 1) return 'Just now';
  if (ago.inHours < 1) return '${ago.inMinutes} min ago';
  if (ago.inHours < 24 && local.day == now.day) {
    return '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
  }

  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  final date = '${local.day} ${months[local.month - 1]}';

  return local.year == now.year ? date : '$date ${local.year}';
}

/// Brings a live arrival in with a spring: it grows into its place, scales up with a little
/// overshoot and fades in. Shown at once when motion is reduced.
class SpringArrival extends StatefulWidget {
  const SpringArrival({
    super.key,
    required this.child,
    this.play = true,
    this.onPlay,
  });

  final Widget child;

  /// False shows the child settled: for a card rebuilt after its arrival already played, for
  /// example when it scrolls back into view.
  final bool play;

  /// Called when the spring starts, so the caller can remember not to play it again.
  final VoidCallback? onPlay;

  @override
  State<SpringArrival> createState() => _SpringArrivalState();
}

class _SpringArrivalState extends State<SpringArrival>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController.unbounded(
    vsync: this,
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();

    // A spring settles near 1, not exactly on it: start it once only
    if (_started) return;
    _started = true;

    if (!widget.play || SystemMotion.reduced(context)) {
      _controller.value = 1;
    } else {
      _controller.animateWith(scaledSpring(PasselMotion.defaultSpatial));
      widget.onPlay?.call();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, child) {
        final v = _controller.value;
        return ClipRect(
          child: Align(
            alignment: Alignment.topCenter,
            heightFactor: v.clamp(0.0, 1.0),
            child: Opacity(
              opacity: v.clamp(0.0, 1.0),
              child: Transform.scale(scale: 0.85 + 0.15 * v, child: child),
            ),
          ),
        );
      },
    );
  }
}
