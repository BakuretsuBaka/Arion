import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../l10n/tr.dart';

/// "#RRGGBB" for [c].
String hexOf(Color c) => '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

/// Parses "#RGB", "RRGGBB" or "#RRGGBB"; null if it isn't a colour.
Color? parseHex(String s) {
  var h = s.trim().replaceFirst('#', '');
  if (h.length == 3) h = h.split('').map((c) => '$c$c').join();
  if (h.length != 6 || !RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(h)) return null;
  return Color(0xFF000000 | int.parse(h, radix: 16));
}

/// Opens the accent colour picker; returns the chosen colour (null = cancelled).
Future<Color?> pickColor(BuildContext context, Color initial, {List<Color> presets = const []}) =>
    showDialog<Color>(context: context, builder: (_) => _ColorDialog(initial: initial, presets: presets));

class _ColorDialog extends StatefulWidget {
  const _ColorDialog({required this.initial, required this.presets});
  final Color initial;
  final List<Color> presets;

  @override
  State<_ColorDialog> createState() => _ColorDialogState();
}

class _ColorDialogState extends State<_ColorDialog> {
  late HSVColor _hsv = HSVColor.fromColor(widget.initial);
  late final _hex = TextEditingController(text: hexOf(widget.initial));
  bool _hexValid = true;

  Color get _color => _hsv.toColor();

  void _set(HSVColor v, {bool fromHex = false}) {
    setState(() {
      _hsv = v;
      if (!fromHex) {
        _hex.text = hexOf(_color);
        _hexValid = true;
      }
    });
  }

  @override
  void dispose() {
    _hex.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(tr('Accent colour')),
      content: SizedBox(
        width: 300,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            _Wheel(
              hsv: _hsv,
              onChanged: (h, s) => _set(_hsv.withHue(h).withSaturation(s)),
            ),
            const SizedBox(height: 16),
            Row(children: [
              const Icon(Icons.brightness_6_rounded, size: 20),
              Expanded(
                child: Slider(
                  value: _hsv.value,
                  min: 0.25,
                  max: 1,
                  onChanged: (v) => _set(_hsv.withValue(v)),
                ),
              ),
            ]),
            Row(children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(color: _color, borderRadius: BorderRadius.circular(10)),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _hex,
                  decoration: InputDecoration(
                    labelText: tr('Hex'),
                    isDense: true,
                    border: const OutlineInputBorder(),
                    errorText: _hexValid ? null : tr('e.g. {0}', ['#D10200']),
                  ),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[#0-9a-fA-F]')),
                    LengthLimitingTextInputFormatter(7),
                  ],
                  onChanged: (v) {
                    final c = parseHex(v);
                    setState(() => _hexValid = c != null || v.trim().length < 4);
                    if (c != null) _set(HSVColor.fromColor(c), fromHex: true);
                  },
                ),
              ),
            ]),
            if (widget.presets.isNotEmpty) ...[
              const SizedBox(height: 16),
              Wrap(spacing: 10, runSpacing: 10, children: [
                for (final c in widget.presets)
                  InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () => _set(HSVColor.fromColor(c)),
                    child: CircleAvatar(
                      radius: 14,
                      backgroundColor: c,
                      child: c.toARGB32() == _color.toARGB32()
                          ? Icon(Icons.check_rounded,
                              size: 16, color: c.computeLuminance() > 0.3 ? Colors.black : Colors.white)
                          : null,
                    ),
                  ),
              ]),
            ],
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
        FilledButton(onPressed: () => Navigator.pop(context, _color), child: Text(tr('Use colour'))),
      ],
    );
  }
}

/// Hue around the circle, saturation from the centre out. Drag or tap.
class _Wheel extends StatelessWidget {
  const _Wheel({required this.hsv, required this.onChanged});
  final HSVColor hsv;
  final void Function(double hue, double saturation) onChanged;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final size = min(c.maxWidth, 240.0);
      final r = size / 2;
      void at(Offset p) {
        final d = p - Offset(r, r);
        final hue = (atan2(d.dy, d.dx) * 180 / pi + 360) % 360;
        onChanged(hue, (d.distance / r).clamp(0.0, 1.0));
      }

      final angle = hsv.hue * pi / 180;
      final knob = Offset(r + cos(angle) * hsv.saturation * r, r + sin(angle) * hsv.saturation * r);
      return SizedBox(
        width: size,
        height: size,
        child: GestureDetector(
          onPanDown: (d) => at(d.localPosition),
          onPanUpdate: (d) => at(d.localPosition),
          child: CustomPaint(
            painter: _WheelPainter(hsv.value),
            child: Stack(children: [
              Positioned(
                left: knob.dx - 11,
                top: knob.dy - 11,
                child: Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    color: hsv.toColor(),
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 3),
                    boxShadow: const [BoxShadow(color: Colors.black45, blurRadius: 4)],
                  ),
                ),
              ),
            ]),
          ),
        ),
      );
    });
  }
}

class _WheelPainter extends CustomPainter {
  _WheelPainter(this.value);
  final double value;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final center = rect.center;
    final radius = size.shortestSide / 2;
    final hues = [for (var h = 0; h <= 360; h += 30) HSVColor.fromAHSV(1, h % 360.0, 1, value).toColor()];
    canvas.drawCircle(center, radius, Paint()..shader = SweepGradient(colors: hues).createShader(rect));
    final grey = HSVColor.fromAHSV(1, 0, 0, value).toColor();
    canvas.drawCircle(
      center,
      radius,
      Paint()..shader = RadialGradient(colors: [grey, grey.withValues(alpha: 0)]).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_WheelPainter old) => old.value != value;
}
