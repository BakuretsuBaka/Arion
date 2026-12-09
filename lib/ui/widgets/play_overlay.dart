import 'dart:io';

import 'package:flutter/material.dart';

/// Spotify's play button on a cover: it appears while the mouse is over it, on
/// every card alike. Phones have none; tapping the card is enough there.
class PlayOverlay extends StatefulWidget {
  const PlayOverlay({super.key, required this.child, required this.onPlay});
  final Widget child;
  final Future<void> Function() onPlay;

  @override
  State<PlayOverlay> createState() => _PlayOverlayState();
}

class _PlayOverlayState extends State<PlayOverlay> {
  bool _hovering = false;
  bool _loading = false;

  Future<void> _play() async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      await widget.onPlay();
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (Platform.isAndroid || Platform.isIOS) return widget.child;
    final scheme = Theme.of(context).colorScheme;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: Stack(
        children: [
          widget.child,
          if (_hovering || _loading)
            Positioned(
              right: 8,
              bottom: 8,
              child: Material(
                color: scheme.primary,
                shape: const CircleBorder(),
                elevation: 4,
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: _play,
                  child: SizedBox.square(
                    dimension: 40,
                    child: _loading
                        ? Padding(
                            padding: const EdgeInsets.all(11),
                            child: CircularProgressIndicator(strokeWidth: 2.5, color: scheme.onPrimary),
                          )
                        : Icon(Icons.play_arrow_rounded, color: scheme.onPrimary),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
