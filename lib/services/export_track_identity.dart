import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// A stable library key in an exported copy, with no source URL or local path.
class ExportTrackIdentity {
  static const _keyLength = 64;
  static final _keyPattern = RegExp(r'^[0-9a-f]{64}$');
  static const _id3Name = 'ARION_TRACK_ID';
  static const _flacApp = 'Ario';
  static const _uuid = [
    0xcd,
    0x40,
    0xbc,
    0x88,
    0xee,
    0x74,
    0x47,
    0xbf,
    0xb3,
    0x45,
    0x4d,
    0xb7,
    0x2f,
    0x8a,
    0x14,
    0x7c,
  ];

  static String keyFor(String trackId) =>
      sha256.convert(utf8.encode(trackId)).toString();

  static bool supports(String path) => switch (_extension(path)) {
    '.mp3' || '.flac' || '.m4a' || '.mp4' => true,
    _ => false,
  };

  static String _extension(String path) => p.extension(path).toLowerCase();

  /// Only the staging copy is changed. Unsupported layouts can still export.
  static Future<void> write(String path, String trackId) async {
    if (!supports(path)) return;
    await Isolate.run(() {
      final file = File(path);
      final key = keyFor(trackId).codeUnits;
      switch (_extension(path)) {
        case '.mp3':
          _writeMp3(file, key);
        case '.flac':
          _writeFlac(file, key);
        case '.m4a':
        case '.mp4':
          _writeMp4(file, key);
      }
    });
  }

  static String? read(String path) {
    try {
      final file = File(path).openSync();
      try {
        return switch (_extension(path)) {
          '.mp3' => _readMp3(file),
          '.flac' => _readFlac(file),
          '.m4a' || '.mp4' => _readMp4(file),
          _ => null,
        };
      } finally {
        file.closeSync();
      }
    } on FileSystemException {
      return null;
    }
  }

  static String? _readKey(Uint8List bytes, List<int> prefix) {
    if (bytes.length != prefix.length + _keyLength) return null;
    for (var i = 0; i < prefix.length; i++) {
      if (bytes[i] != prefix[i]) return null;
    }
    final key = String.fromCharCodes(bytes, prefix.length);
    return _keyPattern.hasMatch(key) ? key : null;
  }

  // MP3 custom text frame (ID3v2.3 or v2.4). Insert it before the original
  // frames so their text encoding, padding and artwork are preserved.
  static final _id3Prefix = [0, ..._id3Name.codeUnits, 0];

  static void _writeMp3(File file, List<int> key) {
    final bytes = file.readAsBytesSync();
    final hasTag = bytes.length >= 10 && _type(bytes, 0, 3) == 'ID3';
    if (!hasTag &&
        (bytes.length < 2 || bytes[0] != 0xff || bytes[1] & 0xe0 != 0xe0)) {
      return;
    }
    final version = hasTag ? bytes[3] : 4;
    if ((version != 3 && version != 4) || (hasTag && bytes[5] != 0)) return;
    final tagSize = hasTag ? _syncSafeValue(bytes, 6) : 0;
    if (hasTag && (tagSize < 0 || tagSize > bytes.length - 10)) return;

    final payload = [..._id3Prefix, ...key];
    final frameSize = 10 + payload.length;
    final previousSize = _id3FrameSize(bytes, version, tagSize);
    final updatedSize = tagSize + frameSize - previousSize;
    if (updatedSize >= 1 << 28) return;
    final header = hasTag ? bytes.sublist(0, 6) : [73, 68, 51, version, 0, 0];
    _rewrite(file, [
      header,
      _syncSafeBytes(updatedSize),
      'TXXX'.codeUnits,
      version == 4 ? _syncSafeBytes(payload.length) : _uint32(payload.length),
      [0, 0],
      payload,
      Uint8List.sublistView(bytes, hasTag ? 10 + previousSize : 0),
    ]);
  }

  static int _id3FrameSize(Uint8List bytes, int version, int tagSize) {
    const headerSize = 10;
    final payloadSize = _id3Prefix.length + _keyLength;
    final frameSize = headerSize + payloadSize;
    if (tagSize < frameSize || bytes.length < headerSize + frameSize) return 0;
    if (_type(bytes, 10, 14) != 'TXXX' || bytes[18] != 0 || bytes[19] != 0) {
      return 0;
    }
    final size = version == 4
        ? _syncSafeValue(bytes, 14)
        : ByteData.sublistView(bytes).getUint32(14);
    if (size != payloadSize) return 0;
    return _readKey(Uint8List.sublistView(bytes, 20, 20 + size), _id3Prefix) ==
            null
        ? 0
        : frameSize;
  }

  static String? _readMp3(RandomAccessFile file) {
    final bytes = file.readSync(20 + _id3Prefix.length + _keyLength);
    if (bytes.length < 20 ||
        _type(bytes, 0, 3) != 'ID3' ||
        (bytes[3] != 3 && bytes[3] != 4) ||
        bytes[5] != 0 ||
        _id3FrameSize(bytes, bytes[3], _syncSafeValue(bytes, 6)) == 0) {
      return null;
    }
    return _readKey(Uint8List.sublistView(bytes, 20), _id3Prefix);
  }

