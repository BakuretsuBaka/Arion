import 'package:flutter/material.dart';

import '../../l10n/tr.dart';
import 'artwork.dart';

/// An empty picture slot you can fill, like Spotify's: it darkens and shows a
/// pen under the pointer, and a click or tap opens [onEdit]. With no [onEdit]
/// it is just [child].
class EditableCover extends StatefulWidget {
  const EditableCover({super.key, required this.child, required this.onEdit, this.radius, this.stillEmpty});
  final Widget child;
  final VoidCallback? onEdit;

  /// Asked again under the pointer: a cover looked up online can arrive after
  /// the page was built.
  final bool Function()? stillEmpty;
  /// For a round picture; else it has a large cover's corners.
  final double? radius;

  @override
  State<EditableCover> createState() => _EditableCoverState();
}

class _EditableCoverState extends State<EditableCover> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    if (widget.onEdit == null) return widget.child;
    final empty = widget.stillEmpty?.call() ?? true;
    return Tooltip(
      message: tr('Apply cover image'),
      child: ClipRRect(
        borderRadius: switch (widget.radius) { null => coverCorners(context, 20), final radius => BorderRadius.circular(radius) },
        child: Stack(children: [
          widget.child,
          Positioned.fill(
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                onTap: empty ? widget.onEdit : null,
                onHover: (hovered) => setState(() => _hovered = hovered),
                child: _hovered && empty
                    ? const ColoredBox(color: Colors.black54, child: Icon(Icons.edit_rounded, color: Colors.white, size: 48))
                    : null,
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

/// The three dots beside a page's buttons, there while its picture is empty.
class CoverMenu extends StatelessWidget {
  const CoverMenu({super.key, required this.onEdit});
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) => PopupMenuButton<void>(
    useRootNavigator: true,
    icon: const Icon(Icons.more_horiz_rounded),
    itemBuilder: (_) => [
      PopupMenuItem(
        onTap: onEdit,
        child: Row(children: [
          const Icon(Icons.add_photo_alternate_outlined),
          const SizedBox(width: 12),
          Text(tr('Apply cover image')),
        ]),
      ),
    ],
  );
}
