import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../api/api_exception.dart';
import '../api/devices.dart';
import '../providers.dart';

/// The device list, from the feed's menu: every device signed in to the account, this one marked,
/// with a way to sign any other out (docs/api/README.md, "Devices and push"), and whether this one
/// gets notifications.
class DevicesScreen extends ConsumerStatefulWidget {
  const DevicesScreen({super.key, this.now = DateTime.now});

  /// The clock "last seen" is told by; tests set it.
  final DateTime Function() now;

  @override
  ConsumerState<DevicesScreen> createState() => _DevicesScreenState();
}

class _DevicesScreenState extends ConsumerState<DevicesScreen> {
  List<Device>? _devices;
  String? _error;
  bool _loading = false;

  // The devices being signed out, whose buttons wait
  final _signingOut = <String>{};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final devices = await ref.read(passelApiProvider).listDevices();
      if (!mounted) return;
      setState(() => _devices = devices);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _error = 'The devices did not load: ${e.message}');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _signOut(Device device) async {
    if (_signingOut.contains(device.id)) return;

    final confirmed = await _confirmSignOut(context, device);
    if (!confirmed || !mounted) return;

    setState(() => _signingOut.add(device.id));

    try {
      await ref.read(passelApiProvider).signOutDevice(device.id);
      if (!mounted) return;
      setState(
        () => _devices = [
          for (final d in _devices ?? const <Device>[])
            if (d.id != device.id) d,
        ],
      );
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Signed out ${deviceTitle(device)}')),
      );
    } on ApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Not signed out: ${e.message}')));
    } finally {
      if (mounted) setState(() => _signingOut.remove(device.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final devices = _devices;

    return Scaffold(
      body: RefreshIndicator(
        onRefresh: _load,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverAppBar.large(
              title: Text('Devices', style: theme.textTheme.displaySmall),
            ),
            const SliverToBoxAdapter(child: _NotificationsSection()),
            if (_error case final error?)
              SliverToBoxAdapter(
                child: _ErrorCard(text: error, onRetry: _load),
              ),
            if (devices == null && _error == null)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(child: CircularProgressIndicator()),
              )
            else if (devices != null && devices.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: _NoDevices(theme: theme),
              )
            else if (devices != null)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
                sliver: SliverList.builder(
                  itemCount: devices.length,
                  itemBuilder: (context, index) {
                    final device = devices[index];
                    return Padding(
                      key: ValueKey(device.id),
                      padding: const EdgeInsets.only(bottom: 12),
                      child: _DeviceCard(
                        device: device,
                        lastSeen: describeLastSeen(
                          device.lastSeenAt,
                          widget.now(),
                        ),
                        signingOut: _signingOut.contains(device.id),
                        onSignOut: device.current
                            ? null
                            : () => _signOut(device),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// What the list calls [device]: its own name, or its kind until it has one.
String deviceTitle(Device device) => device.name ?? kindLabel(device.kind);

/// The client a device kind is.
String kindLabel(String? kind) => switch (kind) {
  'android' => 'Android app',
  'web' => 'Web app',
  'extension' => 'Chrome extension',
  _ => 'Unnamed device',
};

IconData _kindIcon(String? kind) => switch (kind) {
  'android' => Icons.phone_android_rounded,
  'web' => Icons.language_rounded,
  'extension' => Icons.extension_rounded,
  _ => Icons.devices_other_rounded,
};

const _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// When a device was last seen, in words, from [now]: "Active now" within the 15 minutes "last
/// seen" can lag real use by, then minutes, hours, "Yesterday", and a date.
String describeLastSeen(DateTime seen, DateTime now) {
  final local = seen.toLocal();
  final today = now.toLocal();
  final ago = today.difference(local);

  if (ago < const Duration(minutes: 15)) return 'Active now';
  if (ago < const Duration(hours: 1)) {
    return 'Seen ${ago.inMinutes} minutes ago';
  }
  if (ago < const Duration(hours: 24)) {
    final hours = ago.inHours;
    return 'Seen $hours ${hours == 1 ? 'hour' : 'hours'} ago';
  }

  final days = DateTime(
    today.year,
    today.month,
    today.day,
  ).difference(DateTime(local.year, local.month, local.day)).inDays;
  if (days <= 1) return 'Seen yesterday';

  final date = '${local.day} ${_months[local.month - 1]}';
  return local.year == today.year ? 'Seen $date' : 'Seen $date ${local.year}';
}

Future<bool> _confirmSignOut(BuildContext context, Device device) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      icon: const Icon(Icons.logout_rounded, size: 40),
      title: Text('Sign out ${deviceTitle(device)}?'),
      content: const Text(
        'It stops getting what you send at once, and needs to sign in again '
        'to use Passel. What you have sent stays.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          style: FilledButton.styleFrom(minimumSize: const Size(64, 48)),
          child: const Text('Sign out'),
        ),
      ],
    ),
  );

  return confirmed ?? false;
}

class _DeviceCard extends StatelessWidget {
  const _DeviceCard({
    required this.device,
    required this.lastSeen,
    required this.signingOut,
    required this.onSignOut,
  });

  final Device device;
  final String lastSeen;
  final bool signingOut;

  /// Null for this device, which signs out from the feed's menu.
  final VoidCallback? onSignOut;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final current = device.current;
    final background = current
        ? scheme.primaryContainer
        : scheme.surfaceContainerHigh;
    final foreground = current ? scheme.onPrimaryContainer : scheme.onSurface;

    return Card(
      color: background,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 12, 20),
        child: Row(
          children: [
            Icon(_kindIcon(device.kind), size: 36, color: foreground),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    deviceTitle(device),
                    style: theme.textTheme.titleLarge?.copyWith(
                      color: foreground,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    current ? 'This device' : lastSeen,
                    style: theme.textTheme.bodyLarge?.copyWith(
                      color: foreground,
                      fontWeight: current ? FontWeight.w600 : null,
                    ),
                  ),
                  // The kind under the name, unless the name already says it
                  if (device.name != null &&
                      device.kind != null &&
                      device.name != kindLabel(device.kind))
                    Text(
                      kindLabel(device.kind),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: foreground,
                      ),
                    ),
                ],
              ),
            ),
            if (onSignOut case final signOut?)
              signingOut
                  ? const Padding(
                      padding: EdgeInsets.all(12),
                      child: SizedBox.square(
                        dimension: 24,
                        child: CircularProgressIndicator(strokeWidth: 2.5),
                      ),
                    )
                  : TextButton(
                      onPressed: signOut,
                      child: const Text('Sign out'),
                    ),
          ],
        ),
      ),
    );
  }
}

