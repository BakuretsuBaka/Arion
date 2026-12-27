import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:qr/qr.dart';
import 'package:share_plus/share_plus.dart';

import '../core/errors.dart';
import '../core/track.dart';
import '../l10n/tr.dart';
import '../services/podcast_share.dart';
import '../services/settings.dart';
import '../services/sharing.dart';
import '../services/user_library.dart';
import 'widgets/track_actions.dart' show toast;
import '../services/share_origin.dart';

/// Shows [track]'s Arion code, to be scanned or sent.
Future<void> showSongCode(BuildContext context, Track track) async {
  final String code;
  if (track.isPodcast) {
    final found = await podcastCode(context, track);
    if (!context.mounted) return;
    if (found == null) return toast(context, tr('There’s no link for this episode that fits in a code'));
    code = found;
  } else {
    code = songCode(track, codeLink(track, context.read<UserLibrary>(), context.read<SettingsService?>()));
  }
  return showDialog(context: context, builder: (_) => _SongCodeDialog(title: track.title, artist: track.artist, code: code,
      copied: track.isPodcast ? tr('Link copied') : tr('Song link copied')));
}

/// Shows the code of a page (see [pageCode]), or says there is none.
Future<void> showPageCode(BuildContext context, {required String? code, required String title, String subtitle = ''}) async {
  if (code == null) return toast(context, tr('This page has no link that fits in a code'));
  return showDialog(context: context, builder: (_) => _SongCodeDialog(title: title, artist: subtitle, code: code, copied: tr('Link copied')));
}

/// The size of the card [SongCodePainter] draws for a title of one line.
const songCodeSize = Size(340, 456);

/// The accent, darkened until it stands [ratio] : 1 against white.
Color _onWhite(Color accent, double ratio) {
  var c = HSLColor.fromColor(accent);
  while (1.05 / (c.toColor().computeLuminance() + 0.05) < ratio && c.lightness > 0) {
    c = c.withLightness((c.lightness - 0.01).clamp(0.0, 1.0));
  }
  return c.toColor();
}

/// The seahorse, with its pixels' opacity so the dots can make room for it.
class SongCodeLogo {
  const SongCodeLogo(this.image, this.rgba);
  final ui.Image image;
  final ByteData rgba;

  static Future<SongCodeLogo> load() async {
    final data = await rootBundle.load('assets/icon_foreground.png');
    final codec = await ui.instantiateImageCodec(data.buffer.asUint8List(), targetWidth: 368);
    final image = (await codec.getNextFrame()).image;
    codec.dispose();
    return SongCodeLogo(image, (await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba))!);
  }

  bool solidAt(double x, double y) {
    final px = (x * image.width).floor().clamp(0, image.width - 1);
    final py = (y * image.height).floor().clamp(0, image.height - 1);
    return rgba.getUint8((py * image.width + px) * 4 + 3) > 60;
  }
}

/// The card: a black code around the seahorse, with the song's name under it.
/// The seahorse, the outline and the lettering take the accent colour.
class SongCodePainter extends CustomPainter {
  SongCodePainter({required this.code, required this.title, required this.artist, required this.accent,
      required this.label, required this.logo, this.fontFamily});

  final String code, title, artist, label;
  final Color accent;
  final SongCodeLogo logo;
  final String? fontFamily;

  TextPainter _text(String text, TextStyle style, {int? maxLines = 1}) => TextPainter(
        text: TextSpan(text: text, style: style.copyWith(fontFamily: fontFamily)),
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.center,
        maxLines: maxLines,
        ellipsis: maxLines == null ? null : '…',
      )..layout(minWidth: 292, maxWidth: 292);

