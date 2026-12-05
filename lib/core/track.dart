import 'dart:typed_data';

enum TrackOrigin { local, saavn, archive, musify, lucida }

extension TrackOriginLabel on TrackOrigin {
  String get label => switch (this) {
        TrackOrigin.local => 'Local',
        TrackOrigin.saavn => 'Saavn',
        TrackOrigin.archive => 'Internet Archive',
        TrackOrigin.musify => 'Musify',
        TrackOrigin.lucida => 'Lucida',
      };
}

class Track {
  Track({
    required this.id,
    required this.title,
    required this.origin,
    this.artist = 'Unknown artist',
    this.album = 'Unknown album',
    this.artUrl,
    this.artBytes,
    this.duration,
    this.uri,
    this.pageUrl,
    this.path,
    this.year,
    this.trackNumber,
    this.addedAt,
    this.downloadExtension,
  });

  final String id;
  final String title;
  final String artist;
  final String album;
  final TrackOrigin origin;
  final String? artUrl;
  final Uint8List? artBytes;
  final Duration? duration;

  /// Something media_kit can open: a local file path or http(s) URL.
  final String? uri;

  /// Web page for this track (used when it can't be streamed in-app).
  final String? pageUrl;

  /// Local file path for library tracks.
  final String? path;
  final int? year;
  final int? trackNumber;
  final DateTime? addedAt;

  /// File extension to use when downloading (e.g. `m4a`, `mp3`).
  final String? downloadExtension;

  bool get isLocal => origin == TrackOrigin.local;
  bool get isPlayable => uri != null;
  bool get isDownloadable => !isLocal && uri != null;

  @override
  bool operator ==(Object other) => other is Track && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

String formatDuration(Duration? d) {
  if (d == null) return '--:--';
  final h = d.inHours;
  final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return h > 0 ? '$h:$m:$s' : '$m:$s';
}
