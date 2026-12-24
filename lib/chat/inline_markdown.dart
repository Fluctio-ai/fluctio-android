import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gpt_markdown/custom_widgets/bidi_rich_text.dart';
import 'package:gpt_markdown/gpt_markdown.dart';

import '../files/file_preview.dart';
import 'markdown.dart';

/// Compact list rows, chips and one-line previews: parses INLINE markdown
/// (emphasis, code, links) into one [BidiRichText] paragraph so the row's
/// height, ellipsis and font tier stay intact — no block layout, no line
/// breaks. Mirrors the web's InlineMarkdown component.
///
/// Block wrappers flatten (headings become bold, leading block markers are
/// peeled by [stripBlockPrefix]), images collapse to alt text, and links
/// route through the shared [openChatLink] handler instead of triggering
/// the surrounding row's tap.
class InlineMarkdown extends ConsumerWidget {
  const InlineMarkdown({
    super.key,
    required this.text,
    this.maxLines = 1,
    this.style,
    this.textAlign,
    this.textScaler,
  });

  final String text;
  final int? maxLines;
  final TextStyle? style;
  final TextAlign? textAlign;
  final TextScaler? textScaler;

  // Images collapse to alt text in one-line rows (web INLINE_MD_COMPONENTS).
  static final RegExp _imageRe = RegExp(r'!\[([^\]]*)\]\([^)]*\)');
  static final RegExp _headingRe = RegExp(r'^\s{0,3}#{1,6}\s+');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    var source = text.replaceAllMapped(_imageRe, (m) => m[1] ?? '');
    final heading = _headingRe.hasMatch(source);
    // Flatten lines so a stray newline can't smuggle block layout into a row.
    final flat = source
        .split(RegExp(r'\r?\n'))
        .map(stripBlockPrefix)
        .where((l) => l.isNotEmpty)
        .join(' ');
    final base = DefaultTextStyle.of(context).style;
    final resolvedStyle = style == null ? base : base.merge(style);
    final scaler = textScaler ?? MediaQuery.textScalerOf(context);
    final align = textAlign ?? TextAlign.start;
    if (flat.isEmpty) return const SizedBox.shrink();

    // Most rows are plain text: skip the span pipeline entirely.
    if (!heading && !hasMarkdownSyntax(flat)) {
      return Text(
        flat,
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
        textAlign: align,
        textScaler: scaler,
        style: resolvedStyle,
      );
    }

    final config = GptMarkdownConfig(
      onLinkTap: (url, _) => openChatLink(context, ref, url),
      style: resolvedStyle,
    );
    final spans = PlusparseRenderer.render(context, flat, config, inlineOnly: true);
    final tree = heading
        ? TextSpan(
            style: resolvedStyle.copyWith(fontWeight: FontWeight.w600),
            children: spans,
          )
        : TextSpan(style: resolvedStyle, children: spans);
    return BidiRichText(
      text: tree,
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
      textAlign: align,
      textScaler: scaler,
    );
  }
}
