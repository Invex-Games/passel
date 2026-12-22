import 'package:material_ui/material_ui.dart';

import '../theme/passel_tokens.g.dart';

/// What went wrong with an item, inside its card, with a way to try again when there is one. A
/// screen reader says it as it appears.
class CardProblem extends StatelessWidget {
  const CardProblem(this.message, {super.key, this.action});

  final String message;

  /// Under the message, in the same colours.
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(20, 14, 20, action == null ? 14 : 6),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(PasselShape.largeIncreased),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            liveRegion: true,
            container: true,
            child: Text(
              message,
              style: Theme.of(context).textTheme.bodyLarge
                  ?.copyWith(color: scheme.onErrorContainer),
            ),
          ),
          if (action case final action?)
            Align(alignment: Alignment.centerRight, child: action),
        ],
      ),
    );
  }
}
