import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:go_router/go_router.dart';

import '../chat/chat_controller.dart';
import '../chat/chat_repo.dart';
import '../chat/models.dart';
import '../l10n/app_localizations.dart';
import '../ui/form_editor_page.dart';
import '../ui/dialogs.dart';
import '../ui/load_states.dart';
import '../ui/row_actions_menu.dart';
import '../ui/settings_list.dart';
import '../ui/shell_drawer.dart';
import '../util/app_toast.dart';
import '../theme/app_theme.dart';
import '../theme/tokens.dart';
import '../ui/breakpoints.dart';
import 'chat/chat_image.dart';
import 'chat/panels.dart';

/// Drawer mirroring the web agent sidebar (app-sidebar.tsx): agent
/// header, 智能体 group (new chat), 工具 tile grid, expandable
/// 项目 with their child chats, 对话 (loose chats) with a see-all link,
/// and 设置 in the footer. One navigation surface instead of the old
/// bottom tab bar.
///
/// Hosted by the AppShell on phones (side-by-side dock, 85% width —
/// shellDrawerProvider owns the open state) and as the permanent left
/// sidebar on wide layouts (web app-shell parity). The host provides
/// the Material ground; this is pure content.
class AppDrawer extends ConsumerStatefulWidget {
  const AppDrawer({super.key});

  /// The drawer gesture zone every surface shares. Narrow left-edge
  /// strip (2026-11-19, supersedes both the quarter-width ticket 13 zone
  /// AND the 2026-11-11 full-width request): the arena recognizer for a
  /// full-width zone out-ranks EVERY inner horizontal scroller in the
  /// hit path — markdown tables and code blocks lost their horizontal
  /// swipe app-wide. Fast flings anywhere still open the drawer via
  /// `DrawerFling` (raw pointer, outside the arena); this strip keeps
  /// slow edge drags working clear of the system back strip. Hosted by
  /// the AppShell now, same geometry.
  static const double edgeDragWidth = 36.0;

  @override
  ConsumerState<AppDrawer> createState() => _AppDrawerState();
}

