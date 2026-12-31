import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../l10n/app_localizations.dart';
import '../../research/research_models.dart';
import '../../theme/tokens.dart';
import '../../util/open_url.dart';

class ResearchStatusDot extends StatelessWidget {
  const ResearchStatusDot({super.key, required this.status});

  final ResearchNodeStatus status;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = switch (status) {
      ResearchNodeStatus.running => scheme.primary,
      ResearchNodeStatus.failed => scheme.error,
      ResearchNodeStatus.done => scheme.outline,
    };
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Container(
        width: 8,
        height: 8,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      ),
    );
  }
}

class ResearchTierDot extends StatelessWidget {
  const ResearchTierDot({super.key, required this.tier});

  final int tier;

  @override
  Widget build(BuildContext context) {
    final palette = paletteOf(context);
    final scheme = Theme.of(context).colorScheme;
    final color = tier == 1
        ? palette.success
        : tier == 2
            ? palette.warning
            : scheme.outline;
    return Container(
      width: 6,
      height: 6,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}

class ResearchSourcesBlock extends StatelessWidget {
  const ResearchSourcesBlock({super.key, required this.sources});

  final List<ResearchSource> sources;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l.researchSourcesCount(sources.length),
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.outline)),
        const SizedBox(height: AppSpace.xs),
        Wrap(
          spacing: AppSpace.xs,
          runSpacing: AppSpace.xs,
          children: [
            for (var i = 0; i < sources.length; i++)
              InkWell(
                onTap: () => openExternalUrl(sources[i].url),
                borderRadius: AppRadius.controlBorder,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    borderRadius: AppRadius.controlBorder,
                    border: Border.all(color: scheme.outlineVariant),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ResearchTierDot(tier: sources[i].tier),
                      const SizedBox(width: 4),
                      Text(
                        '${i + 1}. ${sources[i].domain}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontSize: 11,
                          color: scheme.onSurface,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class ResearchFollowUp extends StatelessWidget {
  const ResearchFollowUp({
    super.key,
    required this.options,
    required this.controller,
    required this.spawning,
    required this.onSpawn,
  });

  final List<String> options;
  final TextEditingController controller;
  final bool spawning;
  final ValueChanged<String> onSpawn;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (options.isNotEmpty) ...[
          Wrap(
            spacing: AppSpace.xs,
            runSpacing: AppSpace.xs,
            children: [
              for (final o in options)
                OutlinedButton(
                  onPressed: spawning ? null : () => onSpawn(o),
                  style: researchCompactButton,
                  child: Text(o),
                ),
            ],
          ),
          const SizedBox(height: AppSpace.sm),
        ],
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: controller,
                textInputAction: TextInputAction.send,
                onSubmitted: (v) {
                  if (!spawning) onSpawn(v);
                },
                decoration: InputDecoration(
                  hintText: l.researchFollowUpPlaceholder,
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(width: AppSpace.xs),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: controller,
              builder: (context, value, _) => IconButton(
                tooltip: l.chatSend,
                onPressed: spawning || value.text.trim().isEmpty
                    ? null
                    : () => onSpawn(value.text),
                icon: const Icon(LucideIcons.send, size: 18),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

final researchCompactButton = ButtonStyle(
  visualDensity: VisualDensity.compact,
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  textStyle: WidgetStatePropertyAll(TextStyle(fontSize: AppType.secondary)),
);

void showResearchSourcesSheet(
    BuildContext context, List<ResearchSource> sources) {
  final l = AppLocalizations.of(context)!;
  showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (sheetContext) {
      final theme = Theme.of(sheetContext);
      return SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.only(bottom: AppSpace.md),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  AppSpace.lg, 0, AppSpace.lg, AppSpace.sm),
              child: Text(l.researchSourcesTitle,
                  style: theme.textTheme.titleSmall),
            ),
            for (var i = 0; i < sources.length; i++)
              ListTile(
                dense: true,
                leading: SizedBox(
                  width: 24,
                  height: 24,
                  child: Center(child: ResearchTierDot(tier: sources[i].tier)),
                ),
                title: Text('${i + 1}. ${sources[i].domain}'),
                subtitle: Text(sources[i].url,
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                onTap: () => openExternalUrl(sources[i].url),
              ),
          ],
        ),
      );
    },
  );
}
