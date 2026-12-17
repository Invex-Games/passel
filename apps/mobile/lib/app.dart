import 'package:dynamic_color/dynamic_color.dart';
import 'package:material_ui/material_ui.dart';

import 'theme/passel_theme.dart';
import 'ui/feed_screen.dart';

/// The app: the wallpaper's colours on Android 12 and later, the brand palette otherwise.
class PasselApp extends StatelessWidget {
  const PasselApp({super.key, this.useDynamicColor = true});

  /// Tests turn dynamic colour off to see the brand palette.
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