class _AppDrawerState extends ConsumerState<AppDrawer> {
  static const _sectionLabelPadding = EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.md, AppSpace.sm, AppSpace.xs);

  final Set<String> _expandedProjects = {};

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final agents = ref.watch(agentsProvider);
    final agent = agents.selected;
    final sessions = ref.watch(sessionsProvider);
    final projects = agent == null ? null : ref.watch(projectsProvider(agent.id));

    // Background cron chats (the internal "heartbeat" channel) live in
    // their own group below Chats instead of mixing in — display-only
    // grouping, hidden entirely while the agent has none (web
    // NavHeartbeat, nav-projects.tsx). Project chats still nest under
    // their project regardless of channel.
    final all = sessions.value ?? const <ChatSessionInfo>[];
    final loose =
        all.where((s) => s.projectId.isEmpty && !s.isHeartbeat).toList();
    final background =
        all.where((s) => s.projectId.isEmpty && s.isHeartbeat).toList();
    final byProject = <String, List<ChatSessionInfo>>{};
    for (final s in all) {
      if (s.projectId.isEmpty) continue;
      byProject.putIfAbsent(s.projectId, () => []).add(s);
    }

    final body = SafeArea(
      right: false,
      child: Column(
          children: [
            _AgentHeader(agent: agent),
            Divider(height: 1, color: theme.colorScheme.outlineVariant),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.only(bottom: AppSpace.sm),
                children: [
                  SectionHeader(l.drawerGroupAgent, padding: _sectionLabelPadding),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(AppSpace.md, AppSpace.xs, AppSpace.md, AppSpace.xs),
                    // Full-width tile — the shortcuts live in the tools
                    // grid below (user layout request).
                    child: _ActionTile(
                      icon: LucideIcons.plus,
                      label: l.chatNew,
                      onTap: () => _newChat(context),
                    ),
                  ),
                  SectionHeader(l.navTools, padding: _sectionLabelPadding),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: AppSpace.md),
                    child: _KbGrid(onTapNamed: _openKb),
                  ),
                  SectionHeader(l.navProjects, action: l.newProject, onAction: () => _createProject(context), padding: _sectionLabelPadding),
                  ...?projects?.when(
                    data: (list) => [
                      if (list.isEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.xs, AppSpace.lg, AppSpace.xs),
                      child: Text(l.noProjects,
                              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline)),
                        ),
                      for (final p in list)
                        _ProjectRow(
                          project: p,
                          expanded: _expandedProjects.contains(p.id),
                          onToggle: () => setState(() => _expandedProjects.contains(p.id)
                              ? _expandedProjects.remove(p.id)
                              : _expandedProjects.add(p.id)),
                          sessions: byProject[p.id] ?? const [],
                          onOpenSession: (sid) => _openSession(context, sid),
                          onNewChatInProject: () => _newChatInProject(context, p.id),
                          onEdit: () => _editProject(context, p),
                          onDelete: () => _deleteProject(context, p),
                          onTogglePin: () => _toggleProjectPin(context, p),
                        ),
                    ],
                    loading: () => const [Padding(padding: EdgeInsets.symmetric(horizontal: AppSpace.lg), child: SkeletonList(itemCount: 3))],
                    error: (_, _) => const [SizedBox.shrink()],
                  ),
                  SectionHeader(l.drawerChats, padding: _sectionLabelPadding),
                  if (loose.isEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.xs, AppSpace.lg, AppSpace.xs),
                      child: Text(l.chatNoSessions,
                          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline)),
                    ),
                  for (final s in loose.take(10)) _sessionRow(s),
                  // Always visible (not only past the 10-row fold): the
                  // full page is also where chat search lives.
                  // Session-row rhythm (user feedback 2026-11-23): the M3
                  // ListTile defaults (minLeadingWidth 40 + title gap 16)
                  // floated the ⋯ icon ~38px from the text — pin the
                  // leading box to the glyph and close the gap like the
                  // chevron rows above.
                  ListTile(
                    dense: true,
                    contentPadding:
                        const EdgeInsets.fromLTRB(AppSpace.md, 0, AppSpace.md, 0),
                    minLeadingWidth: 16,
                    horizontalTitleGap: AppSpace.xs,
                    leading: Icon(LucideIcons.ellipsis,
                        size: 16, color: theme.colorScheme.outline),
                    title: Text(l.seeAllChats),
                    onTap: () {
                      _closeBeforeNav();
                      // Replacement, not push: the chat↔list lap (chat →
                      // drawer → list → open chat) must not grow the
                      // stack by two live ChatPages per lap — each pushed
                      // page fully rebuilds on every streaming delta.
                      // A top-level swap (go) also keeps back = drawer,
                      // not the page the drawer was opened over.
                      context.go('/chats');
                    },
                  ),
                  // Background tasks group (web NavHeartbeat): same 10-row
                  // fold as Chats, the trailing "see all" row deep-links
                  // into the full list's background tab.
                  if (background.isNotEmpty) ...[
                    SectionHeader(l.drawerGroupBackgroundTasks,
                        padding: _sectionLabelPadding),
                    for (final s in background.take(10)) _sessionRow(s),
                    if (background.length > 10)
                      ListTile(
                        dense: true,
                        contentPadding:
                            const EdgeInsets.fromLTRB(AppSpace.md, 0, AppSpace.md, 0),
                        minLeadingWidth: 16,
                        horizontalTitleGap: AppSpace.xs,
                        leading: Icon(LucideIcons.ellipsis,
                            size: 16, color: theme.colorScheme.outline),
                        title: Text(l.seeAllChats),
                        onTap: () {
                          _closeBeforeNav();
                          context.go('/chats?tab=background');
                        },
                      ),
                  ],
                ],
              ),
            ),
            Divider(height: 1, color: theme.colorScheme.outlineVariant),
            ListTile(
              dense: true,
              leading: const Icon(LucideIcons.settings, size: 20),
              title: Text(l.navSettings),
              onTap: () {
                _closeBeforeNav();
                // Settings is a drawer-level page: back reveals the
                // drawer, same as every other top-level entry.
                context.go('/me');
              },
            ),
          ],
        ),
    );
    return body;
  }

  /// Phone layouts close the shell drawer before navigating — the next
  /// page should slide in beside a closed dock. The wide permanent
  /// sidebar has nothing to close.
  void _closeBeforeNav() {
    if (!hasPermanentSidebar(context)) {
      ref.read(shellDrawerProvider.notifier).close();
    }
  }

  void _openKb(BuildContext context, String route) {
    _closeBeforeNav();
    // Top-level pages REPLACE the route stack: back from a drawer page
    // reveals the drawer, never the unrelated page it was opened over.
    // Depth is by hierarchy (drawer → level 1 → pushed detail), not by
    // whatever the navigation history happened to be.
    context.go(route);
  }

  Future<void> _newChat(BuildContext context) async {
    _closeBeforeNav();
    final sid = await ref.read(chatStoreProvider.notifier).newChat();
    if (sid.isNotEmpty && context.mounted) {
      context.go('/c/${Uri.encodeComponent(sid)}');
    }
  }

  Future<void> _newChatInProject(BuildContext context, String projectId) async {
    _closeBeforeNav();
    final sid = await ref.read(chatStoreProvider.notifier).newChatInProject(projectId);
    if (sid.isNotEmpty && context.mounted) {
      context.go('/c/${Uri.encodeComponent(sid)}');
    }
  }

  void _openSession(BuildContext context, String sid) {
    final agentId = ref.read(agentsProvider).selectedId;
    if (agentId == null) return;
    _closeBeforeNav();
    ref.read(chatStoreProvider.notifier).openSession(agentId, sid);
    context.go('/c/${Uri.encodeComponent(sid)}');
  }

  /// Session row wired for the drawer: opens on tap, highlights when it
  /// is the open conversation.
  Widget _sessionRow(ChatSessionInfo s) {
    final agentId = ref.read(agentsProvider).selectedId;
    return SessionTile(
      session: s,
      selected: ref.watch(chatStoreProvider.select((st) => st.activeKey)) ==
          (agentId == null ? null : '$agentId|${s.id}'),
      onTap: () => _openSession(context, s.id),
    );
  }

  Future<void> _createProject(BuildContext context) async {
    final l = AppLocalizations.of(context)!;
    final fields = await _projectDialog(context, title: l.newProject);
    if (fields == null || fields.$1.trim().isEmpty) return;
    try {
      final agentId = ref.read(agentsProvider).selectedId!;
      await ref.read(chatRepoProvider).createProject(agentId, fields.$1.trim(),
          description: fields.$2.trim());
      ref.invalidate(projectsProvider(agentId));
    } catch (e) {
      if (context.mounted) _showError(context, e);
    }
  }

  Future<void> _editProject(BuildContext context, ProjectInfo project) async {
    final l = AppLocalizations.of(context)!;
    final fields = await _projectDialog(context,
        title: l.editProject, initialName: project.name, initialDescription: project.description);
    if (fields == null || fields.$1.trim().isEmpty) return;
    try {
      final agentId = ref.read(agentsProvider).selectedId!;
      await ref.read(chatRepoProvider)
          .updateProject(agentId, project.id, name: fields.$1.trim(), description: fields.$2.trim());
      ref.invalidate(projectsProvider(agentId));
    } catch (e) {
      if (context.mounted) _showError(context, e);
    }
  }

  /// Project pin toggle — pin-only PATCH (single-column server UPDATE,
  /// no updatedAt bump), then invalidate so the list re-renders in server
  /// order (pinned first). Mirrors the web project-row pin flow.
  Future<void> _toggleProjectPin(BuildContext context, ProjectInfo project) async {
    final agentId = ref.read(agentsProvider).selectedId;
    if (agentId == null) return;
    try {
      await ref
          .read(chatRepoProvider)
          .setProjectPinned(agentId, project.id, !project.pinned);
      ref.invalidate(projectsProvider(agentId));
    } catch (e) {
      if (context.mounted) _showError(context, e);
    }
  }

  Future<void> _deleteProject(BuildContext context, ProjectInfo project) async {
    final l = AppLocalizations.of(context)!;
    final yes = await confirmDialog(
      context,
      title: l.deleteProjectTitle,
      content: l.deleteProjectConfirm(project.name),
      confirmLabel: l.deleteProject,
      destructive: true,
    );
    if (yes != true) return;
    try {
      final agentId = ref.read(agentsProvider).selectedId!;
      final blocked = await ref.read(chatRepoProvider).deleteProject(agentId, project.id);
      if (blocked > 0 && context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(l.projectDeleteBlocked(blocked))));
        return;
      }
      ref.invalidate(projectsProvider(agentId));
    } catch (e) {
      if (context.mounted) _showError(context, e);
    }
  }

  // Notifications land as snackbars through the drawer's Scaffold context
  // only after the drawer itself closed, so go through the root messenger.
  void _showError(BuildContext context, Object e) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.toString())));
  }

  /// Name + description dialog; null = cancelled.
  Future<(String, String)?> _projectDialog(
    BuildContext context, {
    required String title,
    String initialName = '',
    String initialDescription = '',
  }) {
    final l = AppLocalizations.of(context)!;
    // Full-page editor — same surface as the KB edits; the pop result
    // keeps the caller contract (null = cancelled).
    return Navigator.of(context).push<(String, String)>(MaterialPageRoute(
      builder: (_) => FormEditorPage<(String, String)>(
        heading: title,
        fields: [
          EditorField(label: l.projectNameLabel, initial: initialName, autofocus: true),
          EditorField(label: l.projectDescriptionLabel, initial: initialDescription, maxLines: 5),
        ],
        canSave: (v) => v[0].trim().isNotEmpty,
        onSave: (v) async => (v[0].trim(), v[1].trim()),
      ),
    ));
  }
}

