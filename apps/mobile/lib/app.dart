import 'package:dynamic_color/dynamic_color.dart';
import 'package:material_ui/material_ui.dart';

import 'theme/passel_theme.dart';
import 'ui/feed_screen.dart';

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
          home: const FeedScreen(),
        );
      },
    );
  }
}
