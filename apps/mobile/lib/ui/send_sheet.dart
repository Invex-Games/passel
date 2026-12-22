import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../api/api_exception.dart';
import '../api/outgoing.dart';
import '../api/retry_after.dart';
import '../files/phone_files.dart';
import '../providers.dart';
import '../theme/motion.dart';
import '../theme/passel_tokens.g.dart';
import 'file_looks.dart';

/// Opens the send sheet, which springs up from the bottom, with [initialText] in it and
/// [initialSubject] as the title of a shared link, or with the shared [files]. Answers true when a
/// note or a link was sent. Files are only on their way when it closes, so they answer false.
Future<bool> showSendSheet(
  BuildContext context, {
  String initialText = '',
  String? initialSubject,
  List<LocalFile> files = const [],
  int unreadable = 0,
}) async {
  final spring = SpringCurve(PasselMotion.defaultSpatial, overshoot: false);
  final sent = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    sheetAnimationStyle: SystemMotion.reduced(context)
        ? AnimationStyle.noAnimation
        : AnimationStyle(
            curve: spring,
            duration: spring.duration,
            reverseCurve: Curves.easeInCubic,
            reverseDuration: PasselMotion.short4,
          ),
    builder: (context) => SendSheet(
      initialText: initialText,
      initialSubject: initialSubject,
      files: files,
      unreadable: unreadable,
    ),
  );

  return sent ?? false;
}

/// Writes and sends a note, or a link when the text is one URL ([Outgoing.fromText]), or sends
/// files: one the user picks, or those another app shared.
///
/// Files are handed over to be sent one after another above the feed (`FileSends`), and the sheet
/// closes. A failed send of a note or a link isn't retried: the sheet keeps the text and says what
/// went wrong, and the user sends it again. A send refused with 429 says how long to wait, from its
/// `Retry-After`; it wasn't stored, so sending it again can't make a duplicate.
class SendSheet extends ConsumerStatefulWidget {
  const SendSheet({
    super.key,
    this.initialText = '',
    this.initialSubject,
    this.files = const [],
    this.unreadable = 0,
  });

  /// The text the sheet opens with, such as what another app shared.
  final String initialText;

  /// The subject shared with [initialText], such as a page's title from Chrome. It is the link's
  /// title, as [Outgoing.fromText] makes it, only while the text is still the link that was shared:
  /// edited into another URL or a note, it has none.
  final String? initialSubject;

  /// The files another app shared, which the sheet then shows in place of the text.
  final List<LocalFile> files;

  /// How many more files were shared that Passel can't read.
  final int unreadable;

  @override
  ConsumerState<SendSheet> createState() => _SendSheetState();
}

class _SendSheetState extends ConsumerState<SendSheet> {
  late final _text = TextEditingController(text: widget.initialText);
  bool _sending = false;
  bool _picking = false;
  String? _error;

  // What Send sends in place of the text, when there are any
  late List<LocalFile> _files = widget.files;

