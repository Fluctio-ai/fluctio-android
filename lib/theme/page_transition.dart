import 'package:flutter/material.dart';

import 'tokens.dart';

/// Page transition: the incoming page slides in from the right while the
/// page beneath slides out to the left at the same 1:1 rate — the two
/// surfaces read as one strip being dragged across, no fade/scale cover
/// (user request 2026-12-02; push moves right → left, pop reverses).
///
/// Both legs must run the SAME curve or the seam between the two pages
/// opens mid-flight. The animation handed to [buildTransitions] is
/// linear — the curve is wrapped here, like the built-in builders do.
class SlideTogetherTransitionsBuilder extends PageTransitionsBuilder {
  const SlideTogetherTransitionsBuilder();

  static final Animatable<double> _curve =
      CurveTween(curve: AppMotion.entranceCurve);

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final position = animation.drive(
        Tween(begin: const Offset(1, 0), end: Offset.zero).chain(_curve));
    final secondaryPosition = secondaryAnimation.drive(
        Tween(begin: Offset.zero, end: const Offset(-1, 0)).chain(_curve));
    // Nested SlideTransitions — one transform per animation leg, the
    // Cupertino builder's arrangement. Hit tests follow both shifts
    // (default transformHitTests), so a page sliding out is not tappable.
    return SlideTransition(
      position: secondaryPosition,
      child: SlideTransition(position: position, child: child),
    );
  }
}
