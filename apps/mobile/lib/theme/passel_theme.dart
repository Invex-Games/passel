import 'package:material_ui/material_ui.dart';

import 'passel_tokens.g.dart';

/// The brand colour scheme, from the roles packages/ui computed. It is the fallback when the device
/// has no dynamic colour (before Android 12). The roles are never recomputed in Dart.
ColorScheme brandColorScheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  Color c(Color light, Color darkColor) => dark ? darkColor : light;

  return ColorScheme(
    brightness: brightness,
    primary: c(PasselColorsLight.primary, PasselColorsDark.primary),
    onPrimary: c(PasselColorsLight.onPrimary, PasselColorsDark.onPrimary),
    primaryContainer: c(
      PasselColorsLight.primaryContainer,
      PasselColorsDark.primaryContainer,
    ),
    onPrimaryContainer: c(
      PasselColorsLight.onPrimaryContainer,
      PasselColorsDark.onPrimaryContainer,
    ),
    primaryFixed: c(
      PasselColorsLight.primaryFixed,
      PasselColorsDark.primaryFixed,
    ),
    primaryFixedDim: c(
      PasselColorsLight.primaryFixedDim,
      PasselColorsDark.primaryFixedDim,
    ),
    onPrimaryFixed: c(
      PasselColorsLight.onPrimaryFixed,
      PasselColorsDark.onPrimaryFixed,
    ),
    onPrimaryFixedVariant: c(
      PasselColorsLight.onPrimaryFixedVariant,
      PasselColorsDark.onPrimaryFixedVariant,
    ),
    secondary: c(PasselColorsLight.secondary, PasselColorsDark.secondary),
    onSecondary: c(PasselColorsLight.onSecondary, PasselColorsDark.onSecondary),
    secondaryContainer: c(
      PasselColorsLight.secondaryContainer,
      PasselColorsDark.secondaryContainer,
    ),
    onSecondaryContainer: c(
      PasselColorsLight.onSecondaryContainer,
      PasselColorsDark.onSecondaryContainer,
    ),
    secondaryFixed: c(
      PasselColorsLight.secondaryFixed,
      PasselColorsDark.secondaryFixed,
    ),
    secondaryFixedDim: c(
      PasselColorsLight.secondaryFixedDim,
      PasselColorsDark.secondaryFixedDim,
    ),
    onSecondaryFixed: c(
      PasselColorsLight.onSecondaryFixed,
      PasselColorsDark.onSecondaryFixed,
    ),
    onSecondaryFixedVariant: c(
      PasselColorsLight.onSecondaryFixedVariant,
      PasselColorsDark.onSecondaryFixedVariant,
    ),
    tertiary: c(PasselColorsLight.tertiary, PasselColorsDark.tertiary),
    onTertiary: c(PasselColorsLight.onTertiary, PasselColorsDark.onTertiary),
    tertiaryContainer: c(
      PasselColorsLight.tertiaryContainer,
      PasselColorsDark.tertiaryContainer,
    ),
    onTertiaryContainer: c(
      PasselColorsLight.onTertiaryContainer,
      PasselColorsDark.onTertiaryContainer,
    ),
    tertiaryFixed: c(
      PasselColorsLight.tertiaryFixed,
      PasselColorsDark.tertiaryFixed,
    ),
    tertiaryFixedDim: c(
      PasselColorsLight.tertiaryFixedDim,
      PasselColorsDark.tertiaryFixedDim,
    ),
    onTertiaryFixed: c(
      PasselColorsLight.onTertiaryFixed,
      PasselColorsDark.onTertiaryFixed,
    ),
    onTertiaryFixedVariant: c(
      PasselColorsLight.onTertiaryFixedVariant,
      PasselColorsDark.onTertiaryFixedVariant,
    ),
    error: c(PasselColorsLight.error, PasselColorsDark.error),
    onError: c(PasselColorsLight.onError, PasselColorsDark.onError),
    errorContainer: c(
      PasselColorsLight.errorContainer,
      PasselColorsDark.errorContainer,
    ),
    onErrorContainer: c(
      PasselColorsLight.onErrorContainer,
      PasselColorsDark.onErrorContainer,
    ),
    surface: c(PasselColorsLight.surface, PasselColorsDark.surface),
    onSurface: c(PasselColorsLight.onSurface, PasselColorsDark.onSurface),
    surfaceDim: c(PasselColorsLight.surfaceDim, PasselColorsDark.surfaceDim),
    surfaceBright: c(
      PasselColorsLight.surfaceBright,
      PasselColorsDark.surfaceBright,
    ),
    surfaceContainerLowest: c(
      PasselColorsLight.surfaceContainerLowest,
      PasselColorsDark.surfaceContainerLowest,
    ),
    surfaceContainerLow: c(
      PasselColorsLight.surfaceContainerLow,
      PasselColorsDark.surfaceContainerLow,
    ),
    surfaceContainer: c(
      PasselColorsLight.surfaceContainer,
      PasselColorsDark.surfaceContainer,
    ),
    surfaceContainerHigh: c(
      PasselColorsLight.surfaceContainerHigh,
      PasselColorsDark.surfaceContainerHigh,
    ),
    surfaceContainerHighest: c(
      PasselColorsLight.surfaceContainerHighest,
      PasselColorsDark.surfaceContainerHighest,
    ),
    onSurfaceVariant: c(
      PasselColorsLight.onSurfaceVariant,
      PasselColorsDark.onSurfaceVariant,
    ),
    outline: c(PasselColorsLight.outline, PasselColorsDark.outline),
    outlineVariant: c(
      PasselColorsLight.outlineVariant,
      PasselColorsDark.outlineVariant,
    ),
    shadow: c(PasselColorsLight.shadow, PasselColorsDark.shadow),
    scrim: c(PasselColorsLight.scrim, PasselColorsDark.scrim),
    inverseSurface: c(
      PasselColorsLight.inverseSurface,
      PasselColorsDark.inverseSurface,
    ),
    onInverseSurface: c(
      PasselColorsLight.inverseOnSurface,
      PasselColorsDark.inverseOnSurface,
    ),
    inversePrimary: c(
      PasselColorsLight.inversePrimary,
      PasselColorsDark.inversePrimary,
    ),
    surfaceTint: c(PasselColorsLight.surfaceTint, PasselColorsDark.surfaceTint),
  );
}

