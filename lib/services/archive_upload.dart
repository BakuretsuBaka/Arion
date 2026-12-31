/// Puts your own songs on archive.org as an item of Community audio, over
/// archive.org's S3-like API (archive.org/developers/ias3.html).
///
/// Nothing here needs Flutter: tool/archive_upload_check.dart runs it too.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

/// What an item says about itself, as its upload page asks for it.
class ArchiveDetails {
  const ArchiveDetails({
    required this.title,
    required this.identifier,
    this.description = '',
    this.tags = const [],
    this.creator = '',
    this.date = '',
  });

  final String title;

  /// The last part of the item's address.
  final String identifier;
  final String description;
  final List<String> tags;
  final String creator;
  final String date;
}

/// archive.org is taking no uploads for now: its queue is full, for everyone or
/// for this account.
class ArchiveBusyException implements Exception {
  const ArchiveBusyException();
  @override
  String toString() => 'archive.org is too busy to take uploads right now. Try again later.';
}

class ArchiveUpload {
  static const collection = 'opensource_audio';
  static const _agent = 'Arion (https://github.com/BakuretsuBaka/Arion)';

  static final _link = RegExp(r'^https://archive\.org/download/[A-Za-z0-9._\-]+/[^/?#\s]+$');

  /// Whether [url] is a file's address as [upload] answers it.
  static bool isLink(String? url) => url != null && _link.hasMatch(url);

  static String fileLink(String identifier, String name) => 'https://archive.org/download/$identifier/${Uri.encodeComponent(name)}';

  static String itemPage(String identifier) => 'https://archive.org/details/$identifier';

  /// The item a [fileLink] is in.
  static String? itemOf(String? link) => isLink(link) ? Uri.parse(link!).pathSegments[1] : null;

  /// The page to hand out for [link]: a file's page within its item says what
  /// the song is, which the bare file may not. Any other link stays as it is.
  static String pageFor(String link) => isLink(link) ? link.replaceFirst('/download/', '/details/') : link;

  static const _plain = {
    'ä': 'ae', 'ö': 'oe', 'ü': 'ue', 'ß': 'ss', 'æ': 'ae', 'ø': 'o', 'å': 'a', 'đ': 'd', 'ð': 'd', 'þ': 'th', 'ł': 'l', 'œ': 'oe',
    'á': 'a', 'à': 'a', 'â': 'a', 'ã': 'a', 'ā': 'a', 'ă': 'a', 'ą': 'a', 'ç': 'c', 'ć': 'c', 'č': 'c', 'ď': 'd',
    'é': 'e', 'è': 'e', 'ê': 'e', 'ë': 'e', 'ē': 'e', 'ę': 'e', 'ě': 'e', 'ğ': 'g', 'í': 'i', 'ì': 'i', 'î': 'i', 'ï': 'i', 'ī': 'i', 'ı': 'i',
    'ñ': 'n', 'ń': 'n', 'ň': 'n', 'ó': 'o', 'ò': 'o', 'ô': 'o', 'õ': 'o', 'ō': 'o', 'ő': 'o', 'ř': 'r', 'ś': 's', 'ş': 's', 'š': 's',
    'ť': 't', 'ţ': 't', 'ú': 'u', 'ù': 'u', 'û': 'u', 'ū': 'u', 'ů': 'u', 'ű': 'u', 'ý': 'y', 'ÿ': 'y', 'ź': 'z', 'ż': 'z', 'ž': 'z',
  };

  /// An address for an item called [title], as archive.org's upload page makes
  /// one: its words in ASCII with dashes between.
  static String identifierFor(String title) {
    var id = title.toLowerCase().split('').map((c) => _plain[c] ?? c).join()
        .replaceAll(RegExp(r"['’]"), '')
        .replaceAll(RegExp(r'[^a-z0-9._]+'), '-')
        .replaceAll(RegExp(r'^[-._]+|[-._]+$'), '');
    if (id.length > 80) id = id.substring(0, 80).replaceAll(RegExp(r'[-._]+$'), '');
    // Too little is left of a title in another script.
    return id.length < 5 ? 'arion-${id.isEmpty ? 'upload' : id}-${title.runes.fold(0, (h, r) => (h * 31 + r) & 0x7fffffff).toRadixString(36)}' : id;
  }

  static bool validIdentifier(String id) => RegExp(r'^[A-Za-z0-9][A-Za-z0-9._\-]{4,99}$').hasMatch(id);

  /// Addresses uploads have gone to since the start. archive.org can take a
  /// while to show what was just begun.
  static final _claimed = <String>{};

  /// [freeIdentifier], kept from every other upload.
  static Future<String> claimIdentifier(String wanted, {required http.Client client}) async {
    while (true) {
      final id = await freeIdentifier(wanted, client: client);
      // Another upload may have been given the same one while both were asking.
      if (_claimed.add(id)) return id;
    }
  }

  /// [wanted], or the first of "[wanted]-2", "-3" … that no item has yet.
  static Future<String> freeIdentifier(String wanted, {required http.Client client}) async {
    for (var i = 1; i <= 30; i++) {
      final id = i == 1 ? wanted : '$wanted-$i';
      if (_claimed.contains(id)) continue;
      final r = await client
          .get(Uri.https('archive.org', '/metadata/$id'), headers: const {'User-Agent': _agent})
          .timeout(const Duration(seconds: 20));
      if (r.statusCode != 200) throw HttpException('archive.org answered ${r.statusCode}');
      final found = jsonDecode(r.body);
      if (found is Map && found.isEmpty) return id;
    }
    throw const HttpException('archive.org has no free address for this title');
  }

