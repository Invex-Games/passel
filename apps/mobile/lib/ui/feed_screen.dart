import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../feed/feed_state.dart';
import '../files/file_downloads.dart';
import '../files/file_sends.dart';
import '../files/phone_files.dart';
import '../providers.dart';
import '../share/share_intents.dart';
import 'account_screen.dart';
import 'devices_screen.dart';
import 'file_sends_list.dart';
import 'notification_prompt.dart';
import 'item_card.dart';
import 'send_sheet.dart';

const _title = 'Passel';

TextStyle? _titleStyle(BuildContext context) =>
    Theme.of(context).textTheme.displaySmall;

/// How far the title grows with the phone's text size: Material's app bars stop at 1.34 times.
TextScaler _titleScaler(BuildContext context) =>
    MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.34);

/// The feed: newest first, live, with older pages fetched as the user scrolls.
class FeedScreen extends ConsumerStatefulWidget {
  const FeedScreen({super.key});

  @override
  ConsumerState<FeedScreen> createState() => _FeedScreenState();
}

class _FeedScreenState extends ConsumerState<FeedScreen> {
  final _scroll = ScrollController();

  // The ids already shown, and the live arrivals among them, which spring in on top
  final _seen = <String>{};
  final _arrived = <String>{};

  // The arrivals whose spring has started, which a rebuilt card shows settled
  final _played = <String>{};

  int _openSheets = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_maybeLoadOlder);
    // A share that waited, for example through signing in, opens the sheet once the feed is up
    WidgetsBinding.instance.addPostFrameCallback((_) => _takeShare());
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _takeShare() {
    if (!mounted) return;
    final share = ref.read(shareInboxProvider.notifier).take();
    if (share != null) _shared(share);
  }

  // What another app shared opens the sheet with it, for the user to send. The newest share wins:
  // a sheet already open closes first, as if dismissed
  void _shared(Share share) {
    if (!mounted) return;

    if (_openSheets > 0) {
      Navigator.of(context).popUntil((route) => route.isFirst);
    }

    if (share.isFiles && share.files.isEmpty) {
      _say("Passel can't read what was shared. Try the Files app.");
      return;
    }

    _openSendSheet(
      initialText: share.text,
      initialSubject: share.subject,
      files: share.files,
      unreadable: share.unreadable,
    );
  }

  void _say(String message) =>
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));

  // Files go on their own once the sheet has closed: this says when the last of them has gone
  void _filesMoved(FileSendsState? before, FileSendsState now) {
    if ((before?.isBusy ?? false) && !now.isBusy && now.sent > 0) {
      _say(now.sent == 1 ? 'Sent' : '${now.sent} files sent');
    }
  }

  // A received file's own card says why it wasn't saved or opened, unless its item was deleted: the
  // card went with it
  void _downloadsMoved(
    Map<String, DownloadStatus>? before,
    Map<String, DownloadStatus> now,
  ) {
    final deleted = ref.read(feedProvider).deletedIds;
    for (final MapEntry(key: id, value: status) in now.entries) {
      if (status case DownloadFailed(:final message)
          when deleted.contains(id) && !identical(before?[id], status)) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(message),
            // Nothing else on the screen says it
            duration: const Duration(seconds: 10),
            showCloseIcon: true,
          ),
        );
      }
    }
  }

  void _maybeLoadOlder() {
    if (_scroll.hasClients && _scroll.position.extentAfter < 800) {
      ref.read(feedProvider.notifier).loadOlder();
    }
  }

  Future<void> _openSendSheet({
    String initialText = '',
    String? initialSubject,
    List<LocalFile> files = const [],
    int unreadable = 0,
  }) async {
    _openSheets++;
    final sent = await showSendSheet(
      context,
      initialText: initialText,
      initialSubject: initialSubject,
      files: files,
      unreadable: unreadable,
    );
    _openSheets--;

    if (sent && mounted) _say('Sent');
  }

  void _openAccount() {
    if (!mounted) return;
    Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => const AccountScreen()));
  }

  void _openDevices() {
    if (!mounted) return;
    Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => const DevicesScreen()));
  }

  @override
  Widget build(BuildContext context) {
    final feed = ref.watch(feedProvider);
    final theme = Theme.of(context);
    final auth = ref.read(authProvider.notifier);
    final showPrompt = ref.watch(pushProvider.select((p) => p.showPrompt));

    ref.listen(shareInboxProvider, (_, next) {
      if (next != null) _takeShare();
    });
    ref.listen(fileSendsProvider, _filesMoved);
    ref.listen(fileDownloadsProvider, _downloadsMoved);

    // A page that doesn't fill the screen can't be scrolled to fetch the next one
    if (feed.firstPageLoaded &&
        feed.hasOlder &&
        !feed.loadingOlder &&
        feed.olderError == null) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => mounted ? _maybeLoadOlder() : null,
      );
    }

    if (feed.firstPageLoaded) {
      // New ids above the first one already shown arrived live; older pages add theirs below.
      // A list with nothing already shown (a resync after the data changed) just appears.
      if (feed.items.any((i) => _seen.contains(i.id))) {
        for (final item in feed.items) {
          if (_seen.contains(item.id)) break;
          _arrived.add(item.id);
        }
      }
      _seen.addAll(feed.items.map((i) => i.id));
    }

    final indexes = {
      for (final (index, item) in feed.items.indexed) item.id: index,
    };

    return Scaffold(
      body: CustomScrollView(
        controller: _scroll,
        slivers: [
          SliverAppBar.large(
            title: Text(
              _title,
              style: _titleStyle(context),
              textScaler: _titleScaler(context),
            ),
            actions: [
              // The menu takes the width it needs first
              Flexible(child: _BesideTitle(child: _StreamBadge(feed.stream))),
              PopupMenuButton<void>(
                tooltip: 'More',
                icon: const Icon(Icons.more_vert_rounded),
                itemBuilder: (context) => [
                  PopupMenuItem(
                    onTap: _openDevices,
                    child: const Text('Devices'),
                  ),
                  if (auth.canSignOut) ...[
                    PopupMenuItem(
                      onTap: _openAccount,
                      child: const Text('Account'),
                    ),
                    PopupMenuItem(
                      onTap: auth.signOut,
                      child: const Text('Sign out'),
                    ),
                  ],
                ],
              ),
            ],
          ),
          if (showPrompt) const SliverToBoxAdapter(child: NotificationPrompt()),
          const FileSendsList(),
          if (feed.stream == StreamStatus.signedOut)
            SliverToBoxAdapter(
              child: _Banner(
                text: 'Signed out: Passel did not accept this device.',
                action: 'Try again',
                onPressed: ref.read(feedProvider.notifier).reconnect,
              ),
            ),
          if (!feed.firstPageLoaded)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: Center(child: CircularProgressIndicator()),
            )
          else if (feed.items.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: _EmptyFeed(theme: theme),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: SliverList.builder(
                itemCount: feed.items.length,
                // Live changes move items; this lets each card keep its state as its index changes
                findChildIndexCallback: (key) =>
                    key is ValueKey<String> ? indexes[key.value] : null,
                itemBuilder: (context, index) {
                  final item = feed.items[index];
                  final card = Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: ItemCard(item: item),
                  );

                  return KeyedSubtree(
                    key: ValueKey(item.id),
                    child: _arrived.contains(item.id)
                        ? SpringArrival(
                            play: !_played.contains(item.id),
                            onPlay: () => _played.add(item.id),
                            child: card,
                          )
                        : card,
                  );
                },
              ),
            ),
          SliverToBoxAdapter(child: _Footer(feed: feed)),
          const SliverToBoxAdapter(child: SizedBox(height: 112)),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _openSendSheet,
        icon: const Icon(Icons.edit_rounded),
        label: const Text('Send'),
      ),
    );
  }
}

