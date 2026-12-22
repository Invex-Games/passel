import 'dart:async';

import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'auth/auth_state.dart';
import 'files/phone_files.dart';
import 'providers.dart';
import 'share/share_intents.dart';
import 'theme/passel_theme.dart';
import 'ui/feed_screen.dart';
import 'ui/sign_in_screen.dart';

/// Whether to take colours from the wallpaper where Android offers them, a build value:
/// `--dart-define=PASSEL_DYNAMIC_COLOR=false` shows the brand palette on any device.
const dynamicColor = bool.fromEnvironment(
  'PASSEL_DYNAMIC_COLOR',
  defaultValue: true,
);

/// The app: the wallpaper's colours on Android 12 and later, the brand palette otherwise.
class PasselApp extends StatelessWidget {
  const PasselApp({super.key, this.useDynamicColor = dynamicColor});

  /// False shows the brand palette even where dynamic colour is available.
  final bool useDynamicColor;

  @override
  Widget build(BuildContext context) {
    return DynamicColorBuilder(
      builder: (ColorScheme? dynamicLight, ColorScheme? dynamicDark) {
        final light =
            (useDynamicColor ? dynamicLight : null) ??
            brandColorScheme(Brightness.light);
        final dark =
            (useDynamicColor ? dynamicDark : null) ??
            brandColorScheme(Brightness.dark);

        return MaterialApp(
          title: 'Passel',
          debugShowCheckedModeBanner: false,
          theme: passelTheme(light),
          darkTheme: passelTheme(dark),
          home: const _Home(),
        );
      },
    );
  }
}

/// The screen for where signing in stands: the feed once signed in, otherwise the sign-in page or
/// one of its outcomes.
class _Home extends ConsumerStatefulWidget {
  const _Home();

  @override
  ConsumerState<_Home> createState() => _HomeState();
}

class _HomeState extends ConsumerState<_Home> {
  late final AppLifecycleListener _lifecycle;
  late final StreamSubscription<void> _notificationTaps;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () => ref.read(pushProvider.notifier).resumed(),
      onShow: () => _shown(true),
      onHide: () => _shown(false),
    );

    // A notification names something new in the feed: a tap goes back to it from any route over it
    _notificationTaps = ref.read(localNotificationsProvider).opened.listen((_) {
      if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
    });
  }

  // Android cuts the app off from the network soon after it leaves the screen, which is then why a
  // file on its way stopped. No card is on the screen then either
  void _shown(bool isShown) {
    ref.read(fileSendsProvider.notifier).appShown(isShown);
    ref.read(fileDownloadsProvider.notifier).appShown(isShown);
    ref.read(thumbnailsProvider.notifier).appShown(isShown);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    unawaited(_notificationTaps.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Held from the start, so a share that starts the app waits through signing in
    ref.watch(shareInboxProvider);

    // This installation's device and its pushes follow the session from the start
    ref.watch(pushProvider);

    // The send sheet and any other route over the feed belong to its session: a sign-out, or a new
    // sign-in, closes them, so nothing is sent from a session that has ended
    ref.listen(sessionProvider, (previous, next) {
      if (previous != next) {
        Navigator.of(context).popUntil((route) => route.isFirst);
      }
    });

    // The screen turning itself off would stop a file on its way
    ref.listen(
      transferringProvider,
      (_, transferring) =>
          ref.read(phoneFilesProvider).keepScreenOn(transferring),
    );

    final screen = switch (ref.watch(authProvider)) {
      AuthStarting() => const StartingScreen(),
      AuthSignedOut() || AuthSigningIn() => const SignInScreen(),
      AuthFull(:final detail) => PasselFullScreen(detail: detail),
      AuthAccountDeleted() => const AccountDeletedScreen(),
      AuthNotConfigured() => const NotConfiguredScreen(),
      AuthSignedIn() => const FeedScreen(),
    };

    // Back closes the app, and with it whatever is on its way: until that is done it only leaves
    // it, so that a file nearly there can finish, and one that can't says so when the user returns
    return PopScope(
      canPop: !ref.watch(transferringProvider),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) ref.read(phoneFilesProvider).moveToBack();
      },
      child: screen,
    );
  }
}
