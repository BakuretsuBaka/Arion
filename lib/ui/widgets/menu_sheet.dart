import 'dart:math';

import 'package:flutter/material.dart';

/// A menu from the bottom of a phone's screen, like Spotify's. A long one
/// opens over half the screen and follows the finger up to the top; pulled
/// down, it closes. Its heading stays while the rest scrolls.
Future<T?> showMenuSheet<T>(BuildContext context, {required Widget header, required List<Widget> Function(BuildContext sheet) items}) =>
    showModalBottomSheet<T>(
      context: context,
      useRootNavigator: true,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (sheet) => _MenuSheet(header: header, items: items(sheet)),
    );

class _MenuSheet extends StatefulWidget {
  const _MenuSheet({required this.header, required this.items});
  final Widget header;
  final List<Widget> items;

  @override
  State<_MenuSheet> createState() => _MenuSheetState();
}

class _MenuSheetState extends State<_MenuSheet> {
  final _all = GlobalKey();

  /// How tall the whole menu is. Known after the first frame, in which the
  /// sheet is still below the screen.
  double? _height;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _height = _all.currentContext!.size!.height);
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final header = Column(mainAxisSize: MainAxisSize.min, children: [
      Semantics(
        label: MaterialLocalizations.of(context).modalBarrierDismissLabel,
        button: true,
        onTap: () => Navigator.pop(context),
        child: SizedBox(
          height: 28,
          child: Center(
            child: Container(width: 32, height: 4, decoration: BoxDecoration(color: scheme.onSurfaceVariant, borderRadius: BorderRadius.circular(2))),
          ),
        ),
      ),
      widget.header,
      const Divider(height: 9),
    ]);
    final items = Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewPaddingOf(context).bottom + 8),
      child: Column(mainAxisSize: MainAxisSize.min, children: widget.items),
    );
    final height = _height;
    if (height == null) {
      return SingleChildScrollView(child: Column(key: _all, mainAxisSize: MainAxisSize.min, children: [header, items]));
    }
    return LayoutBuilder(builder: (context, room) {
      final most = min(1.0, height / room.maxHeight), first = min(most, 9 / 16);
      return DraggableScrollableSheet(
        expand: false,
        initialChildSize: first,
        minChildSize: 0,
        maxChildSize: most,
        snap: true,
        snapSizes: [first],
        builder: (_, scroll) => CustomScrollView(controller: scroll, slivers: [
          PinnedHeaderSliver(
            child: Material(color: Theme.of(context).bottomSheetTheme.modalBackgroundColor ?? Theme.of(context).bottomSheetTheme.backgroundColor ?? scheme.surfaceContainerLow, child: header),
          ),
          SliverToBoxAdapter(child: items),
        ]),
      );
    });
  }
}
