import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../api/api_exception.dart';
import '../api/outgoing.dart';
import '../providers.dart';
import '../theme/motion.dart';
import '../theme/passel_tokens.g.dart';

/// Opens the send sheet, which springs up from the bottom, with [initialText] in it and
/// [initialSubject] as the title of a shared link. Answers true when something was sent.
Future<bool> showSendSheet(
  BuildContext context, {
  String initialText = '',
  String? initialSubject,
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
    builder: (context) =>
        SendSheet(initialText: initialText, initialSubject: initialSubject),
  );

  return sent ?? false;
}

/// Writes and sends a note, or a link when the text is one URL ([Outgoing.fromText]). A failed send
/// isn't retried: the sheet keeps the text and says what went wrong, and the user sends it again.
class SendSheet extends ConsumerStatefulWidget {
  const SendSheet({super.key, this.initialText = '', this.initialSubject});

  /// The text the sheet opens with, such as what another app shared.
  final String initialText;

  /// The subject shared with [initialText], such as a page's title from Chrome. It is the link's
  /// title, as [Outgoing.fromText] makes it, only while the text is still the link that was shared:
  /// edited into another URL or a note, it has none.
  final String? initialSubject;

  @override
  ConsumerState<SendSheet> createState() => _SendSheetState();
}

class _SendSheetState extends ConsumerState<SendSheet> {
  late final _text = TextEditingController(text: widget.initialText);
  bool _sending = false;
  String? _error;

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
    OutgoingNote() => null,
  };

  // What Send sends: the subject goes only with the link it was shared with
  Outgoing get _outgoing {
    final outgoing = Outgoing.fromText(_text.text);
    return outgoing is OutgoingLink && outgoing.url == _sharedUrl
        ? Outgoing.fromText(_text.text, subject: widget.initialSubject)
        : outgoing;
  }

  // The API's whitespace test decides; this only keeps Send off for an obviously empty note

  bool get _canSend => !_sending && _text.text.trim().isNotEmpty;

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
          _error = e.status == null
              ? 'Not sent: Passel could not be reached. Try again.'
              : 'Not sent: ${e.message}';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final outgoing = _outgoing;
    final title = switch (outgoing) {
      OutgoingLink(:final title) => title,
      OutgoingNote() => null,
    };

    // Scrolls when the note, the error and the button don't fit above the keyboard
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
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
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                onPressed: _canSend ? _send : null,
                icon: _sending
                    ? const SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2.5),
                      )
                    : const Icon(Icons.send_rounded),
                label: const Text('Send'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
