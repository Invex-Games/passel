// Written by `npm run generate` in packages/ui, from the tokens in packages/ui/src/tokens. Do not edit.
//
// Passel's design tokens for the Flutter app, as constants. The colour roles were computed once, in
// packages/ui, with the Material colour utilities; don't recompute them with Dart's colour library.

import 'dart:ui' show Color;

/// The brand seed, from the Passel icon. The fallback when dynamic colour isn't available.
const Color passelSeed = Color(0xFF00AAFF);

/// The light colour roles: the vibrant scheme variant on the 2025 colour spec.
abstract final class PasselColorsLight {
  static const Color background = Color(0xFFF4F6FF);
  static const Color onBackground = Color(0xFF12304F);
  static const Color surface = Color(0xFFF4F6FF);
  static const Color surfaceDim = Color(0xFFBAD6FF);
  static const Color surfaceBright = Color(0xFFF4F6FF);
  static const Color surfaceContainerLowest = Color(0xFFFFFFFF);
  static const Color surfaceContainerLow = Color(0xFFEAF1FF);
  static const Color surfaceContainer = Color(0xFFDCE9FF);
  static const Color surfaceContainerHigh = Color(0xFFD3E4FF);
  static const Color surfaceContainerHighest = Color(0xFFC9DEFF);
  static const Color onSurface = Color(0xFF12304F);
  static const Color onSurfaceVariant = Color(0xFF435D7F);
  static const Color outline = Color(0xFF5E799C);
  static const Color outlineVariant = Color(0xFF94AFD5);
  static const Color inverseSurface = Color(0xFF000F21);
  static const Color inverseOnSurface = Color(0xFF849FC4);
  static const Color primary = Color(0xFF006093);
  static const Color primaryDim = Color(0xFF005481);
  static const Color onPrimary = Color(0xFFEBF3FF);
  static const Color primaryContainer = Color(0xFF00A9FD);
  static const Color onPrimaryContainer = Color(0xFF00253C);
  static const Color primaryFixed = Color(0xFF00A9FD);
  static const Color primaryFixedDim = Color(0xFF009BE9);
  static const Color onPrimaryFixed = Color(0xFF000000);
  static const Color onPrimaryFixedVariant = Color(0xFF002F4B);
  static const Color inversePrimary = Color(0xFF00A9FD);
  static const Color secondary = Color(0xFF005DA3);
  static const Color secondaryDim = Color(0xFF00518F);
  static const Color onSecondary = Color(0xFFEDF3FF);
  static const Color secondaryContainer = Color(0xFFB5D4FF);
  static const Color onSecondaryContainer = Color(0xFF004981);
  static const Color secondaryFixed = Color(0xFFB5D4FF);
  static const Color secondaryFixedDim = Color(0xFF9CC7FF);
  static const Color onSecondaryFixed = Color(0xFF003561);
  static const Color onSecondaryFixedVariant = Color(0xFF005291);
  static const Color tertiary = Color(0xFF6149B2);
  static const Color tertiaryDim = Color(0xFF553CA5);
  static const Color onTertiary = Color(0xFFF7F0FF);
  static const Color tertiaryContainer = Color(0xFFB7A4FF);
  static const Color onTertiaryContainer = Color(0xFF351685);
  static const Color tertiaryFixed = Color(0xFFB7A4FF);
  static const Color tertiaryFixedDim = Color(0xFFAA93FF);
  static const Color onTertiaryFixed = Color(0xFF1B0056);
  static const Color onTertiaryFixedVariant = Color(0xFF3E228E);
  static const Color error = Color(0xFFB31B25);
  static const Color errorDim = Color(0xFF9F0519);
  static const Color onError = Color(0xFFFFEFEE);
  static const Color errorContainer = Color(0xFFFB5151);
  static const Color onErrorContainer = Color(0xFF570008);
  static const Color surfaceVariant = Color(0xFFC9DEFF);
  static const Color surfaceTint = Color(0xFF006093);
  static const Color shadow = Color(0xFF000000);
  static const Color scrim = Color(0xFF000000);
}

