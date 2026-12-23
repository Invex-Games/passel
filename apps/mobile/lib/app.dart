import 'dart:async';

import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'auth/auth_state.dart';
import 'files/phone_files.dart';
import 'providers.dart';
import 'push/shown_items.dart';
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
  StreamSubscription<String>? _shownItems;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () {
        ref.read(pushProvider.notifier).resumed();
        _clearItemNotifications();
        _refreshFeed();
      },
      onShow: () => _shown(true),
      onHide: () => _shown(false),
    );

    // A notification names something new in the feed: a tap goes back to it from any route over it
    _notificationTaps = ref.read(localNotificationsProvider).opened.listen((_) {
      if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
    });

    // Heard from before the first clearing, so that none falls between the two. While the app isn't in
    // front they stay, and its return clears them
    final notifications = ref.read(itemNotificationsProvider);
    if (notifications != null) {
      _shownItems = shownItems().listen((itemId) {
        if (WidgetsBinding.instance.lifecycleState ==
            AppLifecycleState.resumed) {
          unawaited(notifications.shownWhileOpen(itemId));
          _refreshFeed();
        }
      });
    }

    // The start is an opening too, and the app may be in front already, with no onResume to come
    _clearItemNotifications();
  }

  /// The user has opened the app, whichever way and signed in or not: the feed shows what the new
  /// items' notifications were for. Nothing waits for it, and it never throws.
  void _clearItemNotifications() =>
      unawaited(ref.read(itemNotificationsProvider)?.appOpened());

  /// The feed now has to show what a notification told of, as for a push in the foreground: a stream
  /// that is waiting to reconnect, perhaps for a minute, opens at once.
  void _refreshFeed() {
    if (ref.read(itemNotificationsProvider) == null) return;
    if (ref.read(sessionProvider) == null) return;
    ref.read(feedProvider.notifier).refresh();
  }

  void _shown(bool isShown) {
    ref.read(backgroundTransfersProvider.notifier).appShown(isShown);
    ref.read(fileDownloadsProvider.notifier).appShown(isShown);
    ref.read(thumbnailsProvider.notifier).appShown(isShown);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    unawaited(_notificationTaps.cancel());
    unawaited(_shownItems?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Held from the start, so a share that starts the app waits through signing in
    ref.watch(shareInboxProvider);

    // This installation's device and its pushes follow the session from the start
    ref.watch(pushProvider);

    // Files on their way go on once the user has left the app, whatever page is on the screen
    ref.watch(backgroundTransfersProvider);

    // The send sheet and any other route over the feed belong to its session: a sign-out, or a new
    // sign-in, closes them, so nothing is sent from a session that has ended
    ref.listen(sessionProvider, (previous, next) {
      if (previous != next) {
        Navigator.of(context).popUntil((route) => route.isFirst);
      }
    });

    final screen = switch (ref.watch(authProvider)) {
      AuthStarting() => const StartingScreen(),
      AuthSignedOut() || AuthSigningIn() => const SignInScreen(),
      AuthFull(:final detail) => PasselFullScreen(detail: detail),
      AuthAccountDeleted() => const AccountDeletedScreen(),
      AuthNotConfigured() => const NotConfiguredScreen(),
      AuthSignedIn() => const FeedScreen(),
    };

    // Back closes the app, and with it whatever is on its way: until that is done it only leaves
    // it, and the file goes on
    return PopScope(
      canPop: !ref.watch(transferringProvider),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) ref.read(phoneFilesProvider).moveToBack();
      },
      child: screen,
    );
  }
}
