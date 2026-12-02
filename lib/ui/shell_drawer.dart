import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Phone drawer-open state for the AppShell's side-by-side drawer layer
/// (user request 2026-12-02, Doubao parity): the drawer docks left at
/// 85% width and the page slides right beside it as one surface — no
/// modal scrim, no cover. Wide layouts run the permanent sidebar
/// instead; this stays false there.
final shellDrawerProvider =
    NotifierProvider<ShellDrawerController, bool>(ShellDrawerController.new);

class ShellDrawerController extends Notifier<bool> {
  @override
  bool build() => false;

  void open() => state = true;
  void close() => state = false;
  void toggle() => state = !state;
}