/// The dark colour roles: the vibrant scheme variant on the 2025 colour spec.
abstract final class PasselColorsDark {
  static const Color background = Color(0xFF000F21);
  static const Color onBackground = Color(0xFFD8E6FF);
  static const Color surface = Color(0xFF000F21);
  static const Color surfaceDim = Color(0xFF000F21);
  static const Color surfaceBright = Color(0xFF002D53);
  static const Color surfaceContainerLowest = Color(0xFF000000);
  static const Color surfaceContainerLow = Color(0xFF00142A);
  static const Color surfaceContainer = Color(0xFF001A34);
  static const Color surfaceContainerHigh = Color(0xFF00203E);
  static const Color surfaceContainerHighest = Color(0xFF002749);
  static const Color onSurface = Color(0xFFD8E6FF);
  static const Color onSurfaceVariant = Color(0xFF92ADD3);
  static const Color outline = Color(0xFF5D779A);
  static const Color outlineVariant = Color(0xFF2F496A);
  static const Color inverseSurface = Color(0xFFF8F9FF);
  static const Color inverseOnSurface = Color(0xFF3C5778);
  static const Color primary = Color(0xFF50B5FF);
  static const Color primaryDim = Color(0xFF00A9FD);
  static const Color onPrimary = Color(0xFF00314E);
  static const Color primaryContainer = Color(0xFF00A9FD);
  static const Color onPrimaryContainer = Color(0xFF00253C);
  static const Color primaryFixed = Color(0xFF00A9FD);
  static const Color primaryFixedDim = Color(0xFF009BE9);
  static const Color onPrimaryFixed = Color(0xFF000000);
  static const Color onPrimaryFixedVariant = Color(0xFF002F4B);
  static const Color inversePrimary = Color(0xFF006499);
  static const Color secondary = Color(0xFF4FA1F9);
  static const Color secondaryDim = Color(0xFF4FA1F9);
  static const Color onSecondary = Color(0xFF00213F);
  static const Color secondaryContainer = Color(0xFF0060A8);
  static const Color onSecondaryContainer = Color(0xFFF6F7FF);
  static const Color secondaryFixed = Color(0xFFB5D4FF);
  static const Color secondaryFixedDim = Color(0xFF9CC7FF);
  static const Color onSecondaryFixed = Color(0xFF003561);
  static const Color onSecondaryFixedVariant = Color(0xFF005291);
  static const Color tertiary = Color(0xFFB4A0FF);
  static const Color tertiaryDim = Color(0xFFA790FE);
  static const Color onTertiary = Color(0xFF331283);
  static const Color tertiaryContainer = Color(0xFFA790FE);
  static const Color onTertiaryContainer = Color(0xFF260073);
  static const Color tertiaryFixed = Color(0xFFB7A4FF);
  static const Color tertiaryFixedDim = Color(0xFFAA93FF);
  static const Color onTertiaryFixed = Color(0xFF1B0056);
  static const Color onTertiaryFixedVariant = Color(0xFF3E228E);
  static const Color error = Color(0xFFFF716C);
  static const Color errorDim = Color(0xFFD7383B);
  static const Color onError = Color(0xFF490006);
  static const Color errorContainer = Color(0xFF9F0519);
  static const Color onErrorContainer = Color(0xFFFFA8A3);
  static const Color surfaceVariant = Color(0xFF002749);
  static const Color surfaceTint = Color(0xFF50B5FF);
  static const Color shadow = Color(0xFF000000);
  static const Color scrim = Color(0xFF000000);
}

/// One role of the type scale. Sizes, line heights and tracking are in logical pixels.
final class PasselTypeStyle {
  const PasselTypeStyle({
    required this.size,
    required this.lineHeight,
    required this.weight,
    required this.tracking,
  });

  final double size;
  final double lineHeight;
  final int weight;
  final double tracking;
}

/// The type face: Roboto Flex, bundled with the app.
const String passelFontFamily = 'Roboto Flex';

/// Material 3's type scale.
abstract final class PasselTypeScale {
  static const PasselTypeStyle displayLarge = PasselTypeStyle(
    size: 57.0,
    lineHeight: 64.0,
    weight: 400,
    tracking: -0.25,
  );
  static const PasselTypeStyle displayMedium = PasselTypeStyle(
    size: 45.0,
    lineHeight: 52.0,
    weight: 400,
    tracking: 0.0,
  );
  static const PasselTypeStyle displaySmall = PasselTypeStyle(
    size: 36.0,
    lineHeight: 44.0,
    weight: 400,
    tracking: 0.0,
  );
  static const PasselTypeStyle headlineLarge = PasselTypeStyle(
    size: 32.0,
    lineHeight: 40.0,
    weight: 400,
    tracking: 0.0,
  );
  static const PasselTypeStyle headlineMedium = PasselTypeStyle(
    size: 28.0,
    lineHeight: 36.0,
    weight: 400,
    tracking: 0.0,
  );
  static const PasselTypeStyle headlineSmall = PasselTypeStyle(
    size: 24.0,
    lineHeight: 32.0,
    weight: 400,
    tracking: 0.0,
  );
  static const PasselTypeStyle titleLarge = PasselTypeStyle(
    size: 22.0,
    lineHeight: 28.0,
    weight: 400,
    tracking: 0.0,
  );
  static const PasselTypeStyle titleMedium = PasselTypeStyle(
    size: 16.0,
    lineHeight: 24.0,
    weight: 500,
    tracking: 0.15,
  );
  static const PasselTypeStyle titleSmall = PasselTypeStyle(
    size: 14.0,
    lineHeight: 20.0,
    weight: 500,
    tracking: 0.1,
  );
  static const PasselTypeStyle bodyLarge = PasselTypeStyle(
    size: 16.0,
    lineHeight: 24.0,
    weight: 400,
    tracking: 0.5,
  );
  static const PasselTypeStyle bodyMedium = PasselTypeStyle(
    size: 14.0,
    lineHeight: 20.0,
    weight: 400,
    tracking: 0.25,
  );
  static const PasselTypeStyle bodySmall = PasselTypeStyle(
    size: 12.0,
    lineHeight: 16.0,
    weight: 400,
    tracking: 0.4,
  );
  static const PasselTypeStyle labelLarge = PasselTypeStyle(
    size: 14.0,
    lineHeight: 20.0,
    weight: 500,
    tracking: 0.1,
  );
  static const PasselTypeStyle labelMedium = PasselTypeStyle(
    size: 12.0,
    lineHeight: 16.0,
    weight: 500,
    tracking: 0.5,
  );
  static const PasselTypeStyle labelSmall = PasselTypeStyle(
    size: 11.0,
    lineHeight: 16.0,
    weight: 500,
    tracking: 0.5,
  );
}

