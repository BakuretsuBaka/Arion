import 'dart:convert';
import 'dart:io';

import 'package:arion/services/checksums.dart';
import 'package:arion/services/updater.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => PackageInfo.setMockInitialValues(
      appName: 'Arion', packageName: 'arion', version: '1.22.0', buildNumber: '1', buildSignature: ''));

  final file = UpdateService.assetsForPlatform.first;
  final sum = 'a' * 64;
  final asked = <String>[];

  UpdateService service({int github = 0, String gitlab = 'v1.23.0', String host = 'https://gitlab.com/x', Future<http.StreamedResponse> Function(http.Request)? send}) => UpdateService(send: send, get: (uri, _) async {
        asked.add(uri.host);
        if (uri.host == 'api.github.com') {
          if (github == 0) throw Exception('no route to host');
          if (github == 200) return http.Response(jsonEncode({'tag_name': 'v1.23.0', 'html_url': 'https://github.com/r'}), 200);
          return http.Response('', github);
        }
        if (uri.path.endsWith('SHA256SUMS')) return http.Response('${'b' * 64}  other\n$sum  $file\n', 200);
        return http.Response(jsonEncode([
          {
            'tag_name': gitlab,
            'description': '## New',
            'assets': {
              'links': [
                {'name': file, 'url': '$host/$file'},
                {'name': 'SHA256SUMS', 'url': '$host/SHA256SUMS'},
              ],
            },
          },
        ]), 200);
      });

  test('the version is known without looking for an update', () async {
    asked.clear();
    final updater = service();
    var told = 0;
    updater.addListener(() => told++);
    await updater.readVersion();
    expect(updater.currentVersion, '1.22.0');
    expect(told, 1);
    expect(asked, isEmpty);
    expect(updater.state, UpdateState.idle);
  });

  test('GitLab is asked only when GitHub can’t be reached', () async {
    asked.clear();
    final fine = service(github: 200);
    await fine.check();
    expect(asked, ['api.github.com']);
    expect(fine.latest?.pageUrl, 'https://github.com/r');

    for (final down in [0, 403, 404, 503]) {
      final updater = service(github: down);
      await updater.check();
      expect(updater.state, UpdateState.available, reason: '$down');
      expect(updater.latest?.version, '1.23.0');
      expect(updater.latest?.assetUrl, 'https://gitlab.com/x/$file');
      expect(updater.latest?.assetSha256, sum);
    }
  });

  test('an older copy on GitLab is no update and no all-clear', () async {
    final updater = service(gitlab: 'v1.15.0');
    await updater.check();
    expect(updater.state, UpdateState.failed);
    expect(updater.latest, isNull);
    final none = service(github: 404, gitlab: 'v1.15.0');
    await none.check();
    expect(none.state, UpdateState.upToDate);
  });

  test('with GitHub’s release gone and GitLab away nobody says it is up to date', () async {
    final updater = UpdateService(get: (uri, _) async => http.Response('', uri.host == 'api.github.com' ? 404 : 503));
    await updater.check();
    expect(updater.state, UpdateState.failed);
    final none = UpdateService(get: (uri, _) async => http.Response('[]', uri.host == 'api.github.com' ? 404 : 200));
    await none.check();
    expect(none.state, UpdateState.upToDate);
  });

  test('a file held anywhere else is never downloaded', () async {
    final updater = service(host: 'https://example.com');
    await updater.check();
    expect(updater.latest?.assetUrl, isNull);
    expect(updater.latest?.assetSha256, isNull);
  });

  test('a download GitHub can’t give is tried from GitLab’s same release', () async {
    final dir = Directory.systemTemp.createTempSync('arion-update');
    addTearDown(() => dir.deleteSync(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'), (_) async => dir.path);
    for (final (version, tried) in [('v1.23.0', ['github.com', 'gitlab.com']), ('v1.24.0', ['github.com'])]) {
      final downloads = <String>[];
      // Nothing downloads whole, so nothing is ever run.
      final updater = service(gitlab: version, send: (request) async {
        downloads.add(request.url.host);
        return http.StreamedResponse(const Stream.empty(), 503);
      });
      updater.latest = AppRelease('1.23.0', '', 'https://github.com/r', file, 'https://github.com/x/$file', assetSha256: sum);
      await updater.install();
      expect(downloads, tried);
      expect(updater.state, UpdateState.failed);
    }
  });

  test('checksums are read by file name', () {
    expect(sha256FromList('$sum *Arion.apk\n', 'Arion.apk'), sum);
    expect(sha256FromList('$sum  Arion.apk\n', 'Arion.dmg'), isNull);
  });

  test('the mirror’s copy of the version is found behind a newer one, and a second press does nothing', () async {
    final dir = Directory.systemTemp.createTempSync('arion-update-older');
    addTearDown(() => dir.deleteSync(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'), (_) async => dir.path);
    Map<String, dynamic> release(String tag) => {
          'tag_name': tag,
          'assets': {
            'links': [
              {'name': file, 'url': 'https://gitlab.com/$tag/$file'},
              {'name': 'SHA256SUMS', 'url': 'https://gitlab.com/$tag/SHA256SUMS'},
            ],
          },
        };
    final downloads = <String>[];
    final updater = UpdateService(
      get: (uri, _) async => uri.path.endsWith('SHA256SUMS')
          ? http.Response('$sum  $file\n', 200)
          : http.Response(jsonEncode([release('v1.24.0'), release('v1.23.0')]), 200),
      send: (request) async {
        downloads.add(request.url.path);
        return http.StreamedResponse(const Stream.empty(), 503);
      },
    );
    // No sum from GitHub: the mirror is waited for first.
    updater.latest = AppRelease('1.23.0', '', 'https://github.com/r', file, 'https://github.com/x/$file');
    final first = updater.install();
    expect(updater.state, UpdateState.downloading);
    await Future.wait([first, updater.install()]);
    expect(downloads, ['/v1.23.0/$file']);
  });
}
