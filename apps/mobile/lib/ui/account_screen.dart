import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../account/account_deletion.dart';
import '../auth/auth_state.dart';
import '../providers.dart';

/// The account page, from the feed's menu: who is signed in, where to export, and deleting the
/// account behind a confirmation. Signing out, or the deletion, closes it with the session.
class AccountScreen extends ConsumerStatefulWidget {
  const AccountScreen({super.key});

  @override
  ConsumerState<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends ConsumerState<AccountScreen> {
  bool _deleting = false;
  String? _error;

  Future<void> _delete() async {
    if (_deleting) return;

    final confirmed = await showDeleteAccountDialog(context);
    if (!confirmed || !mounted) return;

    setState(() {
      _deleting = true;
      _error = null;
    });

    final error = await ref.read(accountDeletionProvider).delete();

    // Once the account is gone, the session's end has already closed this page
    if (!mounted) return;
    setState(() {
      _deleting = false;
      _error = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final auth = ref.watch(authProvider);
    final user = auth is AuthSignedIn ? auth.user : null;
    final name = user?.name;

    return Scaffold(
      body: CustomScrollView(
        slivers: [
          SliverAppBar.large(
            title: Text('Account', style: theme.textTheme.displaySmall),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
            sliver: SliverList.list(
              children: [
                _Section(
                  color: scheme.primaryContainer,
                  foreground: scheme.onPrimaryContainer,
                  icon: Icons.account_circle_rounded,
                  title: name == null || name.isEmpty ? 'Signed in' : name,
                  body: 'Signed in to Passel with Google on this device.',
                ),
                const SizedBox(height: 12),
                _Section(
                  color: scheme.surfaceContainerHigh,
                  foreground: scheme.onSurface,
                  icon: Icons.download_rounded,
                  title: 'Export',
                  body:
                      'To save a copy of everything you have sent, export it '
                      'from Passel on the web, at passel.link.',
                ),
                const SizedBox(height: 12),
                _Section(
                  color: scheme.errorContainer,
                  foreground: scheme.onErrorContainer,
                  icon: Icons.delete_forever_rounded,
                  title: 'Delete account',
                  body:
                      'Deletes your account and everything you have sent, on '
                      'every device, at once. It cannot be undone.',
                  children: [
                    if (_error case final error?) ...[
                      const SizedBox(height: 16),
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          error,
                          style: theme.textTheme.bodyLarge?.copyWith(
                            color: scheme.onErrorContainer,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 24),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: _deleting ? null : _delete,
                        style: FilledButton.styleFrom(
                          backgroundColor: scheme.error,
                          foregroundColor: scheme.onError,
                        ),
                        icon: _deleting
                            ? SizedBox.square(
                                dimension: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.5,
                                  color: scheme.onErrorContainer,
                                ),
                              )
                            : const Icon(Icons.delete_forever_rounded),
                        label: Text(
                          _deleting ? 'Deleting' : 'Delete my account',
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Asks the user to confirm the deletion: true only for the delete button, never for a dismissal.
Future<bool> showDeleteAccountDialog(BuildContext context) async {
  final scheme = Theme.of(context).colorScheme;

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      icon: Icon(Icons.warning_rounded, color: scheme.error, size: 40),
      title: const Text('Delete your account?'),
      content: const Text(
        'Your account, everything you have sent, and the sign-in on each of '
        'your devices are deleted at once. This cannot be undone. Backups keep '
        'a copy for up to 90 days.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Keep my account'),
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

class _Section extends StatelessWidget {
  const _Section({
    required this.color,
    required this.foreground,
    required this.icon,
    required this.title,
    required this.body,
    this.children = const [],
  });

  final Color color;
  final Color foreground;
  final IconData icon;
  final String title;
  final String body;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Card(
      color: color,
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 40, color: foreground),
            const SizedBox(height: 16),
            Text(
              title,
              style: theme.textTheme.headlineMedium?.copyWith(
                color: foreground,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              body,
              style: theme.textTheme.bodyLarge?.copyWith(color: foreground),
            ),
            ...children,
          ],
        ),
      ),
    );
  }
}
