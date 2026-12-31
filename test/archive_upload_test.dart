import 'dart:convert';
import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/archive_prepare.dart';
import 'package:arion/services/archive_upload.dart';
import 'package:arion/services/library.dart' show audioExtensions;
import 'package:arion/services/links.dart';
import 'package:arion/services/lyrics.dart';
import 'package:arion/sources/archive.dart';
import 'package:arion/ui/upload_dialog.dart';
import 'package:crypto/crypto.dart';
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

  test('songs of one name get files of their own, that a disk takes', () async {
    final long = 'a' * 120;
    names(List<String> titles) => ArchiveUpload.fileNames([for (final t in titles) (title: t, extension: '.ogg', number: 1)]);
    expect(names([long, long]).toSet(), hasLength(2));
    expect(names(['A (2)', 'A', 'A', 'a']), ['01 A (2).ogg', '01 A.ogg', '01 A (3).ogg', '01 a (4).ogg']);
    // A lyrics file has only the part before the ending.
    expect(ArchiveUpload.fileNames([(title: 'A', extension: '.mp3', number: null), (title: 'A', extension: '.ogg', number: null)]), ['A.mp3', 'A (2).ogg']);
    for (final title in ['測' * 90, '🎵' * 90, 'é' * 200]) {
      final two = names([title, title]);
      expect(two.toSet(), hasLength(2));
      for (final name in two) {
        expect(utf8.encode(name).length, lessThanOrEqualTo(230));
        expect(name, isNot(contains('\uFFFD')));
      }
    }

    final folder = await Directory.systemTemp.createTemp('twins');
    addTearDown(() => folder.delete(recursive: true));
    final songs = <Track>[];
    for (final (i, title) in ['測' * 90, '測' * 90, long, long].indexed) {
      final file = await File('${folder.path}/$i.ogg').writeAsString('sound $i');
      songs.add(Track(id: 'local:${file.path}', title: title, artist: 'The Testers', album: 'Trials', origin: TrackOrigin.local, path: file.path, trackNumber: 1));
    }
    final put = <String, String>{};
    final links = await uploadToArchive(
      songs,
      details: const ArchiveDetails(title: 'Trials', identifier: 'trials'),
      auth: 'LOW a:b',
      album: 'Trials',
      lyricsFor: (t) async => Lyrics(plain: 'words of ${t.path!.split('/').last}'),
      folder: folder,
      client: MockClient((r) async {
        expect(put.containsKey(r.url.pathSegments.last), isFalse);
        put[r.url.pathSegments.last] = r.body;
        return http.Response('', 200);
      }),
    );
    expect(put, hasLength(8));
    for (final (i, link) in links.indexed) {
      final name = Uri.parse(link).pathSegments.last;
      expect(put[name], 'sound $i');
      expect(put[name.replaceFirst('.ogg', '.txt')], 'words of $i.ogg\n');
    }
  });

  test('a failed upload goes on only as the very same one', () async {
    String key({String title = 'One', String auth = 'LOW a:b', bool lyrics = false}) =>
        archiveUploadKey([_song('Zero'), _song('File').copyWith(title: title)], auth: auth, album: 'Trials', lyrics: lyrics);
    expect(key(), key());
    expect({key(), key(title: 'Two'), key(auth: 'LOW c:d'), key(lyrics: true)}, hasLength(4));
    // The item begun before isn't taken again, also while it doesn't show yet.
    final client = MockClient((_) async => http.Response('{}', 200));
    // Nor do two that ask at the same time get the same one.
    final claimed = await Future.wait([for (var i = 0; i < 3; i++) ArchiveUpload.claimIdentifier('claimed', client: client)]);
    expect(claimed.toSet(), {'claimed', 'claimed-2', 'claimed-3'});
    expect(await ArchiveUpload.claimIdentifier('claimed', client: client), 'claimed-4');
  });

  test('the page of any song of yours is that song, not its item', () {
    for (final extension in audioExtensions) {
      final link = ArchiveUpload.pageFor(ArchiveUpload.fileLink('trial-one', '01 A song$extension'));
      expect(MusicLink.parse(link), MusicLink('archive', LinkKind.song, 'trial-one/01 A song$extension'), reason: extension);
      final file = {'name': '01 A song$extension', 'source': 'original', 'format': 'Unknown'};
      expect(ArchiveSource.tracksOf('trial-one', const {}, [file], fallbackTitle: 'x', only: '01 A song$extension'), hasLength(1));
      expect(ArchiveSource.tracksOf('trial-one', const {}, [file], fallbackTitle: 'x'), hasLength(1), reason: extension);
    }
  });

  test('lyrics saved before items had their own are looked for there once', () async {
    final folder = await Directory.systemTemp.createTemp('saved');
    addTearDown(() => folder.delete(recursive: true));
    await Directory('${folder.path}/lyrics').create();
    Track song(String name) => Track(
        id: 'archive:trial-one/$name.mp3', title: name, artist: 'The Testers', album: '', origin: TrackOrigin.archive, uri: 'https://archive.org/download/trial-one/$name.mp3');
    final asked = <String>[];
    var down = false;
    LyricsService open() => LyricsService(
          client: MockClient((r) async {
            asked.add(r.url.pathSegments.last);
            if (down) return http.Response('', 503);
            return r.url.path.endsWith('/has.lrc') ? http.Response('[00:01.00]its own', 200) : http.Response('[]', 404);
          }),
          dir: () async => folder,
        );
    Future<void> save(String name, Map<String, Object?> what) =>
        File('${folder.path}/lyrics/${sha256.convert(utf8.encode(song(name).id))}.json').writeAsString(jsonEncode(what));
    const found = {'lrc': '[00:01.00]found by name', 'plain': null, 'instrumental': false, 'checked': true, 'wordsChecked': true};

    await save('has', found);
    down = true;
    expect((await open().get(song('has')))!.synced!.single.text, 'found by name');
    down = false;
    expect((await open().get(song('has')))!.synced!.single.text, 'its own');
    await save('has', {'none': true, 'at': DateTime.now().toIso8601String()});
    expect((await open().get(song('has')))!.synced!.single.text, 'its own');
    asked.clear();
    expect((await open().get(song('has')))!.synced!.single.text, 'its own');
    expect(asked, isEmpty);

    await save('not', found);
    expect((await open().get(song('not')))!.synced!.single.text, 'found by name');
    expect(asked, ['not.lrc', 'not.txt']);
    expect((await open().get(song('not')))!.synced!.single.text, 'found by name');
    expect(asked, hasLength(2));

    await save('has', found);
    asked.clear();
    expect((await (open()..offline = true).get(song('has')))!.synced!.single.text, 'found by name');
    expect(asked, isEmpty);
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
