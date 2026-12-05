import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// "Not available right now: X, Y" — tap it to see (and copy) why each source
/// failed, so a problem on someone's phone can be reported exactly.
class SourceErrors extends StatelessWidget {
  const SourceErrors({super.key, required this.errors, this.padding = const EdgeInsets.fromLTRB(20, 8, 20, 0)});
  final Map<String, String> errors;
  final EdgeInsets padding;

  String get _report => [for (final e in errors.entries) '${e.key}: ${e.value}'].join('\n\n');

  void _show(BuildContext context) => showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Why these sources failed'),
          content: SingleChildScrollView(child: SelectableText(_report, style: const TextStyle(fontSize: 13))),
          actions: [
            TextButton(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: _report));
                Navigator.pop(ctx);
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Copied'), behavior: SnackBarBehavior.floating),
                );
              },
              child: const Text('Copy'),
            ),
            FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK')),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    if (errors.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: padding,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => _show(context),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(children: [
            Icon(Icons.cloud_off_rounded, size: 16, color: scheme.error),
            const SizedBox(width: 8),
            Expanded(
              child: Text('Not available right now: ${errors.keys.join(', ')}',
                  style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
            ),
            Text('Details', style: TextStyle(color: scheme.onSurface, decoration: TextDecoration.underline, fontSize: 12, fontWeight: FontWeight.w600)),
          ]),
        ),
      ),
    );
  }
}
