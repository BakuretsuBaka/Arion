import 'dart:convert';

import 'package:arion/services/archive_account.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('signs in, keeps only the session, sends it as a cookie', () async {
    late http.Request sent;
    final client = MockClient((r) async {
      sent = r;
      return http.Response(
        jsonEncode({
          'success': true,
          'values': {
            'cookies': {'logged-in-user': 'me%40example.com', 'logged-in-sig': 'SIG123'},
            'screenname': 'Me',
          },
        }),
        200,
      );
    });
    final prefs = await SharedPreferences.getInstance();
    final a = ArchiveAccount(prefs, client: client);
    expect(a.signedIn, isFalse);
    expect(a.headers, isEmpty);
    await a.signIn(' me@example.com ', 'hunter2');
    expect(sent.url.toString(), 'https://archive.org/services/xauthn/?op=login');
    expect(sent.bodyFields, {'email': 'me@example.com', 'password': 'hunter2'});
    expect(a.signedIn, isTrue);
    expect(a.screenname, 'Me');
    expect(a.headers['Cookie'], 'logged-in-user=me%40example.com; logged-in-sig=SIG123');
    // The password is never stored.
    expect(prefs.getKeys().map(prefs.get).any((v) => '$v'.contains('hunter2')), isFalse);
    await a.signOut();
    expect(a.signedIn, isFalse);
  });

  test('keeps the upload keys archive.org sends, until you sign out', () async {
    final client = MockClient((_) async => http.Response(
          jsonEncode({
            'success': true,
            'values': {
              'cookies': {'logged-in-user': 'me', 'logged-in-sig': 'SIG'},
              's3': {'access': 'AK', 'secret': 'SK'},
            },
          }),
          200,
        ));
    final a = ArchiveAccount(await SharedPreferences.getInstance(), client: client);
    await a.signIn('me@example.com', 'x');
    expect(a.uploadAuth, 'LOW AK:SK');
    expect(a.toSync()?['access'], 'AK');
    // A login from a device that sends no keys never keeps another account's.
    await a.takeLogin('other', 'SIG2', 'Other', 1);
    expect(a.uploadAuth, isNull);
    await a.signIn('me@example.com', 'x');
    await a.signOut();
    expect(a.uploadAuth, isNull);
  });

  test('sends only the cookie values, not their attributes', () async {
    const attrs = '; expires=Sat, 05-Dec-2027 00:00:00 GMT; Max-Age=31536000; path=/; domain=.archive.org';
    final client = MockClient(
      (_) async => http.Response(
        jsonEncode({
          'success': true,
          'values': {
            'cookies': {'logged-in-user': 'me%40example.com$attrs', 'logged-in-sig': 'SIG123$attrs'},
          },
        }),
        200,
      ),
    );
    final a = ArchiveAccount(await SharedPreferences.getInstance(), client: client);
    await a.signIn('me@example.com', 'x');
    expect(a.headers['Cookie'], 'logged-in-user=me%40example.com; logged-in-sig=SIG123');
  });

  test('cleans a sign-in saved with attributes by an older version', () async {
    SharedPreferences.setMockInitialValues({
      'archive.cookieUser': 'u%40x.com; path=/; domain=.archive.org',
      'archive.cookieSig': 'S; expires=never',
    });
    final a = ArchiveAccount(await SharedPreferences.getInstance());
    expect(a.headers['Cookie'], 'logged-in-user=u%40x.com; logged-in-sig=S');
  });

  test('explains a wrong password', () async {
    final client = MockClient(
      (_) async => http.Response(
        jsonEncode({
          'success': false,
          'values': {'reason': 'account_bad_password'},
        }),
        200,
      ),
    );
    final a = ArchiveAccount(await SharedPreferences.getInstance(), client: client);
    expect(() => a.signIn('me@example.com', 'x'), throwsA(predicate((e) => '$e' == 'Wrong password.')));
  });
}
