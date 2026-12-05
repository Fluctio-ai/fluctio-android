import 'package:flutter/services.dart';

const _channel = MethodChannel('fluctio/gestures');

/// Ask Android to keep the system back gesture off the screen edges
/// while a page owns horizontal swipes (the diary's open day) — the
/// swipe then switches dates instead of turning into a back press. No-op
/// on older Android and where the channel is absent (tests).
Future<void> setSystemGestureExclusion(bool on) async {
  try {
    await _channel.invokeMethod<void>('setExclusion', {'on': on});
  } catch (_) {
    // Missing plugin (widget tests) or pre-Q platform: nothing to do.
  }
}
