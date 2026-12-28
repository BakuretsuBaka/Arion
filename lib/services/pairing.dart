import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// Pairing two devices with the code one of them shows (SPAKE2 in the 2048-bit
/// group of RFC 3526). What goes over the network says nothing about the code
/// or the key, and whoever steps in between gets one guess at the code, which
/// the other side counts.
final _prime = BigInt.parse(
  'FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74'
  '020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B302B0A6DF25F1437'
  '4FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED'
  'EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF05'
  '98DA48361C55D39A69163FA8FD24CF5F83655D23DCA3AD961C62F356208552BB'
  '9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B'
  'E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF695581718'
  '3995497CEA956AE515D2261898FA051015728E5A8AACAA68FFFFFFFFFFFFFFFF',
  radix: 16,
);

/// A group element nobody knows the logarithm of: made from a hash, squared.
BigInt _element(String label) {
  final hex = [for (var i = 0; i < 8; i++) '${sha256.convert(utf8.encode('$label|$i'))}'].join();
  return BigInt.parse(hex, radix: 16).modPow(BigInt.two, _prime);
}

final _mine = _element('arion pairing: the one who types');
final _theirs = _element('arion pairing: the one who shows');

/// One side of one pairing. [typing] is the device the code is typed on.
class Pairing {
  Pairing(int code, {required this.typing}) : _code = BigInt.parse('${sha256.convert(utf8.encode('arion pairing|$code'))}', radix: 16) {
    final random = Random.secure();
    _secret = BigInt.parse([for (var i = 0; i < 32; i++) random.nextInt(256).toRadixString(16).padLeft(2, '0')].join(), radix: 16);
    public = (BigInt.two.modPow(_secret, _prime) * (typing ? _mine : _theirs).modPow(_code, _prime) % _prime).toRadixString(16);
  }

  final bool typing;
  final BigInt _code;
  late final BigInt _secret;

  /// What the other side is told.
  late final String public;

  /// The key both arrive at with the same code, over everything said:
  /// [who] is each side's id, name and so on, the typing one first.
  String key(String other, List<Object> who) {
    final value = BigInt.parse(other, radix: 16);
    if (value <= BigInt.one || value >= _prime - BigInt.one) throw const FormatException();
    final mask = (typing ? _theirs : _mine).modPow(_code, _prime);
    final shared = (value * mask.modInverse(_prime) % _prime).modPow(_secret, _prime);
    final transcript = jsonEncode(['arion pair 2', ...who, typing ? public : other, typing ? other : public]);
    return '${sha256.convert(utf8.encode('$transcript|${shared.toRadixString(16)}|${_code.toRadixString(16)}'))}';
  }

  /// What shows the other side that this one has the same key.
  static String proof(String key, String as) => '${Hmac(sha256, utf8.encode(key)).convert(utf8.encode(as))}';
}
