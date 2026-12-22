import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../api/items.dart';
import '../feed/item_deletions.dart';
import '../providers.dart';
import 'card_problem.dart';

/// Deletes an item, from its card: asks first, and turns while the API is asked.
class DeleteButton extends ConsumerWidget {
  const DeleteButton({super.key, required this.item, required this.foreground});

  final Item item;
  final Color foreground;

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    // The card may be scrolled away, or gone, by the time it is deleted
    final messenger = ScaffoldMessenger.of(context);
    final deletions = ref.read(itemDeletionsProvider.notifier);

    if (!await showDeleteItemDialog(context, item)) return;
    await _deleteAndSay(deletions, item, messenger);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isDeleting = ref.watch(
      itemDeletionsProvider.select((d) => d[item.id] is Deleting),
    );

    // Its own words are what a screen reader says: the tooltip is for a mouse, a keyboard or a long
    // press
    return Tooltip(
      message: isDeleting ? 'Deleting' : 'Delete',
      excludeFromSemantics: true,
      child: IconButton(
        onPressed: isDeleting ? null : () => _delete(context, ref),
        color: foreground,
        icon: isDeleting
            ? SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: foreground,
                  semanticsLabel: 'Deleting ${describeItem(item)}',
                ),
              )
            : Icon(
                Icons.delete_outline_rounded,
                semanticLabel: 'Delete ${describeItem(item)}',
              ),
      ),
    );
  }
}

/// Why an item wasn't deleted, in its card, with a way to try again. It doesn't ask again: the user
/// has said so already.
class DeletionProblem extends ConsumerWidget {
  const DeletionProblem({super.key, required this.item, required this.message});

  final Item item;
  final String message;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return CardProblem(
      message,
      action: TextButton(
        onPressed: () => _deleteAndSay(
          ref.read(itemDeletionsProvider.notifier),
          item,
          ScaffoldMessenger.of(context),
        ),
        style: TextButton.styleFrom(
          foregroundColor: Theme.of(context).colorScheme.onErrorContainer,
        ),
        child: Text(
          'Try again',
          semanticsLabel: 'Try deleting ${describeItem(item)} again',
        ),
      ),
    );
  }
}

/// Deletes [item], and says so once it is gone: its card leaves without a word.
Future<void> _deleteAndSay(
  ItemDeletions deletions,
  Item item,
  ScaffoldMessengerState messenger,
) async {
  if (!await deletions.delete(item.id) || !messenger.mounted) return;
  messenger.showSnackBar(
    SnackBar(
      content: Text(switch (item) {
        NoteItem() => 'Note deleted',
        LinkItem() => 'Link deleted',
        FileItem() => 'File deleted',
      }),
    ),
  );
}

/// Asks the user to confirm deleting [item]: true only for the Delete button, never for a dismissal.
Future<bool> showDeleteItemDialog(BuildContext context, Item item) async {
  final scheme = Theme.of(context).colorScheme;
  final kind = switch (item) {
    NoteItem() => 'note',
    LinkItem() => 'link',
    FileItem() => 'file',
  };

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      icon: Icon(Icons.delete_rounded, color: scheme.error, size: 40),
      title: Text('Delete this $kind?'),
      content: const Text(
        "It goes from all your devices, and can't be brought back.",
      ),
      // Large text may not fit a small screen
      scrollable: true,
      actions: [
        TextButton(
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          style: FilledButton.styleFrom(
            backgroundColor: scheme.error,
            foregroundColor: scheme.onError,
            minimumSize: const Size(64, 48),
          ),
          child: const Text('Delete'),
        ),
      ],
    ),
  );

  return confirmed ?? false;
}

/// What a screen reader calls [item], to tell its buttons from the other cards': a file's name, or
/// how the note or the link starts.
String describeItem(Item item) => switch (item) {
  NoteItem(:final text) => 'note ${_start(text)}',
  LinkItem(:final title, :final url) => 'link ${_start(title ?? url)}',
  FileItem(:final name) => name,
};

// At most 40 characters of the start of [text], on one line
String _start(String text) {
  // A note may be a megabyte: only its start is looked at
  final start = text.substring(0, text.length < 400 ? text.length : 400);
  final line = start.trim().replaceAll(RegExp(r'\s+'), ' ').characters;
  return line.length > 40
      ? '${line.take(40).toString().trimRight()}…'
      : '$line';
}
