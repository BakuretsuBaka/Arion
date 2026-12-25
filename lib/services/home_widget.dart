import 'dart:io';

import 'package:flutter/services.dart';

import '../core/track.dart';
import 'media_session.dart' show systemArtUri;
import 'player.dart';

/// Keeps Android's home screen widget showing what is playing.
class HomeWidget {
  HomeWidget(this.player) {
    player.addListener(_update);
    _update();
  }

  final PlayerService player;
  static const _channel = MethodChannel('arion/widget');
  Object? _shown;

  void _update() {
    final Track? song = player.current;
    final art = song == null ? null : systemArtUri(player, song);
    final state = (song?.id, song?.title, song?.artist, player.playing, art);
    if (state == _shown) return;
    _shown = state;
    _channel.invokeMethod<void>('update', {
      'title': song?.title,
      'artist': song?.artist,
      'playing': player.playing,
      'art': art == null ? null : (art.isScheme('file') ? art.toFilePath(windows: Platform.isWindows) : '$art'),
    }).catchError((Object _) {
      // No window yet: the next change tries again.
      _shown = null;
    });
  }
}
