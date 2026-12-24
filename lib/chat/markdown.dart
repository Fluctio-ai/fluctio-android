import 'package:flutter/material.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../l10n/app_localizations.dart';
import '../theme/app_theme.dart';
import '../theme/font_scale.dart';
import '../theme/tokens.dart';
import '../webview/web_container.dart';

/// The markdown bundle every transcript surface uses (chat bubbles, KB
/// readers): math delimiters, LaTeX normalization, link routing and the
/// mermaid card all live here — wiring these per callsite is how KB
/// pages silently lost math once.
///
/// Block styles (code/table/quote/hr) live in [AppTheme]'s
/// [GptMarkdownThemeData.styleSheet] and the heading ladder in
/// [_whisperHeadingTheme]; the locale-dependent body height can't live
/// in either (themes don't see the locale), so it is applied per
/// config.

/// ```mermaid fenced blocks are a custom block type (registered ahead of
/// the built-in fenced-code rule), so standard code keeps the package's
/// default rendering untouched.
const MarkdownBlockComponent _mermaidBlock = MarkdownBlockComponent(
  syntax: FencedBlockSyntax(type: 'mermaid', opening: '```mermaid', closing: '```'),
  builder: _mermaidCardFor,
);

Widget _mermaidCardFor(BuildContext context, MdCustomBlock node, GptMarkdownConfig config) =>
    _mermaidCard(context, node.body);

/// Mermaid fenced blocks become a tappable card that opens the
/// full-screen WebView renderer (ticket 10).
Widget _mermaidCard(BuildContext context, String source) {
  final theme = Theme.of(context);
  final l = AppLocalizations.of(context)!;
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: InkWell(
      onTap: () => openMermaidViewer(context, source),
      borderRadius: AppRadius.cardBorder,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: theme.colorScheme.secondaryContainer,
          borderRadius: AppRadius.cardBorder,
          border: Border.all(color: theme.colorScheme.outlineVariant),
        ),
        child: Row(
          children: [
            Icon(LucideIcons.workflow, size: 18, color: theme.colorScheme.primary),
            const SizedBox(width: 8),
            Expanded(child: Text(l.mermaidHint, style: theme.textTheme.bodySmall)),
            const Icon(LucideIcons.maximize2, size: 14),
          ],
        ),
      ),
    ),
  );
}

/// One stable list instance: gpt_markdown's segment cache and block
/// registry memoize by the LIST's identity — a per-call literal would
/// defeat the incremental fast path during streaming (every delta would
/// re-split the whole message).
final List<MarkdownBlockComponent> markdownBlockComponents = [
  _mermaidBlock,
];

/// Cheap gate for list rows: does [text] use any markdown the renderer
/// would change? Rows that are plain (most todos are one plain line)
/// skip the markdown pipeline entirely — gpt_markdown per row is not
/// free — and keep the bare-Text look they always had.
///
/// Deliberately conservative about "plain": it only has to be right that
/// a plain sentence answers false. A stray marker that sends plain text
/// down the markdown path still renders as itself.
final RegExp _mdSyntaxRe = RegExp(
  r'\*\*|__|~~|`|\[[^\]]+\]\([^)]*\)|^\s{0,3}(#{1,6}\s|[-*+]\s|\d{1,9}[.)]\s|>)|\|.+\||^\s{0,3}([-*_]\s*){3,}$',
  multiLine: true,
);

bool hasMarkdownSyntax(String text) => _mdSyntaxRe.hasMatch(text);

/// Block-level markdown prefixes (headings, bullets, task checkboxes,
/// quotes, table pipes) — mirrors web markdown-sync.ts BLOCK_PREFIX_RE.
/// Peeled one line at a time while INLINE emphasis/code/links stay intact
/// for a markdown renderer (web InlineMarkdown) to parse.
final _blockPrefixRe = RegExp(
    r'^(?:#{1,6}\s+|[-*+]\s+(?:\[[ xX]\]\s*)?|\d+[.)]\s+|>\s*|\|)');
final _standaloneCheckboxRe = RegExp(r'^\[[~-]\]\s+');

