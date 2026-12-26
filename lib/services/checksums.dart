import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

/// Checks for files Arion downloads and then runs (app updates, yt-dlp):
/// the file must be complete and match the SHA-256 its publisher lists.

class ChecksumException implements Exception {
  const ChecksumException(this.message);
  final String message;
  @override
  String toString() => message;
}

Future<String> fileSha256(File file) async => (await sha256.bind(file.openRead()).first).toString();

/// The hash for [fileName] in a `sha256sum`-style list (`<hex>  <name>` or
/// `<hex> *<name>` per line), or null if it isn't listed.
String? sha256From(String sums, String fileName) {
  for (final line in const LineSplitter().convert(sums)) {
    final m = RegExp(r'^([0-9a-fA-F]{64}) [ *](.+)$').firstMatch(line.trim());
    if (m != null && m.group(2) == fileName) return m.group(1)!.toLowerCase();
  }
  return null;
}

/// The hex hash in a GitHub release asset's `digest` field (`sha256:<hex>`).
String? sha256FromGitHubDigest(Object? digest) {
  if (digest is! String || !digest.startsWith('sha256:')) return null;
  final hex = digest.substring(7).toLowerCase();
  return RegExp(r'^[0-9a-f]{64}$').hasMatch(hex) ? hex : null;
}

/// The checksum of [name] in a `sha256sum` list.
String? sha256FromList(String list, String name) {
  for (final line in list.split('\n')) {
    final match = RegExp(r'^([0-9a-fA-F]{64}) [ *](.+)$').firstMatch(line.trimRight());
    if (match != null && match[2] == name) return match[1]!.toLowerCase();
  }
  return null;
}

/// Throws unless [file] has [expected] bytes (when known) and hashes to
/// [expectedSha256].
Future<void> verifyDownload(File file, {int? expectedBytes, required String expectedSha256}) async {
  if (expectedBytes != null && expectedBytes > 0) {
    final size = await file.length();
    if (size != expectedBytes) {
      throw ChecksumException('Download incomplete ($size of $expectedBytes bytes)');
    }
  }
  final actual = await fileSha256(file);
  if (actual != expectedSha256.toLowerCase()) {
    throw const ChecksumException('Download is damaged or was changed (checksum mismatch)');
  }
}