/// Whether this phone gets notifications, with a way to turn them on. Nothing without push.
class _NotificationsSection extends ConsumerWidget {
  const _NotificationsSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final push = ref.watch(pushProvider);
    if (!push.registered || push.notificationsEnabled == null) {
      return const SizedBox.shrink();
    }

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final on = push.notificationsEnabled!;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Card(
        color: on ? scheme.secondaryContainer : scheme.tertiaryContainer,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 12, 16),
          child: Row(
            children: [
              Icon(
                on
                    ? Icons.notifications_active_rounded
                    : Icons.notifications_off_rounded,
                size: 32,
                color: on
                    ? scheme.onSecondaryContainer
                    : scheme.onTertiaryContainer,
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Text(
                  on
                      ? 'Notifications are on for this phone.'
                      : 'Notifications are off for this phone.',
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: on
                        ? scheme.onSecondaryContainer
                        : scheme.onTertiaryContainer,
                  ),
                ),
              ),
              if (!on)
                TextButton(
                  onPressed: () async {
                    final enabled = await ref
                        .read(pushProvider.notifier)
                        .requestNotifications();
                    if (!enabled && context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text(
                            'Turn them on for Passel in Android\'s settings.',
                          ),
                        ),
                      );
                    }
                  },
                  style: TextButton.styleFrom(
                    foregroundColor: scheme.onTertiaryContainer,
                  ),
                  child: const Text('Turn on'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NoDevices extends StatelessWidget {
  const _NoDevices({required this.theme});

  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.devices_rounded,
            size: 72,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(height: 16),
          Text(
            'No devices',
            style: theme.textTheme.headlineMedium,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 8),
          Text(
            'Each device you sign in to Passel with appears here. The '
            'development sign-in has none.',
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

class _ErrorCard extends StatelessWidget {
  const _ErrorCard({required this.text, required this.onRetry});

  final String text;
  final VoidCallback onRetry;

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
                onPressed: onRetry,
                style: TextButton.styleFrom(
                  foregroundColor: scheme.onErrorContainer,
                ),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
