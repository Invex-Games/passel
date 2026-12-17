import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../api/api_exception.dart';
import '../providers.dart';
import '../theme/motion.dart';
import '../theme/passel_tokens.g.dart';

/// Opens the send sheet, which springs up from the bottom. Answers true when a note was sent.
Future<bool> showSendSheet(BuildContext context) async {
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
    builder: (context) => const SendSheet(),
  );

  return sent ?? false;
}

/// Writes and sends a note. A failed send isn't retried: the sheet keeps the text and says what went
/// wrong, and the user sends it again.
class SendSheet extends ConsumerStatefulWidget {
  const SendSheet({super.key});

  @override
  ConsumerState<SendSheet> createState() => _SendSheetState();
}

class _SendSheetState extends ConsumerState<SendSheet> {
  final _text = TextEditingController();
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

  // The API's whitespace test decides; this only keeps Send off for an obviously empty note
  bool get _canSend => !_sending && _text.text.trim().isNotEmpty;

  Future<void> _send() async {
    setState(() {
      _sending = true;
      _error = null;
    });

    try {
      await ref.read(feedProvider.notifier).sendNote(_text.text);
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

    // Scrolls when the note, the error and the button don't fit above the keyboard
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Send a note', style: theme.textTheme.headlineMedium),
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
