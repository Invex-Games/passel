import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../files/file_sends.dart';
import '../providers.dart';
import 'file_looks.dart';
import 'item_card.dart';

/// The files on their way, above the feed: the one going now with how far it is, how many wait
/// behind it, and each one that failed, with why and a way to try again.
class FileSendsList extends ConsumerStatefulWidget {
  const FileSendsList({super.key});

  @override
  ConsumerState<FileSendsList> createState() => _FileSendsListState();
}

class _FileSendsListState extends ConsumerState<FileSendsList> {
  // The cards whose spring has started, which a card scrolled back into view shows settled
  final _played = <Object>{};

  @override
  Widget build(BuildContext context) {
    final sends = ref.watch(fileSendsProvider);

    final failed = sends.files.where((f) => f.status is SendFailed).toList();
    final again = failed.where((f) => f.goesWithAll).length;
    final waiting = sends.files.where((f) => f.status is SendWaiting).length;

    final cards = <(Object, Widget)>[
      for (final send in sends.files)
        if (send.status is SendUploading || send.status is SendFinishing)
          (send.id, _GoingCard(send)),
      if (waiting > 0) ('waiting', _WaitingCard(waiting)),
      if (again > 1) ('failed', _RetryAll(again)),
      for (final send in failed) ('failed-${send.id}', _FailedCard(send)),
    ];

    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      sliver: SliverList.builder(
        itemCount: cards.length,
        itemBuilder: (context, index) {
          final (id, card) = cards[index];
          return SpringArrival(
            key: ValueKey(id),
            play: !_played.contains(id),
            onPlay: () => _played.add(id),
            child: Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: card,
            ),
          );
        },
      ),
    );
  }
}

/// The file going now.
class _GoingCard extends ConsumerWidget {
  const _GoingCard(this.send);

  final FileSend send;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final file = send.file;

    final (
      double? progress,
      String amount,
      bool canCancel,
    ) = switch (send.status) {
      SendUploading(:final sent, total: final total?) && final status => (
        status.progress,
        '${formatSize(sent)} of ${formatSize(total)}',
        true,
      ),
      SendUploading(:final sent) => (null, '${formatSize(sent)} sent', true),
      _ => (null, 'Finishing', false),
    };

    return Card(
      color: scheme.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            FileSummary(
              name: file.name,
              mediaType: file.mediaType,
              size: file.size,
              background: scheme.onPrimaryContainer.withValues(alpha: 0.12),
              foreground: scheme.onPrimaryContainer,
            ),
            const SizedBox(height: 16),
            TransferProgress(
              label: 'Sending ${file.name}',
              progress: progress,
              amount: amount,
              foreground: scheme.onPrimaryContainer,
              cancelLabel: 'Cancel sending ${file.name}',
              onCancel: canCancel
                  ? () => ref.read(fileSendsProvider.notifier).remove(send.id)
                  : null,
            ),
            const SizedBox(height: 4),
            Text(
              ref.watch(backgroundTransfersProvider)
                  ? 'Keep Passel open until it has gone.'
                  : 'It carries on if you leave Passel, but not if you close it.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onPrimaryContainer,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// How many files wait for their turn.
class _WaitingCard extends ConsumerWidget {
  const _WaitingCard(this.count);

  final int count;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final text = count == 1 ? '1 more file waits' : '$count more files wait';

    return Card(
      color: scheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 8, 8),
        child: Row(
          children: [
            Expanded(
              child: Text(
                text,
                style: Theme.of(context).textTheme.titleMedium
                    ?.copyWith(color: scheme.onSecondaryContainer),
              ),
            ),
            TextButton(
              onPressed: ref.read(fileSendsProvider.notifier).removeWaiting,
              style: TextButton.styleFrom(
                foregroundColor: scheme.onSecondaryContainer,
              ),
              child: const Text(
                'Cancel',
                semanticsLabel: 'Cancel the files that wait',
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Tries every failed file again at once, but for those only the user can decide about.
class _RetryAll extends ConsumerWidget {
  const _RetryAll(this.count);

  final int count;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 8,
      children: [
        Text(
          '$count files need another try',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        FilledButton(
          onPressed: ref.read(fileSendsProvider.notifier).retryAll,
          child: const Text('Try all again'),
        ),
      ],
    );
  }
}

/// A file that wasn't sent, or may not have been.
class _FailedCard extends ConsumerWidget {
  const _FailedCard(this.send);

  final FileSend send;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final sends = ref.read(fileSendsProvider.notifier);
    final file = send.file;
    final SendFailed(:message, :retry) = send.status as SendFailed;

    return Card(
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            FileSummary(
              name: file.name,
              mediaType: file.mediaType,
              size: file.size,
              background: scheme.onErrorContainer.withValues(alpha: 0.12),
              foreground: scheme.onErrorContainer,
            ),
            const SizedBox(height: 16),
            Semantics(
              liveRegion: true,
              child: Text(
                message,
                style: Theme.of(context).textTheme.bodyLarge
                    ?.copyWith(color: scheme.onErrorContainer),
              ),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  TextButton(
                    onPressed: () => sends.remove(send.id),
                    style: TextButton.styleFrom(
                      foregroundColor: scheme.onErrorContainer,
                    ),
                    child: Text(
                      'Remove',
                      semanticsLabel: 'Remove ${file.name}',
                    ),
                  ),
                  if (retry != SendRetry.none)
                    FilledButton(
                      onPressed: () => sends.retry(send.id),
                      style: FilledButton.styleFrom(
                        backgroundColor: scheme.onErrorContainer,
                        foregroundColor: scheme.errorContainer,
                      ),
                      child: switch (retry) {
                        SendRetry.sendAgain => Text(
                          'Try again',
                          semanticsLabel: 'Try sending ${file.name} again',
                        ),
                        _ => Text(
                          'Start again',
                          semanticsLabel: 'Start sending ${file.name} again',
                        ),
                      },
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
