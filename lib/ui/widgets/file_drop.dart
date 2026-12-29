import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../services/user_library.dart';

/// Where files dragged in from the computer are added rather than played: Liked
/// Songs when [playlist] is null.
class FileDropSpot {
  const FileDropSpot(this.playlist);
  final Playlist? playlist;
}

/// Marks [child] as a [FileDropSpot] and highlights it while files are over it.
///
/// The window has one drop target, which looks for the spot under the pointer:
/// a target of their own would also be hit on pages covered by another.
class FileDrop extends StatelessWidget {
  const FileDrop.liked({super.key, required this.child}) : playlist = null;
  const FileDrop.playlist(Playlist this.playlist, {super.key, required this.child});

  final Playlist? playlist;
  final Widget child;

  static final _over = ValueNotifier<RenderObject?>(null);

  /// The spot shown at [position], if any; [highlight] shows it as the one.
  static FileDropSpot? at(BuildContext context, Offset position, {bool highlight = false}) {
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(result, position, View.of(context).viewId);
    for (final entry in result.path) {
      final target = entry.target;
      if (target is RenderMetaData && target.metaData is FileDropSpot) {
        if (highlight) _over.value = target;
        return target.metaData as FileDropSpot;
      }
    }
    if (highlight) _over.value = null;
    return null;
  }

  static void leave() => _over.value = null;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    return MetaData(
      metaData: FileDropSpot(playlist),
      behavior: HitTestBehavior.translucent,
      child: ValueListenableBuilder<RenderObject?>(
        valueListenable: _over,
        child: child,
        builder: (context, over, child) {
          // By the render object: two spots can stand for the same list.
          final mine = over != null && identical(over, context.findAncestorRenderObjectOfType<RenderMetaData>());
          return DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              color: mine ? color.withValues(alpha: .12) : null,
              border: mine ? Border.all(color: color, width: 2) : null,
              borderRadius: BorderRadius.circular(6),
            ),
            child: child,
          );
        },
      ),
    );
  }
}
