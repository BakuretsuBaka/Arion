import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// An archive.org account. Some archive.org items only play for signed-in
/// users (they fail with "Failed to open" otherwise, also in a private
/// browser window).
///
/// The password is sent once, to archive.org's own sign-in service, and is
/// never stored; only the session cookies archive.org returns are kept, the
/// same ones a browser keeps after signing in.
class ArchiveAccount extends ChangeNotifier {
  ArchiveAccount(this._prefs, {http.Client? client}) : _client = client ?? http.Client();

  final SharedPreferences _prefs;
  final http.Client _client;

  static const _userKey = 'archive.cookieUser';
  static const _sigKey = 'archive.cookieSig';
  static const _nameKey = 'archive.screenname';
  static const _atKey = 'archive.changedAt';
  static const _accessKey = 'archive.s3Access';
  static const _secretKey = 'archive.s3Secret';

  bool get signedIn => _prefs.getString(_userKey) != null && _prefs.getString(_sigKey) != null;

  /// The name shown on archive.org.
  String? get screenname => _prefs.getString(_nameKey);

  /// The `authorization` header that uploads as you; null when signed out, or
  /// signed in with a version that didn't keep the keys.
  String? get uploadAuth {
    final access = _prefs.getString(_accessKey), secret = _prefs.getString(_secretKey);
    return signedIn && access != null && secret != null ? 'LOW $access:$secret' : null;
  }

  /// Whether [url] is an https address on archive.org (or one of its
  /// subdomains, which downloads redirect to). Only these get [headers]:
  /// a song's stored origin alone is not proof, since shared links set it.
  static bool isArchiveUrl(String url) {
    final u = Uri.tryParse(url);
    if (u == null || u.scheme != 'https' || u.userInfo.isNotEmpty) return false;
    final host = u.host.toLowerCase();
    return host == 'archive.org' || host.endsWith('.archive.org');
  }

  /// Headers for archive.org requests (empty when signed out).
  Map<String, String> get headers => signedIn
      ? {
          'Cookie':
              'logged-in-user=${_value(_prefs.getString(_userKey)!)}; '
              'logged-in-sig=${_value(_prefs.getString(_sigKey)!)}',
        }
      : const {};

  /// archive.org returns each cookie with its attributes attached
  /// ("value; expires=…; path=/; domain=…"); only the value goes in a Cookie
  /// header. Also cleans sign-ins saved by older versions.
  static String _value(String cookie) => cookie.split(';').first.trim();

  /// Signs in; throws a readable message on failure.
  Future<void> signIn(String email, String password) async {
    final http.Response r;
    try {
      r = await _client
          .post(
            Uri.parse('https://archive.org/services/xauthn/?op=login'),
            headers: {'User-Agent': 'Arion (https://github.com/BakuretsuBaka/Arion)'},
            body: {'email': email.trim(), 'password': password},
          )
          .timeout(const Duration(seconds: 20));
    } catch (_) {
      throw const ArchiveSignInException('Couldn’t reach archive.org. Check your connection and try again.');
    }
    Map<String, dynamic> j;
    try {
      j = (jsonDecode(r.body) as Map).cast<String, dynamic>();
    } catch (_) {
      throw ArchiveSignInException('archive.org answered unexpectedly (HTTP {0}). Try again later.', [r.statusCode]);
    }
    final values = (j['values'] as Map?)?.cast<String, dynamic>() ?? const {};
    if (j['success'] != true) {
      final reason = '${values['reason'] ?? j['error'] ?? ''}';
      throw ArchiveSignInException(switch (reason) {
        'account_not_found' => 'No archive.org account with that email.',
        'account_bad_password' => 'Wrong password.',
        'account_not_verified' => 'Your archive.org account isn’t verified yet. Check your email from archive.org.',
        'account_locked' => 'This archive.org account is locked.',
        _ => reason.isEmpty ? 'Signing in didn’t work.' : 'Signing in didn’t work ({0}).',
      }, [reason]);
    }
    final cookies = (values['cookies'] as Map?)?.cast<String, dynamic>() ?? const {};
    final rawUser = cookies['logged-in-user'] as String?;
    final rawSig = cookies['logged-in-sig'] as String?;
    final user = rawUser == null ? null : _value(rawUser);
    final sig = rawSig == null ? null : _value(rawSig);
    if (user == null || sig == null || user.isEmpty || sig.isEmpty) {
      throw const ArchiveSignInException('archive.org didn’t return a session.');
    }
    final s3 = (values['s3'] as Map?) ?? const {};
    await takeLogin(user, sig, '${values['screenname'] ?? email.trim()}', _now,
        access: s3['access'] is String ? s3['access'] as String : null, secret: s3['secret'] is String ? s3['secret'] as String : null);
  }

  /// When you last signed in or out: 0 for a login from before this was kept,
  /// -1 when there never was one.
  int get changedAt => _prefs.getInt(_atKey) ?? (signedIn ? 0 : -1);

  /// Always later than the last time, whatever another device's clock said.
  int get _now => max(DateTime.now().millisecondsSinceEpoch, changedAt + 1);

  /// This login for a paired device, see LoginSync; null when signed out.
  Map<String, Object?>? toSync() => signedIn
      ? {
          'user': _value(_prefs.getString(_userKey)!),
          'sig': _value(_prefs.getString(_sigKey)!),
          'name': screenname ?? '',
          'at': changedAt,
          'access': ?_prefs.getString(_accessKey),
          'secret': ?_prefs.getString(_secretKey),
        }
      : null;

  /// Signs in with the session of a login made at [at].
  Future<void> takeLogin(String user, String sig, String name, int at, {String? access, String? secret}) async {
    // Never one account's session with another's keys.
    if (access != null && secret != null && access.isNotEmpty && secret.isNotEmpty) {
      await _prefs.setString(_accessKey, access);
      await _prefs.setString(_secretKey, secret);
    } else {
      await _prefs.remove(_accessKey);
      await _prefs.remove(_secretKey);
    }
    await _prefs.setString(_userKey, user);
    await _prefs.setString(_sigKey, sig);
    await _prefs.setString(_nameKey, name);
    await _prefs.setInt(_atKey, at);
    notifyListeners();
  }

  Future<void> signOut() async {
    await _prefs.setInt(_atKey, _now);
    await _prefs.remove(_userKey);
    await _prefs.remove(_sigKey);
    await _prefs.remove(_nameKey);
    await _prefs.remove(_accessKey);
    await _prefs.remove(_secretKey);
    notifyListeners();
  }
}

class ArchiveSignInException implements Exception {
  const ArchiveSignInException(this.message, [this.args = const []]);

  /// English, the key the screen translates; `{0}` is filled from [args].
  final String message;
  final List<Object?> args;
  @override
  String toString() => args.isEmpty ? message : message.replaceFirst('{0}', '${args.first}');
}
