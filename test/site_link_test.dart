import 'package:arion/core/external_track.dart';
import 'package:arion/core/track.dart';
import 'package:arion/services/settings.dart';
import 'package:arion/services/ytdlp.dart';
import 'package:arion/sources/site_link.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeYtDlp extends YtDlp {
  _FakeYtDlp(this.answer);
  final Object Function() answer;
  final calls = <bool>[];
  final anyPage = <bool>[];
  Object Function()? generic;

  @override
  Future<Map<String, dynamic>> info(String url, {bool onlyKnownSites = false, bool anyPage = false}) async {
    calls.add(onlyKnownSites);
    this.anyPage.add(anyPage);
    final a = anyPage && generic != null ? generic!() : answer();
    if (a is Exception) throw a;
    return a as Map<String, dynamic>;
  }
}

void main() {
  siteStreamTests();
  test('which pasted text could be a page link', () {
    expect(SiteLink.parse('https://vimeo.com/123456'), isNotNull);
    expect(SiteLink.parse('  http://www.mixcloud.com/a/b/#t '), isNotNull);
    expect(SiteLink.parse('vimeo.com/123'), isNull);
    expect(SiteLink.parse('hello world'), isNull);
    expect(SiteLink.parse('https://localhost/x'), isNull);
    expect(SiteLink.parse('https://u:p@example.com/x'), isNull);
    expect(SiteLink.parse('ftp://example.com/x'), isNull);
  });

  test('a song from what yt-dlp says about the page, only known sites', () async {
    final ytdlp = _FakeYtDlp(() => {
      'id': 'abc',
      'extractor_key': 'Vimeo',
      'title': 'Some Mix',
      'uploader': 'A DJ',
      'duration': 61.5,
      'thumbnail': 'https://i.example.com/t.jpg',
      'webpage_url': 'https://vimeo.com/abc',
    });
    final t = await SiteLink.load(ytdlp, 'https://vimeo.com/abc?share=1');
    expect(ytdlp.calls, [true]);
    expect((t.id, t.title, t.artist, t.origin), ('site:vimeo:abc', 'Some Mix', 'A DJ', TrackOrigin.site));
    expect(t.uri, 'ytdlp:https://vimeo.com/abc');
    expect(t.duration, const Duration(milliseconds: 61500));
    expect(t.artUrl, 'https://i.example.com/t.jpg');
  });

  test('a music page prefers its track and artist; a playlist is refused', () {
    final t = SiteLink.fromInfo({'id': '1', 'extractor_key': 'X', 'track': 'Song', 'title': 'Video of it', 'artist': 'Band', 'uploader': 'Chan', 'album': 'Rec'}, 'https://x.example/1');
    expect((t.title, t.artist, t.album), ('Song', 'Band', 'Rec'));
    expect(() => SiteLink.fromInfo({'_type': 'playlist', 'entries': []}, 'https://x.example/p'), throwsException);
  });

  test('an unknown site gives a readable error', () async {
    final ytdlp = _FakeYtDlp(() => YtDlpException('ERROR: No suitable extractor found for URL https://example.com/x'));
    await expectLater(SiteLink.load(ytdlp, 'https://example.com/x'), throwsA(predicate((e) => '$e'.contains('can’t play links from that site'))));
  });

  test('an unknown site is searched for media only when allowed', () async {
    _FakeYtDlp unknown() => _FakeYtDlp(() => YtDlpException('ERROR: No suitable extractor found'))
      ..generic = () => {'id': 'video', 'extractor_key': 'HTML5MediaEmbed', 'title': 'Clip (1)', 'webpage_url': 'https://example.com/a'};
    final off = unknown();
    await expectLater(SiteLink.load(off, 'https://example.com/a'), throwsException);
    expect(off.anyPage, [false]);

    final on = unknown();
    final trusted = <String>[];
    final t = await SiteLink.load(on, 'https://example.com/a', openedAny: trusted.add);
    expect(on.anyPage, [false, true]);
    expect(trusted, ['https://example.com/a']);
    // The file name alone would be the same on every site.
    expect((t.id, t.title), ('site:html5mediaembed:https://example.com/a', 'Clip'));
  });

  test('pages are opened that way only if pasted here and the setting is on', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsService(await SharedPreferences.getInstance());
    settings.trustPage('https://example.com/a');
    expect(settings.mayOpenAnyPage('https://example.com/a'), isFalse);
    settings.genericLinks = true;
    expect(settings.mayOpenAnyPage('https://example.com/a'), isTrue);
    expect(settings.mayOpenAnyPage('https://example.com/from-someone-else'), isFalse);
    expect(settings.exportPortable().keys, isNot(anyOf(contains('genericLinks'), contains('genericPages'))));
  });

  test('shared site songs are accepted only as yt-dlp pages', () {
    expect(trackFromExternalJson({'id': 'site:vimeo:1', 'origin': 'site', 'title': 'A', 'uri': 'ytdlp:https://vimeo.com/1'})?.origin, TrackOrigin.site);
    expect(trackFromExternalJson({'id': 'site:vimeo:1', 'origin': 'site', 'uri': 'https://vimeo.com/1'}), isNull);
    expect(trackFromExternalJson({'id': 'site:x:1', 'origin': 'site', 'uri': 'ytdlp:file:///etc/passwd'}), isNull);
  });
}

class _Args extends YtDlp {
  final seen = <List<String>>[];
  @override
  Future<String> run(List<String> args) async {
    seen.add(args);
    return '{"url": "https://cdn.example/a.mp4", "ext": "mp4", "format_id": "18"}';
  }
}

String _selector(List<String> args) => args[args.indexOf('-f') + 1];

void siteStreamTests() {
  test('video sites fall back to the best file with sound, other sources do not', () async {
    final ytdlp = _Args();
    await ytdlp.stream('https://streamable.com/moo', onlyKnownSites: true);
    expect(_selector(ytdlp.seen.last), endsWith('/b'));
    expect(ytdlp.seen.last, containsAllInOrder(['--use-extractors', 'default,-generic']));
    await ytdlp.stream('https://streamable.com/moo', onlyKnownSites: true, excludeFormat: '18');
    expect(_selector(ytdlp.seen.last), 'ba[protocol^=http][format_id!=18]/ba[format_id!=18]/b[format_id!=18]');

    await ytdlp.stream('https://example.com/a', onlyKnownSites: true, anyPage: true);
    expect(ytdlp.seen.last, isNot(contains('--use-extractors')));
    expect(_selector(ytdlp.seen.last), endsWith('/b'));

    await ytdlp.stream('https://www.youtube.com/watch?v=x');
    expect(_selector(ytdlp.seen.last), YtDlp.audioFormat);
    expect(ytdlp.seen.last, isNot(contains('--use-extractors')));
  });
}