/// Shrinks its child when the title and the menu leave too little room for it, on a narrow phone or
/// with large text. In its full size it would cut the title off.
class _BesideTitle extends StatelessWidget {
  const _BesideTitle({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final bar = context
        .dependOnInheritedWidgetOfExactType<FlexibleSpaceBarSettings>();
    // The title has a line of its own, below this one, until the page is scrolled
    final isBesideTitle = bar?.isScrolledUnder ?? true;
    final taken = isBesideTitle ? _titleRoom(context) : 0.0;

    return LayoutBuilder(
      builder: (context, constraints) => ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: max(0, constraints.maxWidth - taken),
        ),
        child: FittedBox(fit: BoxFit.scaleDown, child: child),
      ),
    );
  }

  /// The width of the title and of the app bar's space on both sides of it.
  double _titleRoom(BuildContext context) {
    final painter = TextPainter(
      text: TextSpan(text: _title, style: _titleStyle(context)),
      textDirection: Directionality.of(context),
      textScaler: _titleScaler(context),
      maxLines: 1,
    )..layout();
    final width = painter.width.ceilToDouble();
    painter.dispose();

    return width + 2 * NavigationToolbar.kMiddleSpacing;
  }
}

class _StreamBadge extends StatelessWidget {
  const _StreamBadge(this.status);

  final StreamStatus status;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    final (String label, Color background, Color foreground) = switch (status) {
      StreamStatus.live => (
        'Live',
        scheme.primaryContainer,
        scheme.onPrimaryContainer,
      ),
      StreamStatus.connecting => (
        'Connecting',
        scheme.surfaceContainerHighest,
        scheme.onSurfaceVariant,
      ),
      StreamStatus.reconnecting => (
        'Reconnecting',
        scheme.surfaceContainerHighest,
        scheme.onSurfaceVariant,
      ),
      StreamStatus.signedOut => (
        'Signed out',
        scheme.errorContainer,
        scheme.onErrorContainer,
      ),
    };

    return Semantics(
      label: 'Connection: $label',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: ShapeDecoration(
          color: background,
          shape: const StadiumBorder(),
        ),
        child: Text(
          label,
          style: Theme.of(context).textTheme.labelLarge
              ?.copyWith(color: foreground),
        ),
      ),
    );
  }
}

class _EmptyFeed extends StatelessWidget {
  const _EmptyFeed({required this.theme});

  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.inbox_rounded, size: 72, color: theme.colorScheme.primary),
          const SizedBox(height: 16),
          Text(
            'Nothing here yet',
            style: theme.textTheme.headlineMedium,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 8),
          Text(
            'Send a note, a link or a file, and it appears on your other '
            'devices.',
            style: theme.textTheme.bodyLarge?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}

class _Footer extends ConsumerWidget {
  const _Footer({required this.feed});

  final FeedState feed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (feed.loadingOlder) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator()),
      );
    }

    if (feed.olderError case final error?) {
      return _Banner(
        text: 'Older items did not load: $error',
        action: 'Retry',
        onPressed: ref.read(feedProvider.notifier).loadOlder,
      );
    }

    return const SizedBox.shrink();
  }
}

class _Banner extends StatelessWidget {
  const _Banner({
    required this.text,
    required this.action,
    required this.onPressed,
  });

  final String text;
  final String action;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Card(
        color: scheme.errorContainer,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 8, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  text,
                  style: Theme.of(context).textTheme.bodyLarge
                      ?.copyWith(color: scheme.onErrorContainer),
                ),
              ),
              TextButton(
                onPressed: onPressed,
                style: TextButton.styleFrom(
                  foregroundColor: scheme.onErrorContainer,
                ),
                child: Text(action),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