/// Peels leading block markers off [line] (repeatable, e.g. `> - # x`),
/// keeping inline emphasis/code/links intact.
String stripBlockPrefix(String line) {
  var s = line.trim();
  var prev = '';
  while (s != prev) {
    prev = s;
    s = s.replaceFirst(_blockPrefixRe, '').replaceFirst(_standaloneCheckboxRe, '').trim();
  }
  return s;
}

/// Splits a markdown body at its first non-empty line (web
/// splitMarkdownTitle): [title] is the subject for compact rows/chips,
/// [details] is everything after it, rendered on detail surfaces.
({String title, String details}) splitMarkdownTitle(String content) {
  final lines = content.split(RegExp(r'\r?\n'));
  final idx = lines.indexWhere((l) => l.trim().isNotEmpty);
  if (idx < 0) return (title: '', details: '');
  return (
    title: stripBlockPrefix(lines[idx]),
    details: lines.sublist(idx + 1).join('\n').trim(),
  );
}

/// Plain-text fallback of the web's stripMdMarkers — for surfaces that
/// want a row's markdown flattened to plain text instead of parsed.
/// Marker runs drop entirely, paired or not: titles are backend-clipped
/// at ~50 bytes (deriveTitle), so a `**…**` pair is routinely cut in half
/// and pairing-aware unwrapping would leave the orphan visible. Plain
/// text passes through untouched — single `*` / `_` never answer
/// [hasMarkdownSyntax] true.
String stripMarkdownInline(String text) {
  var s = text;
  // Links and images keep their label.
  s = s.replaceAllMapped(RegExp(r'!?\[([^\]]*)\]\([^)]*\)'), (m) => m[1]!);
  if (hasMarkdownSyntax(s)) {
    s = s.replaceAll(RegExp(r'[*_~`]+'), '');
  }
  return stripBlockPrefix(s);
}

/// `\ ` (control space) draws as a red missing-glyph box in TeX
/// engines — `\,` renders cleanly (ticket 07).
String _normalizeTex(String tex) => tex.replaceAll('\\ ', '\\, ');

/// Top-level so the per-line loop never recompiles them (Dart does not
/// cache inline RegExp literals the way it does const values).
final _setextH1Re = RegExp(r'^={2,}$');
final _allEqualsRe = RegExp(r'^[=\s]*$');

/// Is this line a table separator row (`| --- | :---: |`)? Mirrors the
/// package's `_isTableSeparator` semantics so the two never disagree.
bool _isTableSeparator(String line) {
  final t = line.trim();
  if (!t.contains('-') || !t.contains('|')) return false;
  final cells = t.split('|').where((c) => c.trim().isNotEmpty).toList();
  if (cells.isEmpty) return false;
  for (final cell in cells) {
    final c = cell.trim();
    if (c.isEmpty || !c.contains('-')) return false;
    for (final ch in c.runes) {
      if (ch != 0x2D && ch != 0x3A) return false; // '-' and ':'
    }
  }
  return true;
}

/// Pre-render normalization for LLM output shapes gpt_markdown's parser
/// rejects (plusparse follows GFM: tables can't interrupt a paragraph;
/// setext headings aren't implemented):
/// - a table glued to the preceding text line gets a blank line inserted
///   — the most common LLM table shape (`结论：\n| a | b |\n| --- |`)
/// - `Title\n=====` setext H1 becomes `# Title`
/// Fenced code blocks are tracked and never touched (inserting a line
/// inside one would corrupt the payload). One linear scan — cheap even
/// per streaming frame.
String normalizeMarkdownBlocks(String md) {
  if (!md.contains('|') && !md.contains('=')) return md;
  final lines = md.split('\n');
  final out = <String>[];
  var inFence = false;
  var changed = false;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final fenceMarker = line.trimLeft();
    if (fenceMarker.startsWith('```') || fenceMarker.startsWith('~~~')) {
      inFence = !inFence;
      out.add(line);
      continue;
    }
    if (inFence) {
      out.add(line);
      continue;
    }
    final t = line.trim();
    if (t.contains('|') &&
        i + 1 < lines.length &&
        _isTableSeparator(lines[i + 1]) &&
        out.isNotEmpty &&
        out.last.trim().isNotEmpty &&
        !out.last.contains('|')) {
      // Table glued to a paragraph line — GFM needs the blank line.
      changed = true;
      out.add('');
    } else if (_setextH1Re.hasMatch(t) &&
        out.isNotEmpty &&
        out.last.trim().isNotEmpty &&
        !_allEqualsRe.hasMatch(out.last)) {
      // Setext H1 → ATX (the package lacks setext support).
      changed = true;
      out.last = '# ${out.last.trim()}';
      continue;
    }
    out.add(line);
  }
  // Untouched input returns as-is — string identity survives for any
  // downstream caching, and the O(n) join copy is skipped.
  return changed ? out.join('\n') : md;
}

