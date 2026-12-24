import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gpt_markdown/custom_widgets/bidi_rich_text.dart';
import 'package:gpt_markdown/gpt_markdown.dart';

import 'package:fluctio_android/chat/inline_markdown.dart';
import 'package:fluctio_android/chat/markdown.dart';
import 'package:fluctio_android/kb/kb_models.dart';
import 'package:fluctio_android/l10n/app_localizations.dart';
import 'package:fluctio_android/pages/kb/notes_page.dart';
import 'package:fluctio_android/theme/app_theme.dart';

/// Web parity for commit 25b281d (parse markdown in compact todo, notes
/// and cards previews): block prefixes peel without touching inline
/// markup, splitMarkdownTitle splits subject/details, note snippets drop
/// fences, and InlineMarkdown renders emphasis/code/headings/links in a
/// single paragraph without block layout.
void main() {
  group('stripBlockPrefix', () {
    test('peels block markers and keeps inline emphasis/code/links', () {
      expect(stripBlockPrefix('## **周报** `v2`'), '**周报** `v2`');
      expect(stripBlockPrefix('- [ ] 买 **牛奶**'), '买 **牛奶**');
      expect(stripBlockPrefix('1. 收集'), '收集');
      expect(stripBlockPrefix('> 引用 [文档](https://example.com)'),
          '引用 [文档](https://example.com)');
      expect(stripBlockPrefix('| a | b |'), 'a | b |');
      expect(stripBlockPrefix('[~] 待定'), '待定');
      expect(stripBlockPrefix('> - # 嵌套'), '嵌套');
      expect(stripBlockPrefix('价格是 3*4'), '价格是 3*4');
    });
  });

  group('splitMarkdownTitle', () {
    test('first non-empty line is the subject, rest is the detail', () {
      final r = splitMarkdownTitle('\n\n## **发布** 清单\n\n- 检查\n- 上传');
      expect(r.title, '**发布** 清单');
      expect(r.details, '- 检查\n- 上传');
    });

    test('strips block prefix on the subject and handles CRLF', () {
      final r = splitMarkdownTitle('- [x] 已办\r\n详情');
      expect(r.title, '已办');
      expect(r.details, '详情');
    });

    test('empty body yields empty subject and detail', () {
      final r = splitMarkdownTitle('  \n ');
      expect(r.title, '');
      expect(r.details, '');
    });
  });

  group('noteTitle / noteSnippet', () {
    test('derived title keeps inline markdown; snippet skips title line', () {
      const note = KbNote(
        id: 'n1',
        title: '',
        contentMd: '# **想法**\n> 第一句 `代码`\n- 第二句 [链接](https://example.com)',
      );
      expect(noteTitle(note, '未命名'), '**想法**');
      expect(noteSnippet(note), '第一句 `代码` 第二句 [链接](https://example.com)');
    });

    test('explicit title starts the snippet at line one', () {
      const note = KbNote(id: 'n2', title: '标题', contentMd: '第一行\n第二行');
      expect(noteTitle(note, '未命名'), '标题');
      expect(noteSnippet(note), '第一行 第二行');
    });

    test('code fences (whiteboard JSON) are dropped from the snippet', () {
      const note = KbNote(
        id: 'n3',
        title: '',
        contentMd: '## 白板\n```json\n{"nodes": []}\n```\n说明文字',
      );
      expect(noteSnippet(note), '说明文字');
    });

    test('long snippets cap at 160 chars without dangling markup', () {
      final note = KbNote(
        id: 'n4',
        title: 't',
        contentMd: '${'字' * 200}**',
      );
      final snippet = noteSnippet(note);
      expect(snippet.length, equals(160));
      expect(snippet.endsWith('*'), isFalse);
    });
  });

  Widget host(Widget child) => ProviderScope(
        child: MaterialApp(
          theme: AppTheme.light(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: ListView(children: [ListTile(title: child)])),
        ),
      );

  group('InlineMarkdown', () {
    testWidgets('plain text stays a bare Text', (tester) async {
      await tester.pumpWidget(host(const InlineMarkdown(text: '买牛奶')));
      await tester.pumpAndSettle();
      expect(find.byType(Text), findsOneWidget);
      expect(find.byType(BidiRichText), findsNothing);
      expect(find.text('买牛奶'), findsOneWidget);
    });

    testWidgets('emphasis and code render as one paragraph', (tester) async {
      await tester.pumpWidget(
          host(const InlineMarkdown(text: '给 **张三** 发 `flutter test`')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(BidiRichText), findsOneWidget);
      expect(find.byType(GptMarkdown), findsNothing);
      expect(find.textContaining('**', findRichText: true), findsNothing);
      expect(find.textContaining('`', findRichText: true), findsNothing);
      expect(find.textContaining('flutter test', findRichText: true), findsOneWidget);
    });

    testWidgets('leading heading marker becomes bold, not a raw hash', (tester) async {
      await tester.pumpWidget(host(const InlineMarkdown(text: '## 周报')));
      await tester.pumpAndSettle();
      expect(find.textContaining('#', findRichText: true), findsNothing);
      expect(find.textContaining('周报', findRichText: true), findsOneWidget);
    });

    testWidgets('image collapses to alt text', (tester) async {
      await tester.pumpWidget(
          host(const InlineMarkdown(text: '![封面](https://example.com/a.png)')));
      await tester.pumpAndSettle();
      expect(find.text('封面'), findsOneWidget);
    });

    testWidgets('links parse to a tappable span without raw markers', (tester) async {
      await tester.pumpWidget(
          host(const InlineMarkdown(text: '看 [文档](https://example.com)')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('](', findRichText: true), findsNothing);
      expect(find.textContaining('文档', findRichText: true), findsOneWidget);
    });

    testWidgets('single * and _ stay literal in plain text', (tester) async {
      await tester.pumpWidget(host(const InlineMarkdown(text: '价格是 3*4，下划线_word_')));
      await tester.pumpAndSettle();
      expect(find.text('价格是 3*4，下划线_word_'), findsOneWidget);
    });
  });
}
