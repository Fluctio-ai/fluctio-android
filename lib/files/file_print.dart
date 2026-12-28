import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:path_provider/path_provider.dart';

import '../l10n/app_localizations.dart';
import '../util/app_toast.dart';

export 'file_kind.dart' show canPrintWorkspaceFile;

const _channel = MethodChannel('fluctio/print');

/// Shared print action for pushed and docked previews. The loader reuses
/// bytes already loaded by the preview when possible.
class FilePrintButton extends StatefulWidget {
  const FilePrintButton({super.key, required this.name, required this.loadBytes});

  final String name;
  final Future<List<int>> Function() loadBytes;

  @override
  State<FilePrintButton> createState() => _FilePrintButtonState();
}

class _FilePrintButtonState extends State<FilePrintButton> {
  bool _busy = false;

  Future<void> _print() async {
    final l = AppLocalizations.of(context)!;
    setState(() => _busy = true);
    AppToast.show(l.printPreparing);
    try {
      final bytes = await widget.loadBytes();
      final dir = Directory('${(await getTemporaryDirectory()).path}/print');
      await dir.create(recursive: true);
      final safeName = widget.name.replaceAll(RegExp(r'[/\\:*?"<>|]'), '_');
      final file = File(
          '${dir.path}/${DateTime.now().microsecondsSinceEpoch}-$safeName');
      await file.writeAsBytes(bytes);
      try {
        await _channel.invokeMethod<void>('print', {
          'path': file.path,
          'name': widget.name,
        });
      } catch (_) {
        await file.delete();
        rethrow;
      }
    } catch (_) {
      await AppToast.show(l.printFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    return IconButton(
      tooltip: l.printFile,
      onPressed: _busy ? null : _print,
      icon: const Icon(LucideIcons.printer, size: 20),
    );
  }
}