  static int _syncSafeValue(Uint8List data, int start) {
    var value = 0;
    for (var i = start; i < start + 4; i++) {
      if (data[i] >= 128) return -1;
      value = (value << 7) | data[i];
    }
    return value;
  }

  static List<int> _syncSafeBytes(int value) => [
    for (final shift in [21, 14, 7, 0]) (value >> shift) & 127,
  ];

  // FLAC APPLICATION metadata block after the required STREAMINFO block.
  static final _flacPrefix = [..._flacApp.codeUnits, ..._uuid];
  static const _streamInfoEnd = 42;

  static bool _hasFlacStreamInfo(Uint8List bytes) =>
      bytes.length >= _streamInfoEnd &&
      _type(bytes, 0, 4) == 'fLaC' &&
      (ByteData.sublistView(bytes).getUint32(4) & 0x7fffffff) == 34;

  static void _writeFlac(File file, List<int> key) {
    final bytes = file.readAsBytesSync();
    if (!_hasFlacStreamInfo(bytes)) return;
    final lastBlock = bytes[4] & 128;
    final previous = _flacBlock(bytes);
    bytes[4] &= 127;
    final end = _streamInfoEnd + 4 + _flacPrefix.length + _keyLength;
    final last = previous != null ? bytes[_streamInfoEnd] & 128 : lastBlock;
    _rewrite(file, [
      Uint8List.sublistView(bytes, 0, _streamInfoEnd),
      _uint32(((2 | last) << 24) | (_flacPrefix.length + _keyLength)),
      _flacPrefix,
      key,
      Uint8List.sublistView(bytes, previous == null ? _streamInfoEnd : end),
    ]);
  }

  static String? _flacBlock(Uint8List bytes) {
    final end = _streamInfoEnd + 4 + _flacPrefix.length + _keyLength;
    if (!_hasFlacStreamInfo(bytes) ||
        bytes[4] & 128 != 0 ||
        bytes.length < end ||
        (ByteData.sublistView(bytes).getUint32(_streamInfoEnd) & 0x7fffffff) !=
            ((2 << 24) | (_flacPrefix.length + _keyLength))) {
      return null;
    }
    return _readKey(
      Uint8List.sublistView(bytes, _streamInfoEnd + 4, end),
      _flacPrefix,
    );
  }

  static String? _readFlac(RandomAccessFile file) => _flacBlock(
    file.readSync(_streamInfoEnd + 4 + _flacPrefix.length + _keyLength),
  );

  // A top-level MP4 UUID box can be appended without moving any media offsets.
  static final _mp4Prefix = [
    ..._uint32(8 + _uuid.length + _keyLength),
    ...'uuid'.codeUnits,
    ..._uuid,
  ];

  static void _writeMp4(File file, List<int> key) {
    final end = file.lengthSync();
    final tagSize = _mp4Prefix.length + _keyLength;
    final source = file.openSync();
    late final bool replace;
    try {
      if (!_hasClosedMp4Boxes(source, end)) return;
      replace = _readMp4(source) != null;
    } finally {
      source.closeSync();
    }
    final output = file.openSync(mode: FileMode.append);
    try {
      output.setPositionSync(replace ? end - tagSize : end);
      output.writeFromSync([..._mp4Prefix, ...key]);
    } finally {
      output.closeSync();
    }
  }

  static bool _hasClosedMp4Boxes(RandomAccessFile file, int end) {
    var at = 0;
    while (at + 8 <= end) {
      file.setPositionSync(at);
      final header = file.readSync(8);
      if (header.length < 8 || (at == 0 && _type(header, 4, 8) != 'ftyp')) {
        return false;
      }
      var size = ByteData.sublistView(header).getUint32(0);
      var headerSize = 8;
      if (size == 1) {
        final extended = file.readSync(8);
        if (extended.length < 8) return false;
        size = ByteData.sublistView(extended).getUint64(0);
        headerSize = 16;
      }
      if (size < headerSize || size > end - at) return false;
      at += size;
    }
    return at > 0 && at == end;
  }

  static String? _readMp4(RandomAccessFile file) {
    final size = _mp4Prefix.length + _keyLength;
    final start = file.lengthSync() - size;
    if (start < 8) return null;
    file.setPositionSync(0);
    final header = file.readSync(8);
    if (header.length < 8 || _type(header, 4, 8) != 'ftyp') return null;
    file.setPositionSync(start);
    return _readKey(file.readSync(size), _mp4Prefix);
  }

  static String _type(Uint8List bytes, int start, int end) =>
      String.fromCharCodes(bytes, start, end);

  static Uint8List _uint32(int value) =>
      (ByteData(4)..setUint32(0, value)).buffer.asUint8List();

  static void _rewrite(File file, List<List<int>> parts) {
    final bytes = BytesBuilder(copy: false);
    for (final part in parts) {
      bytes.add(part);
    }
    file.writeAsBytesSync(bytes.takeBytes());
  }
}