/// The shared renderer configuration. [onLinkTap] receives the href
/// verbatim (`https://…`, `/workspace/…`) — exactly what openChatLink
/// needs. Note: passing it via `onLinkTap` (NOT `inlineLinkBuilder`,
/// which runs at span-build time, not tap time). The body is pinned to
/// AppType.transcript with no per-surface size param — the surfaces
/// can't silently re-diverge (user call 2026-11-21: readers joined the
/// chat size). [styleOverlay] is the one sanctioned exception: a row
/// that mints its own text style (list tiles with a struck "done" look)
/// merges that onto the body, so a rendered row keeps its siblings'
/// metrics and state styling.
GptMarkdownConfig markdownConfig(
  BuildContext context, {
  void Function(String href)? onTapLink,
  void Function(String href)? onLongPressLink,
  ImageBuilder? imageBuilder,
  TextStyle Function(TextStyle body)? styleOverlay,
}) =>
    GptMarkdownConfig(
      onLinkTap: onTapLink == null ? null : (url, _) => onTapLink(url),
      onLinkLongPress:
          onLongPressLink == null ? null : (url, _) => onLongPressLink(url),
      imageBuilder: imageBuilder,
      latexWorkaround: _normalizeTex,
      blockComponents: markdownBlockComponents,
      // Dark steps the BODY down, not just the bold up (user call
      // 2026-11-23: +100 on the bold alone still read flat) —
      // contrast is what reads on deep-water surfaces. 375 vs 575
      // gives the bold a 200-unit landing. Light keeps bodyMedium's
      // w400. Variable families interpolate the wght axis; static
      // ones snap to their nearest face.
      style: _overlay(
          Theme.of(context).textTheme.bodyMedium?.copyWith(
                fontSize: AppType.transcript,
                height: AppTheme.zhBodyHeight(context),
                fontWeight: Theme.of(context).brightness == Brightness.dark
                    ? const FontWeight(375)
                    : null),
          styleOverlay),
    );

TextStyle? _overlay(TextStyle? base, TextStyle Function(TextStyle body)? overlay) =>
    base == null || overlay == null ? base : overlay(base);

/// The shared GptMarkdown construction — every boxed surface in this
/// file goes through here so a fork-parameter change (normalize, KaTeX
/// dollars, link/image wiring) lands once, not once per wrapper.
Widget _gptBody(GptMarkdownConfig config, String data) =>
    GptMarkdown(
      normalizeMarkdownBlocks(data),
      // The backend's math dialect is the web's @streamdown/math:
      // `$...$` inline, `$$ ... $$` block (KaTeX style).
      useDollarSignsForLatex: true,
      onLinkTap: config.onLinkTap,
      onLinkLongPress: config.onLinkLongPress,
      imageBuilder: config.imageBuilder,
      latexWorkaround: config.latexWorkaround,
      blockComponents: config.blockComponents,
      style: config.style,
    );

/// Non-scrolling markdown body — chat bubbles and reader surfaces alike
/// (article/note/flash/card bodies). One transcript step everywhere
/// (13.5, zh 1.7; user call 2026-11-21 retired the 15sp reader body), the
/// shared whisper headings on top. Paragraph rhythm needs no tier wiring:
/// the fork renders blockSpacing as an em-height span, so the root
/// TextScaler scales it with the glyphs — constant in line-height units
/// by construction.
Widget transcriptMarkdown(
  BuildContext context,
  String data, {
  void Function(String href)? onTapLink,
  void Function(String href)? onLongPressLink,
  ImageBuilder? imageBuilder,
  TextStyle Function(TextStyle body)? styleOverlay,
}) =>
    GptMarkdownTheme(
      gptThemeData: _whisperHeadingTheme(context),
      child: _gptBody(
          markdownConfig(context,
              onTapLink: onTapLink,
              onLongPressLink: onLongPressLink,
              imageBuilder: imageBuilder,
              styleOverlay: styleOverlay),
          data),
    );

