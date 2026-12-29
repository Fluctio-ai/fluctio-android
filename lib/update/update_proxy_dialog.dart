import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/app_localizations.dart';
import '../theme/app_theme.dart';
import '../theme/tokens.dart';
import '../ui/dialogs.dart';
import 'update_service.dart';

/// GitHub accelerator picker for the update flow: auto / direct / built-in
/// presets / custom prefix. Selection is persisted via [updateProxyProvider].
Future<void> showUpdateProxyDialog(BuildContext context, WidgetRef ref) =>
    showDialog<void>(
      context: context,
      builder: (_) => const UpdateProxyDialog(),
    );

class UpdateProxyDialog extends ConsumerStatefulWidget {
  const UpdateProxyDialog({super.key});

  @override
  ConsumerState<UpdateProxyDialog> createState() => _UpdateProxyDialogState();
}

class _UpdateProxyDialogState extends ConsumerState<UpdateProxyDialog> {
  String? _selected;
  String? _error;
  late final TextEditingController _customCtrl = TextEditingController(
      text: ref.read(updateProxyProvider).customPrefix ?? '');

  @override
  void dispose() {
    _customCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final scheme = Theme.of(context).colorScheme;
    final current = ref.read(updateProxyProvider);
    final selected = _selected ?? current.id;
    return AlertDialog(
      title: Text(l.updateProxyTitle),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l.updateProxyDesc, style: AppTheme.listSubtitleStyle(scheme)),
            const SizedBox(height: AppSpace.sm),
            RadioGroup<String>(
              groupValue: selected,
              onChanged: (v) {
                if (v == null) return;
                setState(() {
                  _selected = v;
                  _error = null;
                });
              },
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _ProxyOption(
                    id: updateProxyAuto,
                    label: l.updateProxyAuto,
                    subtitle: l.updateProxyAutoDesc,
                    onSelect: () => _pick(updateProxyAuto),
                  ),
                  _ProxyOption(
                    id: updateProxyDirect,
                    label: l.updateProxyDirect,
                    subtitle: l.updateProxyDirectDesc,
                    onSelect: () => _pick(updateProxyDirect),
                  ),
                  for (final preset in updateProxyPresets)
                    _ProxyOption(
                      id: preset.id,
                      label: preset.label,
                      onSelect: () => _pick(preset.id),
                    ),
                  _ProxyOption(
                    id: updateProxyCustom,
                    label: l.updateProxyCustom,
                    onSelect: () => _pick(updateProxyCustom),
                  ),
                ],
              ),
            ),
            if (selected == updateProxyCustom) ...[
              const SizedBox(height: AppSpace.xs),
              TextField(
                controller: _customCtrl,
                keyboardType: TextInputType.url,
                decoration: InputDecoration(
                  hintText: l.updateProxyCustomHint,
                  errorText: _error,
                ),
                onChanged: (_) {
                  if (_error != null) setState(() => _error = null);
                },
              ),
            ],
          ],
        ),
      ),
      actionsPadding: EdgeInsets.zero,
      actions: [
        dialogActionsBar(
          context,
          onCancel: () => Navigator.of(context).pop(),
          confirmLabel: l.confirm,
          onConfirm: () async {
            final navigator = Navigator.of(context);
            if (selected == updateProxyCustom &&
                normalizeProxyPrefix(_customCtrl.text) == null) {
              setState(() => _error = l.updateProxyInvalid);
              return;
            }
            final ok = await ref
                .read(updateProxyProvider.notifier)
                .select(selected, customPrefix: _customCtrl.text);
            if (!ok && mounted) {
              setState(() => _error = l.updateProxyInvalid);
              return;
            }
            navigator.pop();
          },
        ),
      ],
    );
  }

  void _pick(String id) {
    if (!mounted) return;
    setState(() {
      _selected = id;
      _error = null;
    });
  }
}

class _ProxyOption extends StatelessWidget {
  const _ProxyOption({
    required this.id,
    required this.label,
    this.subtitle,
    required this.onSelect,
  });

  final String id;
  final String label;
  final String? subtitle;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onSelect,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpace.xs),
        child: Row(
          children: [
            Radio<String>(value: id),
            const SizedBox(width: AppSpace.xs),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(label, style: theme.textTheme.bodyMedium),
                  if (subtitle != null)
                    Text(subtitle!,
                        style: AppTheme.listSubtitleStyle(theme.colorScheme)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
