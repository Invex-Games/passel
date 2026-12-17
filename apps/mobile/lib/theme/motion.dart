import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'passel_tokens.g.dart';

/// A spring from the tokens, for a mass of 1.
SpringDescription springOf(PasselSpring spring) =>
    SpringDescription.withDampingRatio(
      mass: 1,
      stiffness: spring.stiffness,
      ratio: spring.dampingRatio,
    );

/// A spring from 0 to 1 from the tokens, slowed or sped up by the system's animation scale.
Simulation scaledSpring(PasselSpring spring) => _ScaledSimulation(
  SpringSimulation(springOf(spring), 0, 1, 0),
  SystemMotion.scale.value,
);

/// Runs a simulation [scale] times as long.
final class _ScaledSimulation extends Simulation {
  _ScaledSimulation(this._inner, double scale) : _scale = scale > 0 ? scale : 1;

  final Simulation _inner;
  final double _scale;

  @override
  double x(double time) => _inner.x(time / _scale);

  @override
  double dx(double time) => _inner.dx(time / _scale) / _scale;

  @override
  bool isDone(double time) => _inner.isDone(time / _scale);
}

/// A spring as a [Curve], for APIs that take a curve and a duration (a bottom sheet's animation
/// style). The curve runs the spring from 0 to 1 over [duration], the time it takes to settle, scaled
/// by the system's animation scale. With [overshoot] false it stops at 1 rather than going past it
/// and coming back, for motion that must not pass its end (a sheet past it would lift off the
/// bottom edge).
final class SpringCurve extends Curve {
  SpringCurve(PasselSpring spring, {this.overshoot = true})
    : _simulation = SpringSimulation(springOf(spring), 0, 1, 0) {
    var t = 0.0;
    while (!_simulation.isDone(t) && t < 5) {
      t += 1 / 120;
    }
    _seconds = t;
  }

  final SpringSimulation _simulation;
  final bool overshoot;
  late final double _seconds;

  /// How long the spring takes to settle, at the system's animation scale.
  Duration get duration => Duration(
    microseconds:
        (_seconds * SystemMotion.scale.value * Duration.microsecondsPerSecond)
            .round(),
  );

  @override
  double transformInternal(double t) {
    final x = _simulation.x(t * _seconds);
    return overshoot || x < 1 ? x : 1;
  }
}

/// The system's animation scale on Android ("Animator duration scale" in the developer options), read
/// through the app's platform channel. Passel's own springs run at it, and a scale of 0 turns them
/// off; Flutter's own animations (scrolling, progress indicators) are left alone, as Android leaves
/// its own scrolling alone.
abstract final class SystemMotion {
  static const _channel = MethodChannel('link.passel.app/motion');

  /// The scale: 1 is normal, 2 twice as slow, 0 off.
  static final ValueNotifier<double> scale = ValueNotifier(1);

  /// Reads the scale again. Call at start-up and when the app resumes.
  static Future<void> refresh() async {
    double value;

    try {
      value =
          (await _channel.invokeMethod<double>('animatorDurationScale')) ?? 1;
    } on MissingPluginException {
      value = 1;
    } on PlatformException {
      value = 1;
    }

    scale.value = value < 0 ? 1 : value;
  }

  /// Whether motion should be skipped here: the system's scale is 0, or the platform asks for
  /// reduced motion.
  static bool reduced(BuildContext context) =>
      scale.value <= 0 || MediaQuery.disableAnimationsOf(context);
}
