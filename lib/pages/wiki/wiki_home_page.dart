import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../chat/chat_controller.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/adaptive_tab_bar.dart';
import '../../ui/chevron_list_tile.dart';
import '../../ui/load_states.dart';
import '../../ui/master_detail.dart';
import '../../ui/row_actions_menu.dart';
import '../../ui/slide_action.dart';
import '../../ui/tap_to_unfocus.dart';
import '../../wiki/wiki_models.dart';
import '../../wiki/wiki_repo.dart';
import '../../wiki/wiki_actions.dart';
import '../app_drawer.dart';
import 'wiki_page_detail.dart';

/// Native wiki tab (replaces the WebView container): the web's
/// three-pane wiki browser distilled for touch — type tabs
/// (实体/概念/来源) instead of stacked sections, tap → preview,
/// slide-to-delete, and the graph one app-bar button away.
class WikiHomePage extends ConsumerStatefulWidget {
  const WikiHomePage({super.key});

  @override
  ConsumerState<WikiHomePage> createState() => _WikiHomePageState();
}

class _WikiHomePageState extends ConsumerState<WikiHomePage> {
  String _query = '';

  /// The web's three list sections (wiki/page.tsx PAGE_TYPE_SECTIONS);
  /// overview pages stay graph-only there and here.
  static const _tabs = ['entity', 'concept', 'source'];

  /// Wide-layout selection: the page showing in the detail pane. Phones
  /// never set this — rows push the page route there.
  String? _selectedId;

  Future<void> _delete(WikiPageInfo page) async {
    await deleteWikiPageWithConfirm(context, ref, page);
    // A deleted page can't stay open in the detail pane.
    if (_selectedId == page.id && mounted) {
      setState(() => _selectedId = null);
    }
  }

  /// Row tap: wide selects into the detail pane, phone pushes the route.
  void _open(String pageId) {
    // Row taps win the arena over TapToUnfocus — drop the keyboard
    // before selecting/navigating.
    FocusManager.instance.primaryFocus?.unfocus();
    if (MasterDetailScaffold.isSplit(context)) {
      setState(() => _selectedId = pageId);
    } else {
      context.push('/wiki/page/${Uri.encodeComponent(pageId)}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final agentId = ref.watch(agentsProvider.select((a) => a.selectedId));
    final inv = agentId == null ? null : ref.watch(wikiInventoryProvider(agentId));

    return DefaultTabController(
      length: _tabs.length,
      child: MasterDetailScaffold(
        appBar: AppBar(
          // Top-level drawer page: menu leading like every sibling list
          // page — pushed detail/graph pages keep the automatic back.
          leading: ShellDrawerButton.adaptive(context),
          // Stats sit centered between the title and the graph action
          // (user feedback 2026-11-21) — not left-aligned under it.
          title: Row(
            children: [
              Text(l.navWiki),
              if (inv != null && inv.hasValue && inv.value?.stats != null)
                Expanded(
                  child: Center(
                    child: Text(
                      l.wikiStats(inv.value!.stats!.totalPages,
                          inv.value!.stats!.totalEdges),
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: theme.colorScheme.outline),
                    ),
                  ),
                ),
            ],
          ),
          actions: [
            IconButton(
              tooltip: l.wikiKnowledgeGraph,
              icon: const Icon(LucideIcons.network, size: 20),
              onPressed: () => context.push('/wiki/graph'),
            ),
            const SizedBox(width: 4),
          ],
          bottom: AdaptiveTabBar(
            tabs: [
              for (final t in _tabs)
                (label: _tabLabel(l, t), count: _tabCount(inv, t)),
            ],
          ),
        ),
        placeholderIcon: LucideIcons.bookMarked,
        placeholderText: l.kbSelectToView,
        detail: _selectedId == null
            ? null
            // Keyed by page: detail holds pageId-scoped state (provider
            // family + Future loads), so switching selection rebuilds it.
            : WikiPageDetail(
                key: ValueKey(_selectedId),
                pageId: _selectedId!,
                embedded: true),
        listPane: TapToUnfocus(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: TextField(
                  onChanged: (v) => setState(() => _query = v),
                  decoration: InputDecoration(
                    hintText: l.wikiSearchHint,
                    prefixIcon: const Icon(LucideIcons.search),
                    isDense: true,
                  ),
                ),
              ),
              Expanded(
                child: inv == null
                    ? const SizedBox.shrink()
                    : inv.when(
                        loading: () => const SkeletonListView(),
                        error: (e, _) => ErrorPane(message: l.wikiLoadFailed),
                        data: (data) => TabBarView(
                          children: [
                            for (final t in _tabs) _typeList(context, data.pages, t),
                          ],
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _tabLabel(AppLocalizations l, String type) => switch (type) {
        'entity' => l.wikiEntity,
        'concept' => l.wikiConcept,
        _ => l.wikiSource,
      };

  /// Web shows each section header's total (independent of the visible
  /// window) — tabs carry the same count.
  int? _tabCount(AsyncValue<WikiInventory>? inv, String type) {
    final n = inv?.value?.stats?.pageCounts[type] ??
        inv?.value?.pages.where((p) => p.pageType == type).length ??
        0;
    return n > 0 ? n : null;
  }

  Widget _typeList(BuildContext context, List<WikiPageInfo> pages, String type) {
    final l = AppLocalizations.of(context)!;
    final q = _query.trim().toLowerCase();
    final rows = pages
        .where((p) => p.pageType == type && (q.isEmpty || p.title.toLowerCase().contains(q)))
        .toList();
    if (rows.isEmpty) {
      return ListView(
        children: [
          if (pages.isEmpty)
            EmptyState(icon: LucideIcons.bookMarked, message: l.wikiNoPages)
          else if (q.isNotEmpty)
            Padding(
              padding: const EdgeInsets.all(24),
              child: Center(child: Text(l.wikiNoMatch, style: Theme.of(context).textTheme.bodySmall)),
            ),
        ],
      );
    }
    final agentId = ref.read(agentsProvider).selectedId;
    return RefreshIndicator(
      onRefresh: () => agentId == null
          ? Future.value()
          : ref.refresh(wikiInventoryProvider(agentId).future),
      child: ListView.builder(
        itemCount: rows.length,
        itemBuilder: (context, i) {
          final p = rows[i];
          return Slidable(
            key: ValueKey('wiki-${p.id}'),
            endActionPane: ActionPane(
              motion: const DrawerMotion(),
              extentRatio: 0.25,
              children: [
                SlideActionTile(
                  icon: LucideIcons.trash2,
                  label: l.chatDelete,
                  destructive: true,
                  onPressed: () => _delete(p),
                ),
              ],
            ),
            child: ChevronListTile(
              selected: _selectedId == p.id,
              title: Text(p.title, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: p.summary.isEmpty
                  ? null
                  : Text(p.summary,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
              onTap: () => _open(p.id),
              onLongPress: () => showRowActionsMenu(context, [
                RowAction(
                  icon: LucideIcons.trash2,
                  label: l.chatDelete,
                  destructive: true,
                  onRun: () => _delete(p),
                ),
              ]),
            ),
          );
        },
      ),
    );
  }
}