  /// How long a file's name may be, in bytes: a disk takes 255, and lyrics
  /// beside it can have a longer ending.
  static const _longest = 230;

  /// A name for a file within an item. [copy] tells songs of one name apart.
  static String fileName(String title, String extension, {int? number, int copy = 1}) {
    var name = title.replaceAll(RegExp(r'[\x00-\x1f\\/?#%*:|"<>]+'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    final before = number == null ? '' : '${'$number'.padLeft(2, '0')} ';
    final after = '${copy == 1 ? '' : ' ($copy)'}${extension.toLowerCase()}';
    var room = _longest - utf8.encode('$before$after').length;
    // Whole characters only, of one to four bytes each.
    name = String.fromCharCodes(
      name.runes.take(100).takeWhile((r) => (room -= utf8.encode(String.fromCharCode(r)).length) >= 0),
    ).replaceAll(RegExp(r'^\.+'), '').trim();
    if (name.isEmpty) name = 'song';
    return '$before$name$after';
  }

  /// A [fileName] for each of [files], no two the same, and not without their
  /// endings either: a lyrics file has only the rest.
  static List<String> fileNames(Iterable<({String title, String extension, int? number})> files) {
    final taken = <String>{};
    return [
      for (final f in files)
        Iterable.generate(taken.length + 1, (i) => fileName(f.title, f.extension, number: f.number, copy: i + 1))
            .firstWhere((name) => taken.add(name.substring(0, name.length - f.extension.length).toLowerCase())),
    ];
  }

  /// A header's value: headers hold ASCII, so anything else is sent as
  /// archive.org's uri(…) form.
  static String _header(String value) {
    final line = value.replaceAll(RegExp(r'\r?\n'), '<br>');
    return RegExp(r'^[\x20-\x7e]*$').hasMatch(line) && line.trim() == line && !line.startsWith('uri(')
        ? line
        : 'uri(${Uri.encodeComponent(line)})';
  }

  /// A description is read as a web page's text: what looks like a tag, such as
  /// a title's `<Remix>`, would be dropped from it.
  static String _text(String value) => value.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');

  static Map<String, String> metadataHeaders(ArchiveDetails d, {String collection = ArchiveUpload.collection}) => {
    'x-archive-meta-mediatype': 'audio',
    'x-archive-meta01-collection': collection,
    'x-archive-meta-title': _header(d.title),
    if (d.description.isNotEmpty) 'x-archive-meta-description': _header(_text(d.description)),
    if (d.creator.isNotEmpty) 'x-archive-meta-creator': _header(d.creator),
    if (d.date.isNotEmpty) 'x-archive-meta-date': _header(d.date),
    for (final (i, tag) in d.tags.indexed) 'x-archive-meta${'${i + 1}'.padLeft(2, '0')}-subject': _header(tag),
  };

  /// Puts [file] into the item as [name], making the item with [details] when
  /// it isn't there. [derive] on the last file starts archive.org's own work on
  /// the item, its thumbnail among it.
  static Future<void> put(
    File file,
    String name, {
    required ArchiveDetails details,
    required String auth,
    required bool derive,
    String collection = ArchiveUpload.collection,
    http.Client? client,
    Duration retryAfter = const Duration(seconds: 15),
  }) async {
    final sender = client ?? http.Client();
    try {
      var url = Uri.parse('https://s3.us.archive.org/${details.identifier}/${Uri.encodeComponent(name)}');
      final length = await file.length();
      for (var attempt = 0; ; attempt++) {
        final request = _FileRequest(url, file)
          ..followRedirects = false
          ..contentLength = length
          ..headers.addAll({
            'authorization': auth,
            'User-Agent': _agent,
            'x-archive-auto-make-bucket': '1',
            'x-archive-queue-derive': derive ? '1' : '0',
            ...metadataHeaders(details, collection: collection),
          });
        final response = await http.Response.fromStream(await sender.send(request).timeout(const Duration(minutes: 30)));
        if (response.statusCode == 200) return;
        final to = Uri.tryParse(response.headers['location'] ?? '');
        // The keys only ever go to archive.org.
        if (attempt < 4 && response.statusCode == 307 && to != null && to.scheme == 'https' && to.host.endsWith('.archive.org')) {
          url = to;
        } else if (attempt < 4 && response.statusCode == 503) {
          await Future<void>.delayed(retryAfter);
        } else if (response.statusCode == 503) {
          throw const ArchiveBusyException();
        } else {
          final said = RegExp(r'<Message>([^<]*)</Message>').firstMatch(response.body)?[1];
          throw HttpException('archive.org answered ${response.statusCode}${said == null ? '' : ': $said'}');
        }
      }
    } finally {
      if (client == null) sender.close();
    }
  }
}

class _FileRequest extends http.BaseRequest {
  _FileRequest(Uri url, this.file) : super('PUT', url);

  final File file;

  @override
  http.ByteStream finalize() {
    super.finalize();
    return http.ByteStream(file.openRead());
  }
}
