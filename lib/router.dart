import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'auth/auth_controller.dart';
import 'auth/auth_state.dart';
import 'pages/app_shell.dart';
import 'pages/boot_page.dart';
import 'pages/chat/chat_page.dart';
import 'pages/kb/article_detail_page.dart';
import 'pages/kb/articles_page.dart';
import 'pages/kb/bookmarks_page.dart';
import 'pages/kb/card_review_page.dart';
import 'pages/kb/cards_page.dart';
import 'pages/kb/diary_page.dart';
import 'pages/kb/flash_page.dart';
import 'pages/kb/notes_page.dart';
import 'pages/kb/todos_page.dart';
import 'pages/profile_page.dart';
import 'pages/research/research_detail_page.dart';
import 'pages/research/research_list_page.dart';
import 'pages/session_list_page.dart';
import 'pages/setup_page.dart';
import 'pages/share_target_page.dart';
import 'pages/wiki/wiki_graph_page.dart';
import 'pages/wiki/wiki_home_page.dart';
import 'pages/wiki/wiki_page_detail.dart';

/// Page-route observer — ChatPage subscribes as RouteAware so a pop
/// back onto the chat surface (from todos / wiki / any pushed page)
/// can re-anchor the live connection (contract §4 reconnect). Registered
/// on the SHELL navigator (all app pages live inside the ShellRoute).
final routeObserver = RouteObserver<PageRoute<void>>();

/// Web-parity navigation: no bottom bar — the chat surface IS the app
/// root (the mobile take on `/agents/<id>/chat/`, reopening the last
/// session on cold start), everything
/// else is reached from the drawer (knowledge entries, projects, chat
/// history) or pushed from there (wiki / research / settings). The
/// redirect gates everything on the auth state machine; `/setup`
/// (address + login) sits outside.
final routerProvider = Provider<GoRouter>((ref) {
  // GoRouter wants a Listenable; bridge auth-state changes into it.
  final refresh = ValueNotifier(0);
  ref.listen(authControllerProvider, (_, _) => refresh.value++);
  ref.onDispose(refresh.dispose);

  return GoRouter(
    refreshListenable: refresh,
    redirect: (context, state) {
      final auth = ref.read(authControllerProvider);
      final onSetup = state.matchedLocation == '/setup';
      final onBoot = state.matchedLocation == '/boot';
      switch (auth.status) {
        case AuthStatus.loading:
          if (onBoot) return null;
          // Park on /boot, carrying whatever route was requested (share
          // intents, notification deep links) so it resumes after restore.
          final next = state.uri.toString();
          return next == '/'
              ? '/boot'
              : '/boot?next=${Uri.encodeComponent(next)}';
        case AuthStatus.loggedIn:
          if (onBoot) {
            final next = state.uri.queryParameters['next'];
            return next != null && next.startsWith('/') ? next : '/';
          }
          return onSetup ? '/' : null;
        case AuthStatus.needSetup:
        case AuthStatus.loggedOut:
          return onSetup ? null : '/setup';
      }
    },
    routes: [
      // Boot gate: the only route outside the shell. The redirect parks
      // here until restore() resolves the auth state.
      GoRoute(path: '/boot', builder: (_, _) => const BootPage()),
      // One shell around every route: on wide layouts it embeds the
      // permanent sidebar (web AppShell parity); on phones it passes the
      // page through untouched. The route observer moves here — the
      // shell's Navigator is the one these pages live on now.
      ShellRoute(
        observers: [routeObserver],
        builder: (context, state, child) =>
            AppShell(path: state.matchedLocation, child: child),
        routes: [
      GoRoute(path: '/setup', builder: (_, _) => const SetupPage()),
      GoRoute(path: '/', builder: (_, _) => const ChatPage()),
      // ?seq=N deep-links into the transcript (diary segment chips).
      GoRoute(
        path: '/c/:sid',
        builder: (_, state) => ChatPage(
          openSid: state.pathParameters['sid'] ?? '',
          jumpSeq: int.tryParse(state.uri.queryParameters['seq'] ?? ''),
        ),
      ),
      // Full conversation list — the drawer's "see all chats" target
      // (web /agents/<id>/chats). ?tab=background lands on the
      // background-tasks tab (the drawer's background "see all" row).
      GoRoute(
        path: '/chats',
        builder: (_, state) => SessionListPage(
          initialBackground: state.uri.queryParameters['tab'] == 'background',
        ),
      ),
      // /kb is a GROUPING route only (no page): going to /kb/articles,
      // /kb/diary, … must leave the nested KB view alone on the inner
      // navigator's stack — the old /kb page double-stacked Articles
      // under every KB view, so back popped to an unrelated KB page
      // instead of revealing the drawer. The bare /kb location keeps
      // its old meaning (the articles view).
      GoRoute(
          path: '/kb',
          redirect: (_, state) =>
              state.uri.path == '/kb' ? '/kb/articles' : null,
          routes: [
        GoRoute(path: 'articles', builder: (_, _) => const KbArticlesPage(), routes: [
          GoRoute(
            path: ':sid',
            builder: (_, state) => KbArticleDetailPage(
              sourceId: state.pathParameters['sid'] ?? '',
              title: state.uri.queryParameters['title'] ?? '',
            ),
          ),
        ]),
        GoRoute(path: 'flash', builder: (_, _) => const KbFlashPage()),
        GoRoute(path: 'todos', builder: (_, _) => const KbTodosPage()),
        GoRoute(path: 'bookmarks', builder: (_, _) => const KbBookmarksPage()),
        GoRoute(path: 'cards', builder: (_, _) => const KbCardsPage(), routes: [
          GoRoute(path: 'review', builder: (_, _) => const KbCardReviewPage()),
        ]),
        GoRoute(path: 'notes', builder: (_, _) => const KbNotesPage()),
        // ?date= opens that diary day directly (card-source jumps).
        GoRoute(
          path: 'diary',
          builder: (_, state) =>
              KbDiaryPage(initialDate: state.uri.queryParameters['date']),
        ),
      ]),
      // Native wiki module (list tabs → preview → graph).
      GoRoute(path: '/wiki', builder: (_, _) => const WikiHomePage(), routes: [
        GoRoute(
          path: 'graph',
          builder: (_, state) =>
              WikiGraphPage(focusId: state.uri.queryParameters['focus']),
        ),
        GoRoute(
          path: 'page/:pid',
          builder: (_, state) =>
              WikiPageDetail(pageId: state.pathParameters['pid'] ?? ''),
        ),
      ]),
      GoRoute(path: '/research', builder: (_, _) => const ResearchListPage(), routes: [
        GoRoute(
          path: ':rid',
          builder: (_, state) =>
              ResearchDetailPage(rid: state.pathParameters['rid'] ?? ''),
        ),
      ]),
      // Inbound-share destination picker (pushed; back = cancel).
      GoRoute(
          path: '/share-target', builder: (_, _) => const ShareTargetPage()),
      GoRoute(path: '/me', builder: (_, _) => const ProfilePage()),
        ],
      ),
    ],
  );
});
