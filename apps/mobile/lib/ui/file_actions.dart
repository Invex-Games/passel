import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../api/items.dart';
import '../files/file_downloads.dart';
import '../providers.dart';
import '../theme/passel_tokens.g.dart';
import 'file_looks.dart';

/// Saves or opens a received file, from its card: the two buttons, or how far fetching it is, and
/// what went wrong the last time.
class FileActions extends ConsumerWidget {
  const FileActions({super.key, required this.item});

  final FileItem item;

  Future<void> _save(BuildContext context, WidgetRef ref) async {
    // The card may be scrolled away by the time it is saved
    final messenger = ScaffoldMessenger.of(context);
    if (await ref.read(fileDownloadsProvider.notifier).save(item)) {
      messenger.showSnackBar(const SnackBar(content: Text('Saved')));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final downloads = ref.read(fileDownloadsProvider.notifier);
    final status = ref.watch(
      fileDownloadsProvider.select((downloads) => downloads[item.id]),
    );

    if (status case Downloading(:final purpose, :final received)) {
      final doing = switch (purpose) {
        DownloadPurpose.save => 'Saving',
        DownloadPurpose.open => 'Opening',
      };
      return TransferProgress(
        label: '$doing ${item.name}',
        progress: status.progress,
        amount: '${formatSize(received)} of ${formatSize(item.size)}',
        foreground: scheme.onPrimaryContainer,
        cancelLabel: 'Cancel ${doing.toLowerCase()} ${item.name}',
        onCancel: () => downloads.cancel(item.id),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              onPressed: () => _save(context, ref),
              icon: const Icon(Icons.download_rounded),
              label: Text('Save', semanticsLabel: 'Save ${item.name}'),
            ),
            FilledButton.icon(
              onPressed: () => downloads.open(item),
              style: FilledButton.styleFrom(
                backgroundColor: scheme.onPrimaryContainer.withValues(
                  alpha: 0.12,
                ),
                foregroundColor: scheme.onPrimaryContainer,
              ),
              icon: const Icon(Icons.open_in_new_rounded),
              label: Text('Open', semanticsLabel: 'Open ${item.name}'),
            ),
          ],
        ),
        if (status case DownloadFailed(:final message)) ...[
          const SizedBox(height: 12),
          Semantics(
            liveRegion: true,
            container: true,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
              decoration: BoxDecoration(
                color: scheme.errorContainer,
                borderRadius: BorderRadius.circular(PasselShape.largeIncreased),
              ),
              child: Text(
                message,
                style: Theme.of(context).textTheme.bodyLarge
                    ?.copyWith(color: scheme.onErrorContainer),
              ),
            ),
          ),
        ],
      ],
    );
  }
}