class _AgentHeader extends ConsumerWidget {
  const _AgentHeader({required this.agent});

  final AgentInfo? agent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final agents = ref.watch(agentsProvider);
    // Agent switching lives here (user preference) — the chat app bar
    // shows the session title instead.
    return PopupMenuButton<String>(
      initialValue: agent?.id,
      onSelected: (id) => ref.read(agentsProvider.notifier).select(id),
      enabled: agents.agents.length > 1,
      itemBuilder: (_) => [
        for (final a in agents.agents)
          PopupMenuItem(value: a.id, child: Text(a.name, overflow: TextOverflow.ellipsis)),
      ],
      child: Padding(
        padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.lg, AppSpace.lg, AppSpace.md),
        child: Row(
          children: [
            const AgentAvatar(size: 44),
            const SizedBox(width: AppSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Transcript-size + weight, same as the chat header —
                  // the drawer is the chat's sibling surface.
                  Text(agent?.name ?? '',
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                          fontSize: AppType.transcript, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 2),
                  Text(agent?.model.isEmpty == false ? agent!.model : '',
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: AppTheme.chatMetaStyle(theme.colorScheme)),
                ],
              ),
            ),
            if (agents.agents.length > 1)
              Icon(LucideIcons.chevronsUpDown, size: 16, color: theme.colorScheme.outline),
          ],
        ),
      ),
    );
  }
}

