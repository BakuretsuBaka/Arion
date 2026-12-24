import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show Hmac, sha256;
import 'package:cryptography/cryptography.dart' show Chacha20, Mac, SecretBox, SecretBoxAuthenticationError, SecretKey;

/// Encrypts what paired devices send each other (ChaCha20-Poly1305), so
/// nobody else on the Wi-Fi can read or change it.
///
/// Every message gets a key of its own ([sealKey] with a label holding fresh
/// random numbers) and is cut into frames, so a whole song can be sent without
/// holding it in memory. A frame is a 4-byte length, the encrypted bytes and
/// their 16-byte tag. The last one is marked, so one cut off is noticed.

const _chunk = 64 * 1024;
const _tag = 16;
const _last = 0x80000000;

final _cipher = Chacha20.poly1305Aead();

/// Not what the other device sealed: changed, cut short, or another key.
class SealedException implements Exception {
  const SealedException();
}

/// The key for the one message [label] describes.
List<int> sealKey(String pairKey, String label) =>
    Hmac(sha256, utf8.encode(pairKey)).convert(utf8.encode('seal\n$label')).bytes;

/// Each frame's number; a key is never used for two messages.
Uint8List _nonce(int frame) => (ByteData(12)..setUint32(8, frame)).buffer.asUint8List();

Stream<List<int>> seal(List<int> key, Stream<List<int>> plain) async* {
  final secret = SecretKey(key);
  var number = 0;
  Future<Uint8List> frame(List<int> data, bool last) async {
    final box = await _cipher.encrypt(data, secretKey: secret, nonce: _nonce(number++), aad: [last ? 1 : 0]);
    final out = Uint8List(4 + data.length + _tag);
    ByteData.sublistView(out).setUint32(0, data.length | (last ? _last : 0));
    out.setAll(4, box.cipherText);
    out.setAll(4 + data.length, box.mac.bytes);
    return out;
  }

  final held = BytesBuilder();
  await for (final piece in plain) {
    held.add(piece);
    if (held.length <= _chunk) continue;
    final all = held.takeBytes();
    var at = 0;
    // Something stays back: only the end knows which frame is the last.
    for (; all.length - at > _chunk; at += _chunk) {
      yield await frame(Uint8List.sublistView(all, at, at + _chunk), false);
    }
    held.add(Uint8List.sublistView(all, at));
  }
  yield await frame(held.takeBytes(), true);
}

Stream<List<int>> unseal(List<int> key, Stream<List<int>> sealed) async* {
  final secret = SecretKey(key);
  var number = 0, need = 4;
  var done = false;
  final held = BytesBuilder();
  await for (final piece in sealed) {
    held.add(piece);
    if (held.length < need) continue;
    final all = held.takeBytes();
    var at = 0;
    while (true) {
      need = 4;
      if (all.length - at < need) break;
      final word = ByteData.sublistView(all, at, at + 4).getUint32(0);
      final length = word & (_last - 1);
      if (done || length > _chunk) throw const SealedException();
      need = 4 + length + _tag;
      if (all.length - at < need) break;
      final box = SecretBox(
        Uint8List.sublistView(all, at + 4, at + 4 + length),
        nonce: _nonce(number++),
        mac: Mac(all.sublist(at + 4 + length, at + need)),
      );
      final List<int> data;
      try {
        data = await _cipher.decrypt(box, secretKey: secret, aad: [word & _last != 0 ? 1 : 0]);
      } on SecretBoxAuthenticationError {
        throw const SealedException();
      }
      done = word & _last != 0;
      at += need;
      if (data.isNotEmpty) yield data;
    }
    held.add(Uint8List.sublistView(all, at));
  }
  if (!done || held.isNotEmpty) throw const SealedException();
}

Future<Uint8List> _collect(Stream<List<int>> stream) async =>
    (await stream.fold(BytesBuilder(copy: false), (b, part) => b..add(part))).takeBytes();

Future<Uint8List> sealBytes(List<int> key, List<int> plain) => _collect(seal(key, Stream.value(plain)));

Future<Uint8List> unsealBytes(List<int> key, List<int> sealed) => _collect(unseal(key, Stream.value(sealed)));
