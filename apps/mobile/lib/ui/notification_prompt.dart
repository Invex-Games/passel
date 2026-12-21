import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../providers.dart';

/// The feed's card asking to turn notifications on: shown once pushes reach this device but can't be
/// shown, until the user answers it. Asking here, when the user can see why, rather than at launch.
class NotificationPrompt extends ConsumerWidget {
  const NotificationPrompt({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final push = ref.read(pushProvider.notifier);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Card(
        color: scheme.tertiaryContainer,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 20, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.notifications_active_rounded,
                size: 36,
                color: scheme.onTertiaryContainer,
              ),
              const SizedBox(height: 12),
              Text(
                'Know when something arrives',
                style: theme.textTheme.titleLarge?.copyWith(
                  color: scheme.onTertiaryContainer,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Get a notification on this phone when you send something '
                'from another device.',
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: scheme.onTertiaryContainer,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: push.dismissPrompt,
                    style: TextButton.styleFrom(
                      foregroundColor: scheme.onTertiaryContainer,
                    ),
                    child: const Text('Not now'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: push.requestNotifications,
                    style: FilledButton.styleFrom(
                      backgroundColor: scheme.tertiary,
                      foregroundColor: scheme.onTertiary,
                    ),
                    child: const Text('Turn on'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
