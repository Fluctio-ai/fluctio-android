import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:fluctio_android/chat/chat_controller.dart';
import 'package:fluctio_android/chat/markdown.dart';
import 'package:fluctio_android/kb/kb_models.dart';
import 'package:fluctio_android/kb/kb_repo.dart';
import 'package:fluctio_android/l10n/app_localizations.dart';
import 'package:fluctio_android/pages/kb/todo_views.dart';
import 'package:fluctio_android/theme/app_theme.dart';

/// Todo bodies render markdown (knowledge-base rows and the session todo
/// sheet share [TodoBody]); plain text keeps the bare-Text row it always
/// had.
void main() {
  Widget app(Widget child) => MaterialApp(
        theme: AppTheme.light(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('zh'),
        home: Scaffold(
          body: ListView(children: [ListTile(title: child)]),
        ),
      );

  Widget host(Widget child) => ProviderScope(child: app(child));

  Widget hostWithRepo(Widget child, KbRepo repo) => ProviderScope(
        overrides: [
          kbRepoProvider.overrideWithValue(repo),
          agentsProvider.overrideWith(_FakeAgents.new),
        ],
        child: app(child),
      );

  group('hasMarkdownSyntax', () {
    test('plain sentences answer false', () {
      for (final plain in [
        '买牛奶',
        '给张三发邮件，顺便确认周五的会议时间',
        'a | b',
        'C++ 和 C# 的区别',
        '下划线_word_ 不是强调',
        '价格是 3*4',
      ]) {
        expect(hasMarkdownSyntax(plain), isFalse, reason: plain);
      }
    });

    test('every marker the renderer would change answers true', () {
      for (final md in [
        '给 **张三** 发邮件',
        '运行 `flutter test`',
        '- 第一步\n- 第二步',
        '1. 收集\n2. 整理',
        '[文档](https://example.com)',
        '## 周报',
        '> 引用',
        '~~作废~~',
        '| a | b |\n| --- | --- |',
        '***',
      ]) {
        expect(hasMarkdownSyntax(md), isTrue, reason: md);
      }
    });
  });

  group('stripMarkdownInline', () {
    test('plain text passes through untouched', () {
      for (final plain in [
        '买牛奶',
        '给张三发邮件，顺便确认周五的会议时间',
        '价格是 3*4',
        '下划线_word_ 不是强调',
      ]) {
        expect(stripMarkdownInline(plain), plain, reason: plain);
      }
    });

    test('markers strip down to their content', () {
      expect(stripMarkdownInline('给 **张三** 发邮件'), '给 张三 发邮件');
      expect(stripMarkdownInline('运行 `flutter test`'), '运行 flutter test');
      expect(stripMarkdownInline('[文档](https://example.com)'), '文档');
      expect(stripMarkdownInline('## 周报'), '周报');
      expect(stripMarkdownInline('- 第一步'), '第一步');
      expect(stripMarkdownInline('- [ ] 买牛奶'), '买牛奶');
      expect(stripMarkdownInline('1. 收集'), '收集');
      expect(stripMarkdownInline('> 引用'), '引用');
      expect(stripMarkdownInline('~~作废~~'), '作废');
    });

    test('marker runs drop even when unpaired (deriveTitle-clipped titles)', () {
      // Titles are backend-clipped at ~50 bytes, so a `**…**` pair is
      // routinely cut in half — the orphan must not stay visible.
      expect(stripMarkdownInline('**没闭合'), '没闭合');
      expect(stripMarkdownInline('**为下周的外拍准备设备清单，包括镜头和三脚…'),
          '为下周的外拍准备设备清单，包括镜头和三脚…');
      expect(stripMarkdownInline('整理发票并提交报销**'), '整理发票并提交报销');
      expect(stripMarkdownInline('**A** 和 **B'), 'A 和 B');
      expect(stripMarkdownInline('***加粗斜体***'), '加粗斜体');
    });
  });

  testWidgets('a plain todo stays a bare Text', (tester) async {
    await tester.pumpWidget(host(const TodoBody(text: '买牛奶')));
    await tester.pumpAndSettle();
    expect(find.text('买牛奶'), findsOneWidget);
    expect(find.byType(GptMarkdown), findsNothing);
  });

  testWidgets('a markdown todo renders through the transcript pipeline', (tester) async {
    await tester.pumpWidget(host(const TodoBody(text: '给 **张三** 发邮件')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(GptMarkdown), findsOneWidget);
    // The markers are gone — bold is a style now, not two asterisks.
    expect(find.textContaining('**', findRichText: true), findsNothing);
  });

  testWidgets('a list body renders as a list', (tester) async {
    await tester.pumpWidget(host(const TodoBody(text: '- 第一步\n- 第二步')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(GptMarkdown), findsOneWidget);
    expect(find.textContaining('- 第一步', findRichText: true), findsNothing);
  });

  testWidgets('a done todo fades and keeps the struck look', (tester) async {
    const struck = TextStyle(
      decoration: TextDecoration.lineThrough,
      color: Color(0xFF757575),
    );
    await tester.pumpWidget(
        host(const TodoBody(text: '已完成 **的事项**', style: struck)));
    await tester.pumpAndSettle();
    expect(find.byType(GptMarkdown), findsOneWidget);
    expect(
        find.ancestor(of: find.byType(GptMarkdown), matching: find.byType(Opacity)),
        findsOneWidget);
  });

  testWidgets('a passed style sizes the rendered body like its plain siblings', (tester) async {
    // The session todo sheet sets bodyMedium on its rows; a rendered row
    // must not fall back to the transcript step beside them.
    const style = TextStyle(fontSize: 15, height: 1.5);
    await tester.pumpWidget(host(const TodoBody(text: '**重点** 提醒', style: style)));
    await tester.pumpAndSettle();
    final config =
        tester.widget<GptMarkdown>(find.byType(GptMarkdown)).style!;
    expect(config.fontSize, 15);
    expect(config.height, 1.5);
  });

  testWidgets('TodoFullTitle (gantt/day-sheet rows) renders inline markdown', (tester) async {
    const todo = KbSource(id: 't1', type: 'todo', title: '**重点** 任务');
    await tester.pumpWidget(host(const TodoFullTitle(todo: todo)));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    // Compact rows use the inline parser, not the block pipeline.
    expect(find.byType(GptMarkdown), findsNothing);
    expect(find.textContaining('**', findRichText: true), findsNothing);
  });

  testWidgets('UndatedStrip honours the label override (list archives)', (tester) async {
    const todos = [KbSource(id: 't1', type: 'todo', status: 'done', title: '已办的事')];
    await tester.pumpWidget(host(UndatedStrip(items: todos, label: '已完成', onOpen: (_) {})));
    await tester.pumpAndSettle();
    expect(find.text('已完成 (1)'), findsOneWidget);
    // Collapsed by default — the rows stay hidden until expanded.
    expect(find.text('已办的事'), findsNothing);
  });

  testWidgets('compact rows preview only the first markdown line', (tester) async {
    const todo = KbSource(id: 't1', type: 'todo', title: '**重点** 任务', totalChars: 40);
    await tester.pumpWidget(hostWithRepo(
      const TodoFullTitle(todo: todo),
      _FakeKbRepo('**重点** 任务\n- 详细步骤一\n- 详细步骤二'),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(GptMarkdown), findsNothing);
    expect(find.textContaining('**', findRichText: true), findsNothing);
    expect(find.textContaining('详细步骤', findRichText: true), findsNothing);
    // Align-left mark signals there is more detail behind the preview.
    expect(find.byIcon(LucideIcons.alignLeft), findsOneWidget);
  });

  testWidgets('showTodoDetailSheet renders the complete body and routes edit', (tester) async {
    const todo = KbSource(
        id: 't1', type: 'todo', title: '第一行', status: 'pending', totalChars: 40);
    KbSource? edited;
    await tester.pumpWidget(hostWithRepo(
      const SizedBox.shrink(),
      _FakeKbRepo('第一行\n\n- 详细步骤一\n- 详细步骤二'),
    ));
    showTodoDetailSheet(
      tester.element(find.byType(SizedBox)),
      agentId: 'a1',
      todo: todo,
      onEdit: (t) => edited = t,
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(GptMarkdown), findsOneWidget);
    expect(find.textContaining('详细步骤一', findRichText: true), findsOneWidget);
    expect(find.textContaining('详细步骤二', findRichText: true), findsOneWidget);
    expect(find.text('待执行'), findsOneWidget);
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    expect(edited?.id, 't1');
  });
}

class _FakeKbRepo extends KbRepo {
  _FakeKbRepo(this.full) : super(Dio());
  final String full;

  @override
  Future<String> fullText(String agentId, String sourceId) async => full;
}

class _FakeAgents extends AgentsController {
  @override
  AgentsState build() => const AgentsState(selectedId: 'a1');
}
