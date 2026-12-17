import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

import 'passel_tokens.g.dart';

/// A spring from the tokens, for a mass of 1.
SpringDescription springOf(PasselSpring spring) =>
    SpringDescription.withDampingRatio(
      mass: 1,
      stiffness: spring.stiffness,
      ratio: spring.dampingRatio,
    );

/// A spring as a [Curve], for APIs that take a curve and a duration (a bottom sheet's animation
/// style). The curve runs the spring from 0 to 1 over [duration], the time it takes to settle, so an
/// underdamped spring overshoots and comes back.
final class SpringCurve extends Curve {
  SpringCurve(PasselSpring spring)
    : _simulation = SpringSimulation(springOf(spring), 0, 1, 0) {
    var t = 0.0;
    while (!_simulation.isDone(t) && t < 5) {
      t += 1 / 120;
    }
    _seconds = t;
  }

  final SpringSimulation _simulation;
  late final double _seconds;

  /// How long the spring takes to settle.
  Duration get duration => Duration(
    microseconds: (_seconds * Duration.microsecondsPerSecond).round(),
  );

  @override
  double transformInternal(double t) => _simulation.x(t * _seconds);
}

/// The system's animation scale on Android ("Animator duration scale" in the developer options), read
/// through the app's platform channel. Flutter scales every ticker-driven animation by it, springs
/// included, and a scale of 0 turns motion off.
abstract final class SystemMotion {
  static const _channel = MethodChannel('link.passel.app/motion');

  /// Whether the system turned animations off with a scale of 0.
  static final ValueNotifier<bool> off = ValueNotifier(false);

  /// Reads the scale again and applies it. Call at start-up and when the app resumes.
  static Future<void> refresh() async {
    double scale;

    try {
      scale =
          (await _channel.invokeMethod<double>('animatorDurationScale')) ?? 1;
    } on MissingPluginException {
      scale = 1;
    } on PlatformException {
      scale = 1;
    }

    off.value = scale <= 0;
    timeDilation = scale > 0 ? scale : 1;
  }

  /// Whether motion should be skipped here: the system's scale is 0, or the platform asks for
  /// reduced motion.
  static bool reduced(BuildContext context) =>
      off.value || MediaQuery.disableAnimationsOf(context);
}
