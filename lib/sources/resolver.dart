import '../core/track.dart';
import 'musify.dart';

/// Turns a track's stored uri into something media_kit / http can open.
/// Most uris are already playable; Musify's are resolved to fresh signed links.
class StreamResolver {
  StreamResolver(this.musify);
  final MusifySource musify;

  bool needsResolve(Track t) => t.uri?.startsWith(MusifySource.scheme) ?? false;

  Future<String> resolve(Track t) async => needsResolve(t) ? musify.streamUrl(t) : t.uri!;
}