/// The one markdown heading policy (user sync call 2026-11-21: readers
/// joined the chat ladder — and later that day the chat body step too, so
/// every surface now renders AppType.transcript 13.5): h1-h3 descend
/// 16/15/14 at w500, h4+ collapse to the transcript body, code blocks and
/// quotes pinned to it.
GptMarkdownThemeData _whisperHeadingTheme(BuildContext context) {
  final scheme = Theme.of(context).colorScheme;
  final f = fontLayoutScale(context);
  // Headings damped (user feedback 2026-11-19): the uniform TextScaler
  // balloons headings into banners at 大 — hierarchy should whisper, not
  // shout. `damp` pre-divides the factor (the root TextScaler
  // multiplies every fontSize afterwards); effective heading scale is
  // 1 + (f−1)/2.
  final damp = (1 + (f - 1) * 0.5) / f;
  TextStyle heading(double size, FontWeight weight, double? height) => TextStyle(
      fontSize: size * damp, fontWeight: weight, height: height, color: scheme.onSurface);
  final base = GptMarkdownTheme.of(context);
  // Code blocks default to the ambient bodyMedium (15) — a notch above
  // the transcript body — and quotes inherit the same ambient. Both get
  // pinned to the transcript step here (user call 2026-11-19: 引用/代码
  // 字号反而更大). Paragraph spacing scales via the TextScaler on its
  // own (em-height spans in the fork) — see transcriptMarkdown.
  final sheet = base.styleSheet.copyWith(
    codeBlock: (base.styleSheet.codeBlock ?? const CodeBlockStyle())
        .copyWith(fontSize: AppType.transcript),
    blockQuote: (base.styleSheet.blockQuote ?? const BlockQuoteStyle())
        .copyWith(
            textStyle: TextStyle(
                fontSize: AppType.transcript,
                height: AppTheme.zhBodyHeight(context))),
  );
  return base.copyWith(
    // Markdown headings at w500 (user ladder 2026-11-19: 700/600 black
    // slabs, bare 400 indistinguishable — Medium is the visible-but-
    // quiet landing). Hierarchy = w500 + the size ladder (16/15/14) +
    // spacing.
    h1: heading(AppType.chatH1, FontWeight.w500, 1.4),
    h2: heading(AppType.chatH2, FontWeight.w500, 1.4),
    h3: heading(AppType.chatH3, FontWeight.w500, 1.45),
    // h4-h6 stay body-sized: below h3 the ladder gives nothing and
    // chat-md almost never emits them; w500 keeps them findable.
    h4: heading(AppType.transcript, FontWeight.w500, null),
    h5: heading(AppType.transcript, FontWeight.w500, null),
    h6: heading(AppType.transcript, FontWeight.w500, null),
    styleSheet: sheet,
  );
}

/// Lazy-scrolling sliver twin for reader surfaces (KB text view, wiki
/// detail): the same dialect wiring (normalize + config + KaTeX dollars)
/// and the same whisper heading theme as the boxed variant — the factory
/// family in this file is the single chokepoint, so no surface can
/// silently skip a pass. The GptMarkdownTheme wrap around a sliver is
/// legal (the fork itself wraps slivers in Directionality). The caller
/// wraps it in a SliverPadding (the sliver takes no padding).
Widget sliverMarkdown(
  BuildContext context,
  String data, {
  void Function(String href)? onTapLink,
  void Function(String href)? onLongPressLink,
  ImageBuilder? imageBuilder,
}) =>
    GptMarkdownTheme(
      gptThemeData: _whisperHeadingTheme(context),
      child: SliverGptMarkdown(
        normalizeMarkdownBlocks(data),
        config: markdownConfig(context,
            onTapLink: onTapLink,
            onLongPressLink: onLongPressLink,
            imageBuilder: imageBuilder),
        useDollarSignsForLatex: true,
      ),
    );
