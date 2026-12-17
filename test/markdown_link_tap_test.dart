import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fluctio_android/chat/markdown.dart';
import 'package:fluctio_android/l10n/app_localizations.dart';
import 'package:fluctio_android/theme/app_theme.dart';

/// Chat-message link taps: the transcript renderer must fire [onTapLink]
/// for the shapes the LLM emits — including a CJK label + CJK href
/// wrapping across lines (real-device width), the shape behind the
/// 治理欠薪 docx dead-tap report.
void main() {
  Widget host(BuildContext context, String data,
          void Function(String) onTap, void Function(String) onLongPress,
          {VoidCallback? ancestorLongPress}) =>
      MaterialApp(
        theme: AppTheme.light(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: SingleChildScrollView(
              // The message-list entry wraps every row in a
              // GestureDetector(onLongPress: messageActions, opaque) —
              // [ancestorLongPress] mirrors it so the arena fight is
              // exercised exactly as shipped.
              child: GestureDetector(
                onLongPress: ancestorLongPress,
                behavior: HitTestBehavior.opaque,
                child: transcriptMarkdown(context, data,
                    onTapLink: onTap, onLongPressLink: onLongPress),
              ),
            ),
          ),
        ),
      );

  const label = '治理欠薪冬季行动-代理商催办函模板及台账.docx';
  const href = '/workspace/治理欠薪冬季行动-代理商催办函模板及台账.docx';

  /// Locates the LINK's own geometry inside the paragraph (the whole
  /// RichText's center may sit outside the link when the label wraps) and
  /// presses it down — a plain tap releases within [presses] pump frames,
  /// a hold parks past the long-press timeout.
  Future<({String? tapped, String? longPressed})> pressLink(
    WidgetTester tester,
    String data, {
    bool hold = false,
    VoidCallback? ancestorLongPress,
  }) async {
    String? tapped;
    String? longPressed;
    var ancestorFired = false;
    await tester.pumpWidget(
      Builder(
        builder: (context) => host(context, data, (h) => tapped = h,
            (h) => longPressed = h,
            ancestorLongPress: ancestorLongPress == null
                ? null
                : () {
                    ancestorFired = true;
                    ancestorLongPress();
                  }),
      ),
    );
    final finder = find.byWidgetPredicate(
        (w) => w is RichText && w.text.toPlainText().contains(label));
    expect(finder, findsOneWidget);
    final para = tester.renderObject<RenderParagraph>(finder);
    final plain = para.text.toPlainText();
    final start = plain.indexOf(label);
    expect(start, greaterThanOrEqualTo(0));
    final boxes = para.getBoxesForSelection(
        TextSelection(baseOffset: start, extentOffset: start + label.length));
    expect(boxes, isNotEmpty);
    final center = para.localToGlobal(boxes.first.toRect().center);
    final gesture = await tester.startGesture(center);
    if (hold) {
      await tester.pump(const Duration(milliseconds: 100));
      // LongPressGestureRecognizer fires at 500ms.
      await tester.pump(const Duration(milliseconds: 600));
    } else {
      await tester.pump();
    }
    await gesture.up();
    await tester.pump();
    expect(ancestorFired, isFalse,
        reason: 'the message long-press menu must stay silent on a link');
    return (tapped: tapped, longPressed: longPressed);
  }

  /// Presses a point OUTSIDE the link (plain paragraph text).
  Future<bool> pressOffLink(
    WidgetTester tester,
    String data, {
    bool hold = true,
  }) async {
    var ancestorFired = false;
    await tester.pumpWidget(
      Builder(
        builder: (context) => host(context, data, (_) {}, (_) {},
            ancestorLongPress: () => ancestorFired = true),
      ),
    );
    final finder = find.byWidgetPredicate(
        (w) => w is RichText && w.text.toPlainText().contains(label));
    final para = tester.renderObject<RenderParagraph>(finder);
    final plain = para.text.toPlainText();
    final start = plain.indexOf(label);
    expect(start, greaterThan(0));
    // The non-link text BEFORE the label ("已做好") — inside the paragraph,
    // never on a link box.
    final beforeBoxes = para.getBoxesForSelection(
        const TextSelection(baseOffset: 0, extentOffset: 3));
    expect(beforeBoxes, isNotEmpty);
    final center = para.localToGlobal(beforeBoxes.first.toRect().center);
    final gesture = await tester.startGesture(center);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 600));
    await gesture.up();
    await tester.pump();
    return ancestorFired;
  }

  testWidgets('wide window, single-line link fires onTapLink', (tester) async {
    final r = await pressLink(tester, '已做好 [$label]($href)，里面有两部分：');
    expect(r.tapped, href);
    expect(r.longPressed, isNull);
  });

  testWidgets('narrow window, line-wrapped link fires onTapLink', (tester) async {
    // Phone width — the label wraps; taps must resolve by text range.
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    final r = await pressLink(tester, '已做好 [$label]($href)，里面有两部分：');
    expect(r.tapped, href);
  });

  testWidgets('long press fires onLongPressLink, not onTapLink', (tester) async {
    final r = await pressLink(tester, '已做好 [$label]($href)，里面有两部分：',
        hold: true);
    expect(r.longPressed, href);
    expect(r.tapped, isNull);
  });

  testWidgets('long press on a link wins the arena over the message menu',
      (tester) async {
    // message_list wraps every entry in GestureDetector(onLongPress:
    // messageActions) — the link's own recognizer (child, arena-first)
    // must win and keep the message menu silent.
    final r = await pressLink(tester, '已做好 [$label]($href)，里面有两部分：',
        hold: true, ancestorLongPress: () {});
    expect(r.longPressed, href);
    expect(r.tapped, isNull);
  });

  testWidgets('long press OFF the link still opens the message menu',
      (tester) async {
    final fired = await pressOffLink(tester, '已做好 [$label]($href)，里面有两部分：');
    expect(fired, isTrue);
  });

  testWidgets('link with empty label renders inert, no crash', (tester) async {
    String? tapped;
    await tester.pumpWidget(
      Builder(
        builder: (context) => host(context, '[]($href)', (h) => tapped = h,
            (_) {}),
      ),
    );
    await tester.pump();
    expect(tapped, isNull);
    expect(tester.takeException(), isNull);
  });
}
