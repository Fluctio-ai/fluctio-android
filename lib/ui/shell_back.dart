import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// One-shot back claim for a page under the AppShell.
///
/// The shell owns the back ladder (a back press at the inner navigator's
/// bottom routes to the ROOT navigator, so page-level PopScopes are never
/// consulted — see AppShell). A page with an in-place hierarchy — the
/// diary's open day over the month list — sets this to a handler that
/// returns true when it consumed the press. The shell runs it before
/// revealing the drawer; the next press falls through as usual.
///
/// A plain [ValueNotifier], not a notifier-provider state: pages sync it
/// from widget life-cycles (including dispose), where Riverpod 3 forbids
/// provider-state writes.
final shellBackControllerProvider =
    Provider<ValueNotifier<bool Function()?>>((ref) {
  final claim = ValueNotifier<bool Function()?>(null);
  ref.onDispose(claim.dispose);
  return claim;
});