TextStyle _style(PasselTypeStyle s) => TextStyle(
  fontFamily: passelFontFamily,
  fontSize: s.size,
  height: s.lineHeight / s.size,
  letterSpacing: s.tracking,
  fontWeight: FontWeight.values.firstWhere(
    (w) => w.value == s.weight,
    orElse: () => FontWeight.w400,
  ),
  // Roboto Flex is a variable font: set its weight axis as well as the weight
  fontVariations: [FontVariation.weight(s.weight.toDouble())],
);

/// Material 3's type scale from the tokens, in Roboto Flex.
TextTheme passelTextTheme() => TextTheme(
  displayLarge: _style(PasselTypeScale.displayLarge),
  displayMedium: _style(PasselTypeScale.displayMedium),
  displaySmall: _style(PasselTypeScale.displaySmall),
  headlineLarge: _style(PasselTypeScale.headlineLarge),
  headlineMedium: _style(PasselTypeScale.headlineMedium),
  headlineSmall: _style(PasselTypeScale.headlineSmall),
  titleLarge: _style(PasselTypeScale.titleLarge),
  titleMedium: _style(PasselTypeScale.titleMedium),
  titleSmall: _style(PasselTypeScale.titleSmall),
  bodyLarge: _style(PasselTypeScale.bodyLarge),
  bodyMedium: _style(PasselTypeScale.bodyMedium),
  bodySmall: _style(PasselTypeScale.bodySmall),
  labelLarge: _style(PasselTypeScale.labelLarge),
  labelMedium: _style(PasselTypeScale.labelMedium),
  labelSmall: _style(PasselTypeScale.labelSmall),
);

/// Passel's theme for a colour scheme: the brand's or the wallpaper's. Large rounded shapes, pill
/// buttons and the Roboto Flex type scale.
ThemeData passelTheme(ColorScheme scheme) {
  final text = passelTextTheme().apply(
    bodyColor: scheme.onSurface,
    displayColor: scheme.onSurface,
  );
  const pill = StadiumBorder();

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    fontFamily: passelFontFamily,
    textTheme: text,
    scaffoldBackgroundColor: scheme.surface,
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
    ),
    cardTheme: const CardThemeData(
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(PasselShape.extraLarge)),
      ),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      shape: pill,
      backgroundColor: scheme.primaryContainer,
      foregroundColor: scheme.onPrimaryContainer,
      extendedTextStyle: text.titleMedium,
      extendedPadding: const EdgeInsets.symmetric(horizontal: 28),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: pill,
        minimumSize: const Size(64, 56),
        padding: const EdgeInsets.symmetric(horizontal: 28),
        textStyle: text.titleMedium,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(shape: pill, minimumSize: const Size(48, 48)),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: scheme.surfaceContainerLow,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(PasselShape.extraLargeIncreased),
        ),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(PasselShape.large)),
      ),
      backgroundColor: scheme.inverseSurface,
      contentTextStyle: text.bodyLarge?.copyWith(
        color: scheme.onInverseSurface,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainerHighest,
      border: const OutlineInputBorder(
        borderSide: BorderSide.none,
        borderRadius: BorderRadius.all(Radius.circular(PasselShape.large)),
      ),
    ),
  );
}