  @override
  void initState() {
    super.initState();
    _text.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  // The link that was shared, if the sheet opened with one, which the subject is the title of
  late final _sharedUrl = switch (Outgoing.fromText(widget.initialText)) {
    OutgoingLink(:final url) => url,
    _ => null,
  };

  // What Send sends: the subject goes only with the link it was shared with
  Outgoing get _outgoing {
    final outgoing = Outgoing.fromText(_text.text);
    return outgoing is OutgoingLink && outgoing.url == _sharedUrl
        ? Outgoing.fromText(_text.text, subject: widget.initialSubject)
        : outgoing;
  }

  // The API's whitespace test decides; this only keeps Send off for an obviously empty note
  bool get _canSend => !_sending && !_picking && _text.text.trim().isNotEmpty;

  Iterable<LocalFile> get _sendable => _files.where((f) => !f.isTooLarge);

  Future<void> _pick() async {
    setState(() {
      _picking = true;
      _error = null;
    });

    LocalFile? picked;
    String? error;
    try {
      picked = await ref.read(phoneFilesProvider).pick();
    } on PhoneFileException {
      error = "This phone's file picker did not open.";
    }

    if (!mounted) return;
    setState(() {
      _picking = false;
      _error = error;
      if (picked != null) _files = [picked];
    });
  }

  void _sendFiles() {
    ref.read(fileSendsProvider.notifier).add(_sendable.toList());

    // A note typed before the file was picked is still there to send
    if (_text.text.trim().isNotEmpty) {
      setState(() => _files = const []);
    } else {
      Navigator.of(context).pop(false);
    }
  }

  Future<void> _send() async {
    setState(() {
      _sending = true;
      _error = null;
    });

    try {
      await ref.read(feedProvider.notifier).send(_outgoing);
      // A sheet the user dismissed while it sent is already on its way out; popping again would
      // pop the feed instead
      if (mounted && (ModalRoute.of(context)?.isCurrent ?? false)) {
        Navigator.of(context).pop(true);
      }
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _sending = false;
          _error = switch (e) {
            ApiException(status: null) =>
              'Not sent: Passel could not be reached. Try again.',
            // Refreshing the sign-in was refused, so the send never went
            ApiException(isRateLimited: true, unsent: true) =>
              'Not sent: too many requests from this network. Try again in '
                  '${describeWait(e.retryAfter ?? minRetryAfter)}.',
            ApiException(isRateLimited: true) =>
              'Not sent: that is more than 60 sends in a minute. Try again in '
                  '${describeWait(e.retryAfter ?? minRetryAfter)}.',
            _ => 'Not sent: ${e.message}',
          };
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: _files.isEmpty ? _textForm(context) : _filesForm(context),
    );
  }

  Widget _filesForm(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final sendable = _sendable.length;
    final tooLarge = _files.length - sendable;
    final picked = widget.files.isEmpty;

    final left = [
      if (tooLarge > 0)
        _files.length == 1
            ? 'This file is over 100 MB, the most Passel takes.'
            : '$tooLarge of them ${tooLarge == 1 ? 'is' : 'are'} over 100 MB, '
                  "the most Passel takes, and won't be sent.",
      if (widget.unreadable > 0)
        "Passel can't read ${widget.unreadable} more of what was shared.",
    ];

    // However many files there are, the buttons stay in view under them
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Flexible(
          child: CustomScrollView(
            shrinkWrap: true,
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
                sliver: SliverList.list(
                  children: [
                    Text(
                      _files.length == 1
                          ? 'Send a file'
                          : 'Send ${_files.length} files',
                      style: theme.textTheme.headlineMedium,
                    ),
                    for (final reason in left) ...[
                      const SizedBox(height: 8),
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          reason,
                          style: theme.textTheme.bodyLarge?.copyWith(
                            color: scheme.error,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                sliver: SliverList.separated(
                  itemCount: _files.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, index) => _FileRow(_files[index]),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
          child: Wrap(
            alignment: picked ? WrapAlignment.spaceBetween : WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: [
              if (picked)
                FilledButton.tonal(
                  onPressed: () => setState(() => _files = const []),
                  child: const Text('Back'),
                ),
              FilledButton.icon(
                onPressed: sendable > 0 ? _sendFiles : null,
                icon: const Icon(Icons.send_rounded),
                label: const Text('Send'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _textForm(BuildContext context) {
    final theme = Theme.of(context);
    final outgoing = _outgoing;
    final title = switch (outgoing) {
      OutgoingLink(:final title) => title,
      _ => null,
    };

    // Scrolls when the note, the error and the buttons don't fit above the keyboard
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            outgoing is OutgoingLink ? 'Send a link' : 'Send a note',
            style: theme.textTheme.headlineMedium,
          ),
          // The title as it will be sent, after the API's rules, so the user sees what goes
          if (title != null) ...[
            const SizedBox(height: 12),
            Semantics(
              label: 'Title',
              child: Container(
                key: const Key('send-sheet-title'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 14,
                ),
                decoration: BoxDecoration(
                  color: theme.colorScheme.secondaryContainer,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  title,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: theme.colorScheme.onSecondaryContainer,
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: 16),
          TextField(
            controller: _text,
            autofocus: true,
            enabled: !_sending,
            minLines: 3,
            maxLines: 8,
            keyboardType: TextInputType.multiline,
            textCapitalization: TextCapitalization.sentences,
            style: theme.textTheme.titleLarge,
            decoration: const InputDecoration(
              hintText: 'What do you want on your other devices?',
            ),
          ),
          if (_error case final error?) ...[
            const SizedBox(height: 12),
            Text(
              error,
              style: theme.textTheme.bodyLarge?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ],
          const SizedBox(height: 16),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.tonalIcon(
                onPressed: _sending || _picking ? null : _pick,
                icon: const Icon(Icons.attach_file_rounded),
                label: const Text('File', semanticsLabel: 'Pick a file'),
              ),
              FilledButton.icon(
                onPressed: _canSend ? _send : null,
                icon: _sending
                    ? const SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2.5),
                      )
                    : const Icon(Icons.send_rounded),
                label: const Text('Send'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// A file to send, in the error colours when it is too large.
class _FileRow extends StatelessWidget {
  const _FileRow(this.file);

  final LocalFile file;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (background, foreground) = file.isTooLarge
        ? (scheme.errorContainer, scheme.onErrorContainer)
        : (scheme.primaryContainer, scheme.onPrimaryContainer);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(PasselShape.extraLarge),
      ),
      child: FileSummary(
        name: file.name,
        mediaType: file.mediaType,
        size: file.size,
        background: foreground.withValues(alpha: 0.12),
        foreground: foreground,
      ),
    );
  }
}
