import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../api/api_client.dart';
import '../../chat/chat_controller.dart';
import '../../l10n/app_localizations.dart';
import '../../research/research_models.dart';
import '../../research/research_repo.dart';
import '../../theme/tokens.dart';
import '../app_drawer.dart';
import '../../ui/chevron_list_tile.dart';
import '../../ui/dialogs.dart';
import '../../ui/fling_detector.dart';
import '../../ui/load_states.dart';
import '../../ui/row_actions_menu.dart';
import '../../ui/row_meta.dart';
import '../../ui/slide_action.dart';

/// Research list (web `/agents/<id>/research`): a question composer plus
/// this agent's researches as rows. Tapping opens the native outline.
class ResearchListPage extends ConsumerStatefulWidget {
  const ResearchListPage({super.key});

  @override
  ConsumerState<ResearchListPage> createState() => _ResearchListPageState();
}

class _ResearchListPageState extends ConsumerState<ResearchListPage> {
  final _question = TextEditingController();
  bool _creating = false;

  @override
  void dispose() {
    _question.dispose();
    super.dispose();
  }

  Future<void> _create(String agentId) async {
    final q = _question.text.trim();
    if (q.isEmpty || _creating) return;
    setState(() => _creating = true);
    try {
      final r = await ref.read(researchRepoProvider).create(agentId, q);
      if (!mounted) return;
      _question.clear();
      ref.invalidate(researchesProvider(agentId));
      setState(() => _creating = false);
      if (r.id.isNotEmpty) {
        context
            .push('/research/${Uri.encodeComponent(r.id)}')
            .then((_) {
          if (mounted) ref.invalidate(researchesProvider(agentId));
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _creating = false);
      showApiError(context, e);
    }
  }

  Future<void> _delete(String agentId, ResearchSummary r) async {
    final l = AppLocalizations.of(context)!;
    final ok = await confirmDialog(
      context,
      content: l.researchDeleteConfirm,
      confirmLabel: l.chatDelete,
      destructive: true,
    );
    if (ok != true || !mounted) return;
    try {
      await ref.read(researchRepoProvider).delete(agentId, r.id);
      ref.invalidate(researchesProvider(agentId));
    } catch (e) {
      if (mounted) showApiError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final agentId = ref.watch(agentsProvider.select((a) => a.selectedId));
    final researches = agentId == null ? null : ref.watch(researchesProvider(agentId));
    final list = researches?.value;

    return Scaffold(
      drawer: AppDrawer.adaptive(context),
      drawerEdgeDragWidth: AppDrawer.edgeDragWidth,
      appBar: AppBar(title: Text(l.navResearch)),
      body: DrawerFling(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  AppSpace.md, AppSpace.sm, AppSpace.md, AppSpace.xs),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _question,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) {
                        if (agentId != null) _create(agentId);
                      },
                      decoration: InputDecoration(
                        hintText: l.researchNewPlaceholder,
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpace.sm),
                  FilledButton(
                    onPressed:
                        agentId == null || _creating ? null : () => _create(agentId),
                    child: _creating
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Text(l.researchCreate),
                  ),
                ],
              ),
            ),
            Expanded(
              child: agentId == null
                  ? Center(
                      child: Text(l.chatNoAgent,
                          style: theme.textTheme.bodyMedium
                              ?.copyWith(color: theme.colorScheme.outline)))
                  : list == null
                      ? (researches?.hasError == true
                          ? ErrorPane(
                              message: l.researchListError,
                              onRetry: () =>
                                  ref.invalidate(researchesProvider(agentId)),
                              retryLabel: l.chatLoadAgents,
                            )
                          : const SkeletonListView())
                      : list.isEmpty
                          ? EmptyState(
                              icon: LucideIcons.telescope,
                              message: l.researchEmpty)
                          : RefreshIndicator(
                              onRefresh: () =>
                                  ref.refresh(researchesProvider(agentId).future),
                              child: ListView.builder(
                                padding:
                                    const EdgeInsets.only(bottom: AppSpace.lg),
                                itemCount: list.length,
                                itemBuilder: (context, i) {
                                  final r = list[i];
                                  void remove() => _delete(agentId, r);
                                  final actions = [
                                    RowAction(
                                      icon: LucideIcons.trash2,
                                      label: l.chatDelete,
                                      destructive: true,
                                      onRun: remove,
                                    ),
                                  ];
                                  return Slidable(
                                    key: ValueKey('research-${r.id}'),
                                    endActionPane: ActionPane(
                                      motion: const DrawerMotion(),
                                      extentRatio: 0.28,
                                      children: [
                                        SlideActionTile(
                                          icon: LucideIcons.trash2,
                                          label: l.chatDelete,
                                          destructive: true,
                                          onPressed: remove,
                                        ),
                                      ],
                                    ),
                                    child: ChevronListTile(
                                      title: Text(
                                        r.title.isEmpty ? r.question : r.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      trailing: RowMetaTime.iso(r.updatedAt),
                                      subtitle: Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              r.question,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                          const SizedBox(width: AppSpace.sm),
                                          Text(
                                            l.researchNodesCount(r.nodeCount),
                                            style: theme.textTheme.bodySmall
                                                ?.copyWith(
                                                    color:
                                                        theme.colorScheme.outline),
                                          ),
                                        ],
                                      ),
                                      onTap: () {
                                        context
                                            .push(
                                                '/research/${Uri.encodeComponent(r.id)}')
                                            .then((_) {
                                          if (mounted) {
                                            ref.invalidate(
                                                researchesProvider(agentId));
                                          }
                                        });
                                      },
                                      onLongPress: () =>
                                          showRowActionsMenu(context, actions),
                                    ),
                                  );
                                },
                              ),
                            ),
            ),
          ],
        ),
      ),
    );
  }
}
