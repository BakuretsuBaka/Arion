import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../search_request.dart';

/// Small chips that search for their tag.
class TagChips extends StatelessWidget {
  const TagChips({super.key, required this.tags, this.onPicked});
  final List<String> tags;

  /// Before searching: a sheet closes itself here.
  final VoidCallback? onPicked;

  @override
  Widget build(BuildContext context) => Wrap(spacing: 6, runSpacing: 6, children: [
    for (final tag in tags)
      ActionChip(
        label: Text(tag, style: const TextStyle(fontSize: 12)),
        visualDensity: VisualDensity.compact,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        onPressed: () {
          final search = context.read<SearchRequests?>();
          onPicked?.call();
          search?.searchFor(tag);
        },
      ),
  ]);
}
