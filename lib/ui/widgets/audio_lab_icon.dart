import 'package:flutter/material.dart';

/// Audio Lab's flask, tinted and sized like any other icon.
class AudioLabIcon extends StatelessWidget {
  const AudioLabIcon({super.key, this.size, this.color});
  final double? size;
  final Color? color;

  @override
  Widget build(BuildContext context) =>
      ImageIcon(const AssetImage('assets/audio_lab.png'), size: size, color: color);
}
