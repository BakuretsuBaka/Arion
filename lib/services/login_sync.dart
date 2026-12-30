import 'archive_account.dart';
import 'settings.dart';

/// Your ListenBrainz and archive.org logins, handed to paired devices with
/// "Sync settings too" on. They go over the encrypted connection and are never
/// part of what sync remembers in its files. The login made last counts.
/// Signing out counts for this device alone: the others stay signed in, and
/// don't sign this one in again until there is a newer login.
class LoginSync {
  LoginSync(this.settings, this.archive);
  final SettingsService settings;
  final ArchiveAccount archive;

  /// Changes with every login, never naming one.
  String get mark => '${settings.syncSettings} ${settings.listenBrainzAt} ${archive.changedAt}';

  Map<String, Object?> toSync() => {
    if (settings.syncSettings) ...{
      if (settings.listenBrainzToken.isNotEmpty)
        'listenBrainz': {'token': settings.listenBrainzToken, 'name': settings.listenBrainzUser, 'at': settings.listenBrainzAt},
      'archive': ?archive.toSync(),
    },
  };

  /// Something that can go in a request's header.
  static final _secret = RegExp(r'^[\x21-\x7e]{1,4000}$');

  Future<void> take(Object? theirs) async {
    if (theirs is! Map || !settings.syncSettings) return;
    if (theirs['listenBrainz'] case {'token': final String token, 'name': final String name, 'at': final int at}
        when at > settings.listenBrainzAt && _secret.hasMatch(token) && name.length <= 200) {
      settings.connectListenBrainz(token, name, at: at);
    }
    if (theirs['archive'] case {'user': final String user, 'sig': final String sig, 'name': final String name, 'at': final int at}
        when at > archive.changedAt && _secret.hasMatch(user) && _secret.hasMatch(sig) && name.length <= 200) {
      // Upload keys, which a device on an older version doesn't send.
      String? key(String k) => switch ((theirs['archive'] as Map)[k]) {
        final String v when _secret.hasMatch(v) => v,
        _ => null,
      };
      await archive.takeLogin(user, sig, name, at, access: key('access'), secret: key('secret'));
    }
  }
}
