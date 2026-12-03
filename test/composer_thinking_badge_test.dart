import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:fluctio_android/chat/chat_engine.dart';
import 'package:fluctio_android/l10n/app_localizations.dart';
import 'package:fluctio_android/pages/chat/composer.dart';
import 'package:fluctio_android/theme/app_theme.dart';

/// The brain chip is a per-send thinking switch (web thinkingEnabled
/// parity, chat-screen.tsx:1581): always on the tool row, primary-toggled
/// when on, and the 1.4s breathing blink only while a turn awaits its
/// first delta with the switch on. Geometry regression (user report
/// 2026-11-24): the chip must keep the rounded-chip shape — pad + glyph
/// + pad spanning the full 36px height, matching the paperclip beside
/// it. Also renders light and dark captures to
/// build/thinking-badge-{light,dark}.png for eyeballing.
void main() {
  Widget harness(
    bool dark, {
    ChatUiState state = const ChatUiState(phase: TurnPhase.sending),
    bool thinkingEnabled = true,
    ValueChanged<bool>? onToggleThinking,
  }) =>
      MaterialApp(
        theme: dark ? AppTheme.dark() : AppTheme.light(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('zh'),
        home: Scaffold(
          body: SafeArea(
            child: Composer(
              controller: TextEditingController(),
              // Default state: sending + no streaming bubble = awaiting
              // the first delta, so the switch-on chip blinks.
              state: state,
              pendingImages: const [],
              pendingFiles: const [],
              chatOnly: false,
              thinkingEnabled: thinkingEnabled,
              readOnly: false,
              readOnlyChannel: '',
              onToggleChatOnly: (_) {},
              onToggleThinking: onToggleThinking ?? (_) {},
              onChanged: () {},
              onPickAttachments: () {},
              onRemoveImage: (_) {},
              onRemoveFile: (_) {},
              onSend: () {},
              onSteer: () {},
              onStop: () {},
            ),
          ),
        ),
      );

  Finder chipOf(IconData icon) => find.ancestor(
      of: find.byIcon(icon), matching: find.byType(Container));

  Finder fadeOfBrain() => find.ancestor(
      of: find.byIcon(LucideIcons.brain), matching: find.byType(FadeTransition));

  Future<Size> pumpAndCapture(WidgetTester tester, String name) async {
    await tester.pumpWidget(harness(name == 'dark'));
    // The chip loops forever while blinking — one frame, no settle.
    await tester.pump();

    // Nearest Container ancestor of the glyph = the chip itself; the
    // chip must keep the paperclip button's geometry (user ask: same
    // shape as the attach button — 10 pad + 16 glyph + 10 pad + 1px
    // border each side).
    final chip = chipOf(LucideIcons.brain);
    expect(chip, findsWidgets);
    final size = tester.getSize(chip.first);
    expect(size.width, tester.getSize(chipOf(LucideIcons.paperclip).first).width,
        reason: 'chip width must match the attach button beside it');
    expect(size.height, 36);

    // PNG encoding needs real async (fake-async env hangs on it).
    await tester.runAsync(() async {
      final image =
          await captureImage(find.byType(Composer).evaluate().first);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('build/thinking-badge-$name.png')
          .writeAsBytesSync(bytes!.buffer.asUint8List());
    });
    return size;
  }

  testWidgets('light theme: chip paint area stays 36×36', (tester) async {
    await pumpAndCapture(tester, 'light');
  });

  testWidgets('dark theme: chip paint area stays 36×36', (tester) async {
    await pumpAndCapture(tester, 'dark');
  });

  testWidgets('brain chip stays on the tool row even when idle',
      (tester) async {
    // The old status badge vanished once the turn settled; the switch
    // is permanent chrome now.
    await tester.pumpWidget(harness(false, state: const ChatUiState()));
    await tester.pump();
    expect(find.byIcon(LucideIcons.brain), findsOneWidget);
    expect(fadeOfBrain(), findsNothing);
  });

  testWidgets('defaults to ON (primary-toggled) and tapping flips it off',
      (tester) async {
    bool? flipped;
    await tester.pumpWidget(
        harness(false, onToggleThinking: (v) => flipped = v));
    await tester.pump();

    final icon = tester.widget<Icon>(find.byIcon(LucideIcons.brain));
    expect(icon.color, AppTheme.light().colorScheme.primary,
        reason: 'default ON must render the toggled primary style');

    await tester.tap(find.byIcon(LucideIcons.brain));
    await tester.pump();
    expect(flipped, isFalse, reason: 'tap flips the default ON to OFF');
  });

  testWidgets('off state renders grey and tapping flips it on',
      (tester) async {
    bool? flipped;
    await tester.pumpWidget(harness(false,
        thinkingEnabled: false, onToggleThinking: (v) => flipped = v));
    await tester.pump();

    final icon = tester.widget<Icon>(find.byIcon(LucideIcons.brain));
    expect(icon.color, AppTheme.light().colorScheme.outline);

    await tester.tap(find.byIcon(LucideIcons.brain));
    await tester.pump();
    expect(flipped, isTrue);
  });

  testWidgets('blinks only while a turn awaits its first delta AND the switch is on',
      (tester) async {
    // Awaiting first delta + switch on → breathing chip, "Thinking…"
    // tooltip.
    await tester.pumpWidget(harness(false));
    await tester.pump();
    final l = AppLocalizations.of(tester.element(find.byType(Composer)))!;
    expect(fadeOfBrain(), findsWidgets);
    final blinkingTip = tester.widget<Tooltip>(find.ancestor(
        of: find.byIcon(LucideIcons.brain), matching: find.byType(Tooltip)));
    expect(blinkingTip.message, l.chatThinking);

    // Switch off mid-turn → static chip (nothing to announce), hint
    // tooltip back.
    await tester.pumpWidget(harness(false, thinkingEnabled: false));
    await tester.pump();
    expect(fadeOfBrain(), findsNothing);
    final offTip = tester.widget<Tooltip>(find.ancestor(
        of: find.byIcon(LucideIcons.brain), matching: find.byType(Tooltip)));
    expect(offTip.message, l.chatThinkingHint);

    // Idle + switch on → static chip.
    await tester.pumpWidget(harness(false, state: const ChatUiState()));
    await tester.pump();
    expect(fadeOfBrain(), findsNothing);
  });
}
