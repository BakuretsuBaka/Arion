import 'dart:convert';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Your picture for a Jam, small enough to go along in its messages.
const _side = 128;
const _mostBytes = 12000;

/// The most letters a picture written as text has.
const profilePictureLength = 16000;

/// [square] as a small JPEG without anything the camera wrote into it (the
/// place it was taken, for one), as text. Null when it can't be read.
String? makeProfilePicture(Uint8List square) {
  try {
    final decoded = img.decodeImage(square);
    if (decoded == null) return null;
    final small = img.copyResize(decoded, width: _side, height: _side, interpolation: img.Interpolation.average)
      ..exif = img.ExifData()
      ..iccProfile = null
      ..textData = null;
    for (final quality in const [85, 70, 50, 30]) {
      final jpg = img.encodeJpg(small, quality: quality);
      if (jpg.length <= _mostBytes) return base64Encode(jpg);
    }
  } catch (_) {
    // Not a picture.
  }
  return null;
}

/// The picture [text] holds, from another device or a backup. Null unless it
/// is a small JPEG: a few bytes can claim to be a picture of any size.
Uint8List? readProfilePicture(Object? text) {
  if (text is! String || text.isEmpty || text.length > profilePictureLength) return null;
  try {
    final bytes = base64Decode(text);
    final info = img.JpegDecoder().startDecode(bytes);
    if (info == null || info.width < 1 || info.height < 1 || info.width > 256 || info.height > 256) return null;
    return bytes;
  } catch (_) {
    return null;
  }
}