/// Material 3's shape scale: corner radii in logical pixels.
abstract final class PasselShape {
  static const double none = 0.0;
  static const double extraSmall = 4.0;
  static const double small = 8.0;
  static const double medium = 12.0;
  static const double large = 16.0;
  static const double largeIncreased = 20.0;
  static const double extraLarge = 28.0;
  static const double extraLargeIncreased = 32.0;
  static const double extraExtraLarge = 48.0;
  static const double full = 9999.0;
}

/// A spring from the expressive motion scheme, for a mass of 1:
/// `SpringDescription.withDampingRatio(mass: 1, stiffness: s.stiffness, ratio: s.dampingRatio)`.
final class PasselSpring {
  const PasselSpring({required this.dampingRatio, required this.stiffness});

  final double dampingRatio;
  final double stiffness;
}

/// A cubic Bézier easing curve, as Flutter's `Cubic(x1, y1, x2, y2)` takes it.
final class PasselEasing {
  const PasselEasing(this.x1, this.y1, this.x2, this.y2);

  final double x1;
  final double y1;
  final double x2;
  final double y2;
}

/// Material 3's expressive motion: springs, durations and easing curves.
abstract final class PasselMotion {
  static const PasselSpring fastSpatial = PasselSpring(
    dampingRatio: 0.6,
    stiffness: 800.0,
  );
  static const PasselSpring defaultSpatial = PasselSpring(
    dampingRatio: 0.8,
    stiffness: 380.0,
  );
  static const PasselSpring slowSpatial = PasselSpring(
    dampingRatio: 0.8,
    stiffness: 200.0,
  );
  static const PasselSpring fastEffects = PasselSpring(
    dampingRatio: 1.0,
    stiffness: 3800.0,
  );
  static const PasselSpring defaultEffects = PasselSpring(
    dampingRatio: 1.0,
    stiffness: 1600.0,
  );
  static const PasselSpring slowEffects = PasselSpring(
    dampingRatio: 1.0,
    stiffness: 800.0,
  );

  static const Duration short1 = Duration(milliseconds: 50);
  static const Duration short2 = Duration(milliseconds: 100);
  static const Duration short3 = Duration(milliseconds: 150);
  static const Duration short4 = Duration(milliseconds: 200);
  static const Duration medium1 = Duration(milliseconds: 250);
  static const Duration medium2 = Duration(milliseconds: 300);
  static const Duration medium3 = Duration(milliseconds: 350);
  static const Duration medium4 = Duration(milliseconds: 400);
  static const Duration long1 = Duration(milliseconds: 450);
  static const Duration long2 = Duration(milliseconds: 500);
  static const Duration long3 = Duration(milliseconds: 550);
  static const Duration long4 = Duration(milliseconds: 600);
  static const Duration extraLong1 = Duration(milliseconds: 700);
  static const Duration extraLong2 = Duration(milliseconds: 800);
  static const Duration extraLong3 = Duration(milliseconds: 900);
  static const Duration extraLong4 = Duration(milliseconds: 1000);

  static const PasselEasing standard = PasselEasing(0.2, 0.0, 0.0, 1.0);
  static const PasselEasing standardDecelerate = PasselEasing(
    0.0,
    0.0,
    0.0,
    1.0,
  );
  static const PasselEasing standardAccelerate = PasselEasing(
    0.3,
    0.0,
    1.0,
    1.0,
  );
  static const PasselEasing emphasizedDecelerate = PasselEasing(
    0.05,
    0.7,
    0.1,
    1.0,
  );
  static const PasselEasing emphasizedAccelerate = PasselEasing(
    0.3,
    0.0,
    0.8,
    0.15,
  );
}
