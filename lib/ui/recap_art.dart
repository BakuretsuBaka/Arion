import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/tr.dart';

/// The picture of a year's Top Songs, drawn rather than shipped: its colours
/// and shapes follow the year and how often the songs were played.
class TopSongsArt extends CustomPainter {
  TopSongsArt(this.year, this.plays, {this.logo, this.title = true});

  final int year;
  final List<int> plays;

  /// Arion's seahorse, drawn in white in the corner as on its other covers.
  final ui.Image? logo;
  final bool title;

  /// The year's colours, from dark to bright: the background, two lights and
  /// the accent. Each year turns the colour wheel by the golden angle, so
  /// years near each other look nothing alike and none comes round again; how
  /// the other colours sit to the first one varies as well.
  @visibleForTesting
  static List<Color> scheme(int year) {
    final hue = (year * 137.508) % 360;
    // Degrees from the first hue for the lights and the accent: neighbours, a
    // wide sweep, opposites, thirds.
    const harmonies = [[35, 70, 105], [-45, -100, -150], [30, 180, 210], [120, 240, 275]];
    final turns = harmonies[Random(year).nextInt(harmonies.length)];
    Color at(num turn, double saturation, double lightness) =>
        HSLColor.fromAHSL(1, (hue + turn) % 360, saturation, lightness).toColor();
    // The lights stay darker than the accent: in yellows and greens the rays
    // would otherwise be lost in them.
    return [at(0, 0.75, 0.11), at(turns[0], 0.85, 0.4), at(turns[1], 0.92, 0.45), at(turns[2], 0.95, 0.67)];
  }

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide / 1000;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.scale(size.width / 1000, size.height / 1000);
    const square = Rect.fromLTWH(0, 0, 1000, 1000);
    // The same songs make the same picture on every device.
    final random = Random(plays.fold<int>(year, (seed, n) => seed * 31 + n));
    final colors = scheme(year);
    canvas.drawRect(square, Paint()..shader = ui.Gradient.linear(Offset.zero, const Offset(1000, 1000), [colors[0], Color.lerp(colors[0], colors[1], 0.7)!]));
    // Soft lights.
    for (var i = 0; i < 5; i++) {
      canvas.drawCircle(
        Offset(200 + random.nextDouble() * 800, random.nextDouble() * 1000),
        160 + random.nextDouble() * 220,
        Paint()
          ..color = colors[1 + i % 3].withValues(alpha: 0.55)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, max(1, 110 * s)),
      );
    }
    // A record of the year: a ray for each top song, longer the more it was
    // played, around rings.
    const center = Offset(690, 320);
    final ring = Paint()..style = PaintingStyle.stroke;
    for (var i = 0; i < 6; i++) {
      canvas.drawCircle(center, 60.0 + i * 22, ring
        ..strokeWidth = i.isEven ? 7 : 2
        ..color = Colors.white.withValues(alpha: 0.28 - i * 0.03));
    }
    final counts = plays.isEmpty ? const [1] : plays;
    final most = counts.reduce(max);
    final rays = max(48, counts.length);
    final turn = random.nextDouble() * 2 * pi;
    for (var i = 0; i < rays; i++) {
      final share = counts[i % counts.length] / most;
      final angle = turn + i * 2 * pi / rays;
      final from = center + Offset.fromDirection(angle, 190);
      final to = center + Offset.fromDirection(angle, 205 + 100 * share * (0.6 + 0.4 * random.nextDouble()));
      canvas.drawLine(from, to, Paint()
        ..strokeWidth = 11
        ..strokeCap = StrokeCap.round
        ..color = Color.lerp(colors[2], colors[3], i / rays)!.withValues(alpha: 0.9));
    }
    canvas.drawCircle(center, 46, Paint()..color = colors[3]);
    canvas.drawCircle(center, 12, Paint()..color = colors[0]);
    // Dark under the words.
    canvas.drawRect(square, Paint()..shader = ui.Gradient.linear(const Offset(0, 480), const Offset(0, 1000), [const Color(0x00000000), const Color(0xB0000000)]));
    if (logo case final image?) {
      // The seahorse's own part of the icon.
      final source = Rect.fromLTRB(image.width * 0.245, image.height * 0.08, image.width * 0.755, image.height * 0.92);
      canvas.drawImageRect(image, source, Rect.fromLTWH(48, 44, 130 * source.width / source.height, 130), Paint()
        ..filterQuality = FilterQuality.high
        ..colorFilter = const ColorFilter.mode(Colors.white, BlendMode.srcIn));
    }
    if (title) {
      _text(canvas, tr('Your Top Songs'), 82, 640, FontWeight.w800);
      _text(canvas, '$year', 230, 725, FontWeight.w900);
    }
    canvas.restore();
  }

  void _text(Canvas canvas, String text, double size, double top, FontWeight weight) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: TextStyle(color: Colors.white, fontSize: size, fontWeight: weight, height: 1, letterSpacing: -size * 0.02)),
      textDirection: TextDirection.ltr,
    )..layout();
    canvas.save();
    canvas.translate(56, top);
    // A longer translation shrinks to fit.
    if (painter.width > 888) canvas.scale(888 / painter.width);
    painter.paint(canvas, Offset.zero);
    canvas.restore();
    painter.dispose();
  }

  @override
  bool shouldRepaint(TopSongsArt old) => old.year != year || old.logo != logo || old.title != title || old.plays != plays;

  static Future<ui.Image> loadLogo() async {
    final data = await rootBundle.load('assets/icon_foreground.png');
    final codec = await ui.instantiateImageCodec(data.buffer.asUint8List());
    final frame = await codec.getNextFrame();
    codec.dispose();
    return frame.image;
  }

  /// The cover as a PNG.
  static Future<Uint8List> png(int year, List<int> plays) async {
    final logo = await loadLogo();
    final recorder = ui.PictureRecorder();
    TopSongsArt(year, plays, logo: logo).paint(Canvas(recorder), const Size(1000, 1000));
    final picture = recorder.endRecording();
    final image = await picture.toImage(1000, 1000);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    picture.dispose();
    image.dispose();
    logo.dispose();
    return data!.buffer.asUint8List();
  }
}

/// Tells you, once, that the recap is ready. True when you want to see it.
Future<bool> showRecapReady(BuildContext context, int year) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => Dialog(
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              AspectRatio(aspectRatio: 1, child: CustomPaint(painter: TopSongsArt(year, const [9, 7, 8, 5, 6, 3, 4, 2], title: false), child: Center(
                child: Align(
                  alignment: const Alignment(-0.7, 0.75),
                  child: Text('$year', style: const TextStyle(color: Colors.white, fontSize: 68, fontWeight: FontWeight.w900, height: 1)),
                ),
              ))),
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 8),
                child: Text(tr('Your {0} recap is ready', ['$year']), textAlign: TextAlign.center, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Text(tr('Your year in music, from what you played in Arion.'), textAlign: TextAlign.center),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 8),
                child: SizedBox(width: double.infinity, child: FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(tr('See my recap')))),
              ),
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Not now'))),
              ),
            ]),
          ),
        ),
      ),
    ) ??
    false;