class _ActionTile extends StatelessWidget {
  const _ActionTile({required this.icon, required this.label, required this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: AppRadius.controlBorder,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: AppSpace.md),
        decoration: BoxDecoration(
          borderRadius: AppRadius.controlBorder,
          border: Border.all(color: theme.colorScheme.outlineVariant),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 18, color: theme.colorScheme.primary),
            const SizedBox(height: 6),
            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.labelMedium),
          ],
        ),
      ),
    );
  }
}

/// Tools 3-column tile grid — the drawer take on the web NavKnowledge
/// grid (nav-knowledge.tsx) plus the research entry: one entry per view,
/// no intermediate hub page.
class _KbGrid extends StatelessWidget {
  const _KbGrid({required this.onTapNamed});

  /// route name: 'articles' / 'notes' / … ; empty string signals coming
  /// soon.
  final void Function(BuildContext context, String route) onTapNamed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l = AppLocalizations.of(context)!;
    final entries = <(String, IconData, String)>[
      (l.kbArticles, LucideIcons.fileText, '/kb/articles'),
      (l.kbNotes, LucideIcons.stickyNote, '/kb/notes'),
      (l.kbIdeas, LucideIcons.lightbulb, '/kb/flash'),
      (l.kbTodos, LucideIcons.squareCheckBig, '/kb/todos'),
      (l.kbDiary, LucideIcons.calendarDays, '/kb/diary'),
      (l.kbBookmarks, LucideIcons.bookmark, '/kb/bookmarks'),
      (l.kbCards, LucideIcons.layers, '/kb/cards'),
      (l.kbWiki, LucideIcons.bookMarked, '/wiki'),
      (l.navResearch, LucideIcons.telescope, '/research'),
    ];
    Widget tileAt(int j) => _KbTile(label: entries[j].$1, icon: entries[j].$2, onTap: () {
          if (entries[j].$3.isEmpty) {
            // System toast renders above the drawer scrim — no need to
            // close the drawer just to reveal the hint.
            AppToast.show(l.comingSoon);
          } else {
            onTapNamed(context, entries[j].$3);
          }
        });
    return Container(
      // Web nav-knowledge.tsx container (nav-tile.tsx): a rounded,
      // bordered, tinted box so the grid reads as one group.
      padding: const EdgeInsets.all(AppSpace.xs),
      decoration: BoxDecoration(
        color: theme.colorScheme.secondaryContainer.withValues(alpha: 0.4),
        borderRadius: AppRadius.cardBorder,
        border: Border.all(color: theme.colorScheme.outlineVariant),
      ),
      child: Column(
        children: [
          for (var i = 0; i < entries.length; i += 3)
            Row(
              children: [
                // Fixed thirds — a short last row keeps 1/3-wide cells
                // (blank slots) instead of stretching its two tiles.
                for (var j = i; j < i + 3; j++)
                  Expanded(child: j < entries.length ? tileAt(j) : const SizedBox.shrink()),
              ],
            ),
        ],
      ),
    );
  }
}

class _KbTile extends StatelessWidget {
  const _KbTile({required this.label, required this.icon, required this.onTap});

