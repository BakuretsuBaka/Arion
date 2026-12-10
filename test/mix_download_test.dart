import 'dart:io';

import 'package:arion/core/track.dart';
import 'package:arion/services/listening_history.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/user_library.dart';
import 'package:arion/ui/smart_playlists.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Track _song(String id) => Track(id: 'saavn:$id', title: id, artist: 'A', origin: TrackOrigin.saavn, uri: 'https://example.com/$id');

void main() {
  test('a downloaded Arion playlist follows its songs without liking them', () async {
    final dir = Directory.systemTemp.createTempSync('arion_mix');
    addTearDown(() => dir.deleteSync(recursive: true));
    final user = await UserLibrary.load(directory: dir);
    final wanted = <String>[];
    user.onWantOffline = (tracks) => wanted.addAll(tracks.map((t) => t.title));

    final mix = user.createMix('onRepeat', 'On Repeat', [_song('a'), _song('b')]);
    expect(user.isOffline(mix), isFalse);
    user.setOffline(mix, true);
    expect(wanted, ['a', 'b']);
    expect(user.playlists, isEmpty);
    expect(user.isLiked(_song('a')), isFalse);

    wanted.clear();
    user.updateMix('onRepeat', [_song('c'), _song('a')]);
    expect(wanted, ['c']);
    expect(mix.trackIds, ['saavn:c', 'saavn:a']);

    // An empty list (say, cleared history) doesn't delete what was downloaded.
    user.updateMix('onRepeat', const []);
    expect(mix.trackIds, hasLength(2));

    // With nothing to list (history cleared or off) it is still there, so the
    // download can be switched off.
    SharedPreferences.setMockInitialValues({'recordHistory': false});
    final settings = SettingsService(await SharedPreferences.getInstance());
    final history = await ListeningHistory.load(File('${dir.path}/history.json'));
    final shown = smartPlaylists(user, history, settings);
    expect(shown.map((l) => l.key), ['onRepeat']);
    expect(shown.single.tracks, hasLength(2));

    await user.flush();
    final again = await UserLibrary.load(directory: dir);
    expect(again.mix('onRepeat')!.trackIds, ['saavn:c', 'saavn:a']);
    expect(again.isOffline(again.mix('onRepeat')!), isTrue);

    again.removeMix(again.mix('onRepeat')!);
    expect(again.mix('onRepeat'), isNull);
    await again.flush();
  });
}
