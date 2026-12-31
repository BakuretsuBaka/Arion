import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../l10n/tr.dart';
import '../services/square_cover.dart';
import 'widgets/artwork.dart';
import 'widgets/tab_shell.dart';

/// Lets you choose which square of [picture] to use: drag to move it, pinch,
/// scroll or the slider to zoom. Null when cancelled.
Future<Uint8List?> cropPicture(BuildContext context, Picture picture) =>
    showDialog<Uint8List>(context: context, builder: (_) => CropDialog(picture: picture));

class CropDialog extends StatefulWidget {
  const CropDialog({super.key, required this.picture});
  final Picture picture;

  @override
  State<CropDialog> createState() => _CropDialogState();
}

class _CropDialogState extends State<CropDialog> {
  static const _maxZoom = 6.0;
  double _zoom = 1;
  double _zoomAtStart = 1;

  /// The middle of the chosen square, in the picture's pixels.
  late Offset _center = Offset(widget.picture.width / 2, widget.picture.height / 2);
  bool _busy = false;

  double get _side => min(widget.picture.width, widget.picture.height) / _zoom;

  /// Zooms and moves, keeping the square inside the picture.
  void _set({double? zoom, Offset move = Offset.zero}) => setState(() {
    _zoom = (zoom ?? _zoom).clamp(1.0, _maxZoom);
    final half = _side / 2, p = widget.picture;
    _center = Offset(
      (_center.dx + move.dx).clamp(half, max(half, p.width - half)),
      (_center.dy + move.dy).clamp(half, max(half, p.height - half)),
    );
  });

  Future<void> _done() async {
    final p = widget.picture;
    final side = max(1, _side.floor());
    final cut = (
      picture: p,
      x: (_center.dx - side / 2).round().clamp(0, p.width - side),
      y: (_center.dy - side / 2).round().clamp(0, p.height - side),
      side: side,
    );
    setState(() => _busy = true);
    final jpg = await compute(cutSquare, cut);
    if (mounted) closeOwn(context, jpg);
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final box = max(160.0, min(320.0, min(screen.width - 128, screen.height - 300)));
    final scale = box / _side;
    final p = widget.picture;
    return AlertDialog(
      title: Text(tr('Adjust picture')),
      content: SizedBox(
        width: box,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Listener(
                onPointerSignal: (event) {
                  if (event is PointerScrollEvent) {
                    GestureBinding.instance.pointerSignalResolver.register(
                      event,
                      (_) => _set(zoom: _zoom * (event.scrollDelta.dy > 0 ? 0.9 : 1.1)),
                    );
                  }
                },
                child: MouseRegion(
                  cursor: SystemMouseCursors.move,
                  child: GestureDetector(
                    key: const ValueKey('crop'),
                    dragStartBehavior: DragStartBehavior.down,
                    onScaleStart: (_) => _zoomAtStart = _zoom,
                    onScaleUpdate: (d) => _set(zoom: d.pointerCount > 1 ? _zoomAtStart * d.scale : null, move: -d.focalPointDelta / scale),
                    child: ClipRRect(
                      borderRadius: coverCorners(context, 8),
                      child: SizedBox.square(
                        dimension: box,
                        child: Stack(
                          clipBehavior: Clip.hardEdge,
                          children: [
                            Positioned(
                              left: box / 2 - _center.dx * scale,
                              top: box / 2 - _center.dy * scale,
                              width: p.width * scale,
                              height: p.height * scale,
                              child: Image.memory(p.jpg, fit: BoxFit.fill, gaplessPlayback: true),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Row(
                children: [
                  const Icon(Icons.zoom_out_rounded, size: 18),
                  Expanded(child: Slider(value: _zoom, min: 1, max: _maxZoom, onChanged: (v) => _set(zoom: v))),
                  const Icon(Icons.zoom_in_rounded, size: 18),
                ],
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
        FilledButton(onPressed: _busy ? null : _done, child: Text(tr('Done'))),
      ],
    );
  }
}
