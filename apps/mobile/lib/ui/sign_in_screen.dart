import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../auth/auth_state.dart';
import '../providers.dart';
import '../share/share_intents.dart';

/// The sign-in page: a large tonal surface, the name in display type, and one pill button.
class SignInScreen extends ConsumerWidget {
  const SignInScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auth = ref.watch(authProvider);
    final waiting = ref.watch(shareInboxProvider) != null;
    final signingIn = auth is AuthSigningIn;
    final message = auth is AuthSignedOut ? auth.message : null;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return _Page(
      color: scheme.primaryContainer,
      foreground: scheme.onPrimaryContainer,
      icon: Icons.inventory_2_rounded,
      title: 'Passel',
      body: waiting
          ? 'Sign in to send what you shared.'
          : 'Send links and notes between your own devices.',
      message: message,
      action: FilledButton.icon(
        onPressed: signingIn
            ? null
            : () => ref.read(authProvider.notifier).signIn(),
        icon: signingIn
            ? SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: scheme.onPrimary,
                ),
              )
            : const Icon(Icons.login_rounded),
        label: Text(signingIn ? 'Signing in' : 'Sign in with Google'),
      ),
    );
  }
}

/// The signup cap refused a new account. There is no waitlist and nothing about the person is kept,
/// so the page only says so, and lets them try another Google account.
class PasselFullScreen extends ConsumerWidget {
  const PasselFullScreen({super.key, required this.detail});

  final String detail;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;

    return _Page(
      color: scheme.tertiaryContainer,
      foreground: scheme.onTertiaryContainer,
      icon: Icons.group_rounded,
      title: 'Passel is full',
      body: detail,
      action: FilledButton.tonal(
        onPressed: ref.read(authProvider.notifier).dismissFull,
        child: const Text('Use another account'),
      ),
    );
  }
}

/// The account is deleted and this device signed out. The sign-in page comes next, when the user
/// goes on: signing in again would create a new, empty account.
class AccountDeletedScreen extends ConsumerWidget {
  const AccountDeletedScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;

    return _Page(
      color: scheme.secondaryContainer,
      foreground: scheme.onSecondaryContainer,
      icon: Icons.check_circle_rounded,
      title: 'Your account is deleted',
      body:
          'Your Passel account and everything you sent with it are gone, on '
          'every device. Backups keep a copy for up to 90 days.',
      action: FilledButton.tonal(
        onPressed: ref.read(authProvider.notifier).dismissDeleted,
        child: const Text('Done'),
      ),
    );
  }
}

/// A release build made without the Google client id: it can't sign in, and says so rather than
/// falling back to the development scheme.
class NotConfiguredScreen extends StatelessWidget {
  const NotConfiguredScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return _Page(
      color: scheme.errorContainer,
      foreground: scheme.onErrorContainer,
      icon: Icons.build_rounded,
      title: 'Not set up',
      body:
          'This build of Passel has no Google sign-in. It needs '
          'PASSEL_GOOGLE_SERVER_CLIENT_ID.',
    );
  }
}

/// While the stored session is read at start.
class StartingScreen extends StatelessWidget {
  const StartingScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return const Scaffold(body: Center(child: CircularProgressIndicator()));
  }
}

class _Page extends StatelessWidget {
  const _Page({
    required this.color,
    required this.foreground,
    required this.icon,
    required this.title,
    required this.body,
    this.message,
    this.action,
  });

  final Color color;
  final Color foreground;
  final IconData icon;
  final String title;
  final String body;
  final String? message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Scaffold(
      backgroundColor: color,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) => SingleChildScrollView(
            padding: const EdgeInsets.all(32),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: constraints.maxHeight - 64,
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.end,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(icon, size: 96, color: foreground),
                  const SizedBox(height: 24),
                  Text(
                    title,
                    style: theme.textTheme.displayLarge?.copyWith(
                      color: foreground,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    body,
                    style: theme.textTheme.headlineSmall?.copyWith(
                      color: foreground,
                    ),
                  ),
                  if (message != null) ...[
                    const SizedBox(height: 24),
                    Card(
                      color: scheme.errorContainer,
                      margin: EdgeInsets.zero,
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Text(
                          message!,
                          style: theme.textTheme.bodyLarge?.copyWith(
                            color: scheme.onErrorContainer,
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (action != null) ...[
                    const SizedBox(height: 40),
                    SizedBox(width: double.infinity, child: action),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
