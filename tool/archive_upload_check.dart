/// Tries Arion's archive.org upload for real: a two-second tone and a plain
/// picture go into archive.org's test collection, which removes its items
/// after about 30 days. Your password is typed here and sent only to
/// archive.org; nothing of the sign-in is kept.
///
/// Run it in a terminal: dart tool/archive_upload_check.dart
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:arion/services/archive_upload.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;

/// Two seconds of a quiet 440 Hz tone as a WAV file.
Uint8List _tone() {
  const rate = 8000, samples = rate * 2;
  final data = ByteData(44 + samples * 2);
  void text(int at, String s) {
    for (var i = 0; i < s.length; i++) {
      data.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  text(0, 'RIFF');
  data.setUint32(4, 36 + samples * 2, Endian.little);
  text(8, 'WAVEfmt ');
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 1, Endian.little);
  data.setUint32(24, rate, Endian.little);
  data.setUint32(28, rate * 2, Endian.little);
  data.setUint16(32, 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  text(36, 'data');
  data.setUint32(40, samples * 2, Endian.little);
  for (var i = 0; i < samples; i++) {
    data.setInt16(44 + i * 2, (3000 * sin(2 * pi * 440 * i / rate)).round(), Endian.little);
  }
  return data.buffer.asUint8List();
}

Future<void> main() async {
  stdout.write('archive.org email: ');
  final email = stdin.readLineSync()?.trim() ?? '';
  stdout.write('Password (not shown): ');
  stdin.echoMode = false;
  final password = stdin.readLineSync() ?? '';
  stdin.echoMode = true;
  stdout.writeln();
  if (email.isEmpty || password.isEmpty) return;

  final client = http.Client();
  final folder = await Directory.systemTemp.createTemp('arion-upload-check');
  try {
    final login = await client.post(Uri.parse('https://archive.org/services/xauthn/?op=login'), body: {'email': email, 'password': password});
    final values = (jsonDecode(login.body) as Map)['values'] as Map?;
    final s3 = values?['s3'] as Map?;
    if (s3?['access'] is! String || s3?['secret'] is! String) {
      stdout.writeln('Sign-in failed: ${values?['reason'] ?? 'no upload keys in the answer'}');
      exitCode = 1;
      return;
    }
    final title = 'Arion upload test ${DateTime.now().millisecondsSinceEpoch ~/ 1000}';
    final identifier = await ArchiveUpload.freeIdentifier(ArchiveUpload.identifierFor(title), client: client);
    final details = ArchiveDetails(
      title: title,
      identifier: identifier,
      description: '$title\nÄ second line, to check accents & <breaks>',
      tags: const ['music', 'test tone', 'Arion'],
      creator: 'Arion Tést',
      date: '2026',
    );
    final auth = 'LOW ${s3!['access']}:${s3['secret']}';
    final tone = await File('${folder.path}/tone.wav').writeAsBytes(_tone());
    final cover = await File('${folder.path}/cover.jpg')
        .writeAsBytes(img.encodeJpg(img.fill(img.Image(width: 600, height: 600), color: img.ColorRgb8(200, 60, 120))));
    stdout.writeln('Uploading…');
    await ArchiveUpload.put(tone, '01 Test tone.wav', details: details, auth: auth, derive: false, collection: 'test_collection', client: client);
    await ArchiveUpload.put(cover, 'cover.jpg', details: details, auth: auth, derive: true, collection: 'test_collection', client: client);
    stdout.writeln('Done: ${ArchiveUpload.itemPage(identifier)}');
  } catch (e) {
    stdout.writeln('Failed: $e');
    exitCode = 1;
  } finally {
    client.close();
    await folder.delete(recursive: true);
  }
}
