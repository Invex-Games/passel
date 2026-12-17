import 'package:flutter_test/flutter_test.dart';
import 'package:passel/theme/motion.dart';
import 'package:passel/theme/passel_tokens.g.dart';

void main() {
  tearDown(() => SystemMotion.scale.value = 1);

  test('a spring curve overshoots, unless told not to', () {
    final springy = SpringCurve(PasselMotion.defaultSpatial);
    final settled = SpringCurve(PasselMotion.defaultSpatial, overshoot: false);
    final samples = [for (var i = 1; i < 100; i++) i / 100];

    expect(
      samples.map(springy.transform).reduce((a, b) => a > b ? a : b),
      greaterThan(1),
    );
    expect(samples.map(settled.transform), everyElement(lessThanOrEqualTo(1)));
    expect(settled.transform(1), 1);
  });

  test('springs run at the system animation scale', () {
    final normal = SpringCurve(PasselMotion.defaultSpatial).duration;
    SystemMotion.scale.value = 2;

    expect(
      SpringCurve(PasselMotion.defaultSpatial).duration.inMicroseconds,
      closeTo(normal.inMicroseconds * 2, 1),
    );

    final slow = scaledSpring(PasselMotion.defaultSpatial);
    SystemMotion.scale.value = 1;
    final fast = scaledSpring(PasselMotion.defaultSpatial);

    expect(slow.x(0.2), closeTo(fast.x(0.1), 1e-9));
    expect(slow.isDone(normal.inMicroseconds / 1e6), isFalse);
  });
}
