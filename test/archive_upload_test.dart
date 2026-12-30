import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/archive_prepare.dart';
import 'package:arion/services/archive_upload.dart';
import 'package:arion/services/lyrics.dart';
import 'package:arion/ui/upload_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Track _song(String title, {String artist = 'The Testers', String album = 'Trials', int? number, int? year}) => Track(
      id: 'local:/music/$title.ogg',
      title: title,
      artist: artist,
      album: album,
      origin: TrackOrigin.local,
      path: '/music/$title.ogg',
      trackNumber: number,
      year: year,
      genres: const ['Pop'],
    );

void main() {
  test('an address is made of the title, also for accents and other scripts', () {
    expect(ArchiveUpload.identifierFor("The Testers - Don't Stop Überall!"), 'the-testers-dont-stop-ueberall');
    final other = ArchiveUpload.identifierFor('Привет');
    expect(ArchiveUpload.validIdentifier(other), isTrue);
    expect(other, isNot(ArchiveUpload.identifierFor('Пока')));
    expect(ArchiveUpload.validIdentifier(ArchiveUpload.identifierFor('a' * 200)), isTrue);
  });

  test('a file name has no characters an address would trip over', () {
    expect(ArchiveUpload.fileName('Who? / Me #1', '.MP3', number: 3), '03 Who Me 1.mp3');
    expect(ArchiveUpload.fileName('...', '.flac'), 'song.flac');
  });

  test('a taken address gets a number', () async {
    final client = MockClient((r) async => http.Response(r.url.path.endsWith('/abcde') ? '{"metadata":{}}' : '{}', 200));
    expect(await ArchiveUpload.freeIdentifier('abcde', client: client), 'abcde-2');
  });

  test('the upload page is filled in for a song and for an album', () {
    final song = archiveDraft([_song('First', year: 2001)]);
    expect(song.title, 'The Testers - First');
    expect(song.identifier, 'the-testers-first');
    expect(song.creator, 'The Testers');
    expect(song.tags, ['music', 'Pop', 'The Testers']);
    expect(song.date, '2001');
    final album = archiveDraft([_song('First'), _song('Second')], album: 'Trials');
    expect(album.title, 'The Testers - Trials');
    expect(album.description, 'The Testers - Trials\n1. First\n2. Second');
  });

  test('metadata outside ASCII goes in the uri() form', () {
    final headers = ArchiveUpload.metadataHeaders(const ArchiveDetails(title: 'Überall', identifier: 'ueberall', tags: ['music', 'pop'], description: 'a\nb'));
    expect(headers['x-archive-meta-title'], 'uri(%C3%9Cberall)');
    expect(headers['x-archive-meta-description'], 'a<br>b');
    expect(headers['x-archive-meta02-subject'], 'pop');
    // Kept as text, not taken for a tag.
    expect(ArchiveUpload.metadataHeaders(const ArchiveDetails(title: 'T', identifier: 'trial', description: 'A <Remix> & more'))['x-archive-meta-description'],
        'A &lt;Remix&gt; &amp; more');
    expect(headers['x-archive-meta01-collection'], 'opensource_audio');
  });

  test('a file is put with your keys, which only follow a redirect within archive.org', () async {
    final folder = await Directory.systemTemp.createTemp('put');
    addTearDown(() => folder.delete(recursive: true));
    final file = await File('${folder.path}/a.mp3').writeAsString('sound');
    const details = ArchiveDetails(title: 'Trial', identifier: 'trial-one');
    final asked = <http.Request>[];
    var to = 'https://ia1.s3.us.archive.org/trial-one/a.mp3';
    final client = MockClient((r) async {
      asked.add(r);
      return asked.length == 1 ? http.Response('', 307, headers: {'location': to}) : http.Response('', 200);
    });
    await ArchiveUpload.put(file, 'a.mp3', details: details, auth: 'LOW a:b', derive: true, client: client);
    expect(asked.map((r) => r.url.host), ['s3.us.archive.org', 'ia1.s3.us.archive.org']);
    expect(asked.last.body, 'sound');
    expect(asked.last.headers['authorization'], 'LOW a:b');

    asked.clear();
    to = 'https://example.com/steal';
    await expectLater(ArchiveUpload.put(file, 'a.mp3', details: details, auth: 'LOW a:b', derive: true, client: client), throwsA(isA<HttpException>()));
    expect(asked, hasLength(1));
  });

  test('a full queue at archive.org is tried again, then said plainly', () async {
    final folder = await Directory.systemTemp.createTemp('busy');
    addTearDown(() => folder.delete(recursive: true));
    final file = await File('${folder.path}/a.mp3').writeAsString('sound');
    var asked = 0;
    final client = MockClient((r) async {
      asked++;
      return http.Response('<Error><Message>Please reduce your request rate.</Message></Error>', 503);
    });
    await expectLater(
      ArchiveUpload.put(file, 'a.mp3',
          details: const ArchiveDetails(title: 'Trial', identifier: 'trial-one'), auth: 'LOW a:b', derive: true, client: client, retryAfter: Duration.zero),
      throwsA(isA<ArchiveBusyException>()),
    );
    expect(asked, 5);
  });

  test('timed lyrics go as .lrc, plain ones as .txt, and are read from the item', () async {
    final timed = archiveLyrics(Lyrics(synced: Lyrics.parseLrc('[00:01.00]made up line')))!;
    expect(timed.extension, '.lrc');
    expect(archiveLyrics(const Lyrics(plain: 'made up words'))!.extension, '.txt');
    expect(archiveLyrics(const Lyrics(instrumental: true)), isNull);

    final folder = await Directory.systemTemp.createTemp('beside');
    addTearDown(() => folder.delete(recursive: true));
    final asked = <String>[];
    final lyrics = LyricsService(
      client: MockClient((r) async {
        asked.add('${r.url}');
        return r.url.path.endsWith('.lrc') ? http.Response(timed.text, 200) : http.Response('', 404);
      }),
      dir: () async => folder,
    );
    final found = await lyrics.get(Track(
      id: 'archive:trial-one/A song.mp3',
      title: 'A song',
      artist: 'The Testers',
      album: '',
      origin: TrackOrigin.archive,
      uri: 'https://archive.org/download/trial-one/A%20song.mp3',
    ));
    expect(found!.synced!.single.text, 'made up line');
    expect(asked, ['https://archive.org/download/trial-one/A%20song.lrc']);
  });

  test('a file’s link is handed out as its page', () {
    final link = ArchiveUpload.fileLink('trial-one', '01 A song.mp3');
    expect(ArchiveUpload.isLink(link), isTrue);
    expect(ArchiveUpload.itemOf(link), 'trial-one');
    expect(ArchiveUpload.pageFor(link), 'https://archive.org/details/trial-one/01%20A%20song.mp3');
    expect(ArchiveUpload.pageFor('https://files.catbox.moe/x.mp3'), 'https://files.catbox.moe/x.mp3');
  });

  testWidgets('with both services the dialog asks which, and gives the filled in page', (tester) async {
    UploadChoice? choice;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async => choice = await showDialog<UploadChoice>(
            context: context,
            builder: (_) => UploadDialog(title: 'Upload?', catboxText: 'To catbox', draft: archiveDraft([_song('First')])),
          ),
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('To catbox'), findsOneWidget);
    await tester.tap(find.text('archive.org'));
    await tester.pumpAndSettle();
    expect(find.text('To catbox'), findsNothing);
    await tester.enterText(find.widgetWithText(TextField, 'Title'), 'Another Name');
    await tester.tap(find.text('Upload'));
    await tester.pumpAndSettle();
    expect(choice!.archive, isTrue);
    expect(choice!.details!.title, 'Another Name');
    expect(choice!.details!.identifier, 'another-name');
    expect(choice!.details!.creator, 'The Testers');
    // Not offered, so not sent.
    expect(choice!.lyrics, isFalse);
  });
}