  final String label;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.all(2),
      child: InkWell(
        onTap: onTap,
        borderRadius: AppRadius.controlBorder,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 20, color: theme.colorScheme.primary),
              const SizedBox(height: 5),
              Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.labelSmall),
            ],
          ),
        ),
      ),
    );
  }
}

/// Expandable project row with its child chats inline (web
/// NavProjectsList): tap toggles, ⋯ offers new-chat-in-project / edit /
/// delete.
class _ProjectRow extends StatelessWidget {
  const _ProjectRow({
    required this.project,
    required this.expanded,
    required this.onToggle,
    required this.sessions,
    required this.onOpenSession,
    required this.onNewChatInProject,
    required this.onEdit,
    required this.onDelete,
    required this.onTogglePin,
  });

  final ProjectInfo project;
  final bool expanded;
  final VoidCallback onToggle;
  final List<ChatSessionInfo> sessions;
  final ValueChanged<String> onOpenSession;
  final VoidCallback onNewChatInProject;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final VoidCallback onTogglePin;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // WeChat-style hairline between rows (user feedback 2026-11-21)
        // — from the title's left edge (12 pad + 18 icon + 16 default
        // gap) to the row's right end; the leading zone stays clean.
        Stack(
          children: [
            ListTile(
          dense: true,
          visualDensity: VisualDensity.compact,
          // Same 12px gutters as the session rows below (user feedback
          // 2026-11-21: the default 16+4 wasted both row edges).
          contentPadding: const EdgeInsets.fromLTRB(AppSpace.md, 0, AppSpace.md, 0),
          leading: Icon(expanded ? LucideIcons.folderOpen : LucideIcons.folder, size: 18),
          title: Text.rich(
            TextSpan(
              text: project.name,
              // Keep-at-top marker after the name (web nav-projects-list
              // marker: 12px pin, muted, shrink-0 past truncation).
              children: [
                if (project.pinned)
                  WidgetSpan(
                    alignment: PlaceholderAlignment.middle,
                    child: Padding(
                      padding: const EdgeInsets.only(left: 5),
                      child: Icon(LucideIcons.pin,
                          size: 12, color: Theme.of(context).colorScheme.outline),
                    ),
                  ),
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            // Transcript size — one title size across the drawer, the
            // session rows below included (round-5 size reference).
            style: const TextStyle(fontSize: AppType.transcript),
          ),
          trailing: RowMenuButton(
            onSelected: (a) => switch (a) {
              'pin' => onTogglePin(),
              'new' => onNewChatInProject(),
              'edit' => onEdit(),
              _ => onDelete(),
            },
            itemBuilder: (_) => [
              // Pin first — mirrors the web project row menu. Icon row
              // shape shared with the long-press menus (rowActionPopupItem).
              rowActionPopupItem(context,
                  icon: project.pinned ? LucideIcons.pinOff : LucideIcons.pin,
                  label: project.pinned ? l.chatUnpin : l.chatPin,
                  value: 'pin'),
              rowActionPopupItem(context,
                  icon: LucideIcons.messageSquarePlus,
                  label: l.newChatInProject,
                  value: 'new'),
              rowActionPopupItem(context,
                  icon: LucideIcons.penLine, label: l.editProject, value: 'edit'),
              rowActionPopupItem(context,
                  icon: LucideIcons.trash2,
                  label: l.deleteProject,
                  value: 'delete',
                  destructive: true),
            ],
          ),
          onTap: onToggle,
        ),
            Positioned(
              left: 46,
              right: 0,
              bottom: 0,
              child: Container(
                  height: 1,
                  color: Theme.of(context).colorScheme.outlineVariant),
            ),
          ],
        ),
        if (expanded)
          Padding(
            padding: const EdgeInsets.only(left: AppSpace.sm),
            child: Column(
              children: [
                for (final s in sessions)
                  SessionTile(
                    session: s,
                    selected: false,
                    onTap: () => onOpenSession(s.id),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

/// AppBar leading for phone layouts: the hamburger that opens the
/// shell drawer (the same slot the old per-page modal drawer filled
/// via automaticallyImplyLeading). [adaptive] returns null on wide
/// layouts so the automatic back/close arrow logic stands there.
class ShellDrawerButton extends ConsumerWidget {
  const ShellDrawerButton({super.key});

  static Widget? adaptive(BuildContext context) =>
      hasPermanentSidebar(context) ? null : const ShellDrawerButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return IconButton(
      icon: const Icon(LucideIcons.menu),
      onPressed: () => ref.read(shellDrawerProvider.notifier).open(),
    );
  }
}