  /// The title, on as many lines as it takes.
  TextPainter _title() => _text(title, const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w800), maxLines: null);

  /// How much taller than its first line the title is.
  double _extra(TextPainter title) => title.height - title.computeLineMetrics().first.height;

  /// The card grows with the title.
  Size get size {
    final painter = _title();
    final extra = _extra(painter);
    painter.dispose();
    return Size(songCodeSize.width, songCodeSize.height + extra);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final box = RRect.fromRectAndRadius(Offset.zero & this.size, const Radius.circular(28));
    canvas.drawRRect(box, Paint()..color = const Color(0xFF14141C));
    canvas.drawRRect(box.deflate(1), Paint()..color = accent..style = PaintingStyle.stroke..strokeWidth = 2);
    // The code is always dark on white, whatever the theme: cameras need it.
    canvas.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(24, 24, 292, 292), const Radius.circular(20)),
        Paint()..color = Colors.white);

    final qr = QrImage(QrCode.fromData(data: code, errorCorrectLevel: QrErrorCorrectLevel.Q));
    final n = qr.moduleCount, m = 256 / n;
    const origin = Offset(42, 42);
    const area = Rect.fromLTWH(124, 124, 92, 92);
    final margin = m * 1.35, step = margin / 5;

    // Whether the logo, with a margin around it, reaches this spot.
    bool nearLogo(Offset at) {
      if (!area.inflate(margin).contains(at)) return false;
      for (var dy = -margin; dy <= margin; dy += step) {
        for (var dx = -margin; dx <= margin; dx += step) {
          final point = at + Offset(dx, dy);
          if (dx * dx + dy * dy <= margin * margin && area.contains(point) &&
              logo.solidAt((point.dx - area.left) / area.width, (point.dy - area.top) / area.height)) {
            return true;
          }
        }
      }
      return false;
    }

    bool inEye(int row, int column) => (row < 7 && (column < 7 || column >= n - 7)) || (row >= n - 7 && column < 7);
    const ink = Colors.black;
    final dot = Paint()..color = ink;
    for (var row = 0; row < n; row++) {
      for (var column = 0; column < n; column++) {
        if (inEye(row, column) || !qr.isDark(row, column)) continue;
        final at = origin + Offset((column + 0.5) * m, (row + 0.5) * m);
        if (!nearLogo(at)) canvas.drawCircle(at, m * 0.47, dot);
      }
    }
    for (final (row, column) in [(0, 0), (0, n - 7), (n - 7, 0)]) {
      final at = origin + Offset((column + 3.5) * m, (row + 3.5) * m);
      canvas.drawCircle(at, 3 * m, Paint()..color = ink..style = PaintingStyle.stroke..strokeWidth = m);
      canvas.drawCircle(at, 1.6 * m, dot);
    }
    final image = logo.image;
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      area,
      Paint()
        ..filterQuality = FilterQuality.high
        // The accent itself, unless it would vanish on white.
        ..colorFilter = ColorFilter.mode(_onWhite(accent, 2.2), BlendMode.srcIn),
    );

    void line(TextPainter painter, double y) {
      painter.paint(canvas, Offset((songCodeSize.width - painter.width) / 2, y));
      painter.dispose();
    }

    final name = _title();
    final extra = _extra(name);
    line(name, 334);
    line(_text(artist, const TextStyle(color: Color(0xFFB3B3BE), fontSize: 15)), 366 + extra);
    line(_text(label, TextStyle(color: _onDark(accent), fontSize: 11, letterSpacing: 3, fontWeight: FontWeight.w700)), 414 + extra);
  }

  /// The accent, lightened until the lettering can be read on the card.
  static Color _onDark(Color accent) {
    var c = HSLColor.fromColor(accent);
    while (c.toColor().computeLuminance() < 0.12 && c.lightness < 1) {
      c = c.withLightness((c.lightness + 0.01).clamp(0.0, 1.0));
    }
    return c.toColor();
  }

  /// The card as a PNG, three times the size.
  Future<Uint8List> png() async {
    final card = size;
    final recorder = ui.PictureRecorder();
    paint(Canvas(recorder)..scale(3), card);
    final picture = recorder.endRecording();
    final image = await picture.toImage((card.width * 3).ceil(), (card.height * 3).ceil());
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    picture.dispose();
    return data!.buffer.asUint8List();
  }

  @override
  bool shouldRepaint(SongCodePainter old) => old.code != code || old.accent != accent || old.title != title || old.artist != artist;
}

class _SongCodeDialog extends StatefulWidget {
  const _SongCodeDialog({required this.title, required this.artist, required this.code, required this.copied});

  final String title, artist, code, copied;

  @override
  State<_SongCodeDialog> createState() => _SongCodeDialogState();
}

class _SongCodeDialogState extends State<_SongCodeDialog> {
  late final _logo = SongCodeLogo.load();

  Future<void> _save(SongCodePainter painter) async {
    try {
      final name = 'Arion code.png';
      final bytes = await painter.png();
      if (Platform.isAndroid || Platform.isIOS) {
        final file = File(p.join((await getTemporaryDirectory()).path, name));
        await file.writeAsBytes(bytes);
        await SharePlus.instance.share(ShareParams(sharePositionOrigin: shareOrigin, files: [XFile(file.path, mimeType: 'image/png')]));
        return;
      }
      final saved = await FilePicker.saveFile(fileName: name, bytes: bytes);
      if (saved != null && mounted) toast(context, tr('Picture saved'));
    } catch (e) {
      logError('Could not save an Arion code', e);
      if (mounted) toast(context, tr('Couldn’t save the picture'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final accent = context.select((SettingsService s) => s.accent);
    final phone = Platform.isAndroid || Platform.isIOS;
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(20),
      child: FutureBuilder(
        future: _logo,
        builder: (context, loaded) {
          final logo = loaded.data;
          if (logo == null) return SizedBox.fromSize(size: songCodeSize);
          final painter = SongCodePainter(
            code: widget.code,
            title: widget.title,
            artist: widget.artist,
            accent: accent,
            label: tr('Scan with Arion').toUpperCase(),
            logo: logo,
            fontFamily: Theme.of(context).textTheme.bodyMedium?.fontFamily,
          );
          return FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              CustomPaint(size: painter.size, painter: painter),
              const SizedBox(height: 12),
              Row(mainAxisSize: MainAxisSize.min, children: [
                FilledButton(
                  onPressed: () => shareText(context, widget.code, copied: widget.copied),
                  child: Text(phone ? tr('Share') : tr('Copy link')),
                ),
                const SizedBox(width: 8),
                FilledButton.tonal(onPressed: () => _save(painter), child: Text(tr('Save picture'))),
              ]),
            ]),
          );
        },
      ),
    );
  }
}
