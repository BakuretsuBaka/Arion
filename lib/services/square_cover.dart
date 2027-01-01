import 'dart:math';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../core/track.dart';
import '../sources/archive.dart';

/// A picture the right way up, ready to have a square cut out of it.
typedef Picture = ({Uint8List jpg, int width, int height});

/// Reads [bytes], at most 2000 pixels a side. Null when it isn't a picture
/// that can be read.
Picture? readPicture(Uint8List bytes) {
  try {
    final decoded = img.decodeImage(bytes);
    if (decoded == null) return null;
    // Phone photos are often stored sideways with a note saying so.
    var upright = img.bakeOrientation(decoded);
    if (max(upright.width, upright.height) > 2000) {
      upright = upright.width > upright.height
          ? img.copyResize(upright, width: 2000, interpolation: img.Interpolation.average)
          : img.copyResize(upright, height: 2000, interpolation: img.Interpolation.average);
    }
    return (jpg: img.encodeJpg(upright, quality: 92), width: upright.width, height: upright.height);
  } catch (_) {
    return null;
  }
}

/// The square of [picture] from ([x], [y]) with sides of [side] pixels as a
/// cover: at most 1000 pixels a side, as JPEG.
Uint8List cutSquare(({Picture picture, int x, int y, int side}) cut) {
  final decoded = img.decodeJpg(cut.picture.jpg)!;
  var square = img.copyCrop(decoded, x: cut.x, y: cut.y, width: cut.side, height: cut.side);
  if (cut.side > 1000) square = img.copyResize(square, width: 1000, height: 1000, interpolation: img.Interpolation.average);
  return img.encodeJpg(square, quality: 90);
}

/// [bytes] cut to its middle square. Null when it isn't a picture.
Uint8List? squareCover(Uint8List bytes) {
  final picture = readPicture(bytes);
  if (picture == null) return null;
  final side = min(picture.width, picture.height);
  return cutSquare((picture: picture, x: (picture.width - side) ~/ 2, y: (picture.height - side) ~/ 2, side: side));
}

/// Whether [bytes] is a picture that is clearly not square. Only its first
/// lines are read.
bool notSquare(Uint8List bytes) {
  try {
    final info = img.findDecoderForData(bytes)?.startDecode(bytes);
    if (info == null || info.width <= 0 || info.height <= 0) return false;
    return max(info.width, info.height) > min(info.width, info.height) * 1.05;
  } catch (_) {
    return false;
  }
}

/// Whether [t]'s picture is a video's frame: from YouTube, another video
/// site, or a video file on archive.org.
bool hasVideoFrame(Track t) =>
    t.origin == TrackOrigin.youtube ||
    t.origin == TrackOrigin.site ||
    (t.origin == TrackOrigin.archive && ArchiveSource.isVideoFile(t.uri ?? ''));

/// A video's wide frame cut to its middle square, as the player shows it. A
/// picture that is square or nearly so is a proper cover and is returned as it
/// is, and so is one that can't be read.
Uint8List cropWideCover(Uint8List bytes) {
  final picture = readPicture(bytes);
  if (picture == null || picture.width < picture.height * 1.2) return bytes;
  return cutSquare((picture: picture, x: (picture.width - picture.height) ~/ 2, y: 0, side: picture.height));
}
