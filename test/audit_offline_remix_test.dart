import 'dart:io';

import 'package:arion/core/remix.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/user_library.dart';
import 'package:flutter_test/flutter_test.dart';

final source = Track(id: 'yt:abcdefghijk', title: 'Ferry', artist: 'Paper Ferries', origin: TrackOrigin.youtube, uri: 'https://example.invalid/a');
Track remix(String id) => Track(id: 'remix:$id', title: 'Ferry ($id)', artist: 'Paper Ferries', origin: TrackOrigin.remix, remix: Remix(source, const RemixFx(speed: 1.2)));

void main() {
  late Directory dir;
  late UserLibrary user;
  late File file;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('arion-audit');
    user = await UserLibrary.load(directory: dir);
    file = File('${dir.path}/a.opus')..writeAsStringSync('x');
  });
  tearDown(() async {
    await user.flush();
    await dir.delete(recursive: true);
  });

  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 200));

  // Shared remixes are liked without ever being saved in Audio Lab.
  test('a liked shared remix keeps its original until the last one goes', () async {
    user.like(remix('one'));
    user.like(remix('two'));
    user.markDownloaded(source, file.path);
    await settle();
    expect(file.existsSync(), isTrue);
    expect(user.requestsOfflineDownload(source, includeLiked: true), isTrue);
    expect(user.requestsOfflineDownload(source, includeLiked: false), isFalse);
    expect(user.likedOnlyDownloads, [source.id]);
    user.unlike(remix('one'));
    await settle();
    expect(file.existsSync(), isTrue);
    user.unlike(remix('two'));
    await settle();
    expect(file.existsSync(), isFalse);
  });

  test('only a download made for remixes alone is kept to the exact recording', () {
    user.like(remix('one'));
    expect(user.onlyForRemixes(source), isTrue);
    user.like(source);
    expect(user.onlyForRemixes(source), isFalse);
  });

  test('a remix in an offline playlist holds its original', () async {
    final pl = user.createPlaylist('p');
    user.addToPlaylist(pl, remix('one'));
    user.setOffline(pl, true);
    expect(user.missingOfflineDownloads(includeLiked: true).map((t) => t.id), [source.id]);
    expect(user.requestsOfflineDownload(source, includeLiked: false), isTrue);
    user.like(source);
    user.markDownloaded(source, file.path);
    expect(user.likedOnlyDownloads, isEmpty);
    user.unlike(source);
    await settle();
    expect(file.existsSync(), isTrue);
    var pruned = 0;
    user.onPruned = () => pruned++;
    user.setOffline(pl, false);
    expect(pruned, 1);
    await settle();
    expect(file.existsSync(), isFalse);
  });
}
