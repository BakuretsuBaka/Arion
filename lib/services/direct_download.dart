import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../core/request_cancellation.dart';
import 'archive_account.dart';
import '../sources/resolver.dart';
import '../sources/source.dart' show httpClient, userAgent;
import 'snapshot_writer.dart';

class DownloadHttpException implements Exception {
  DownloadHttpException(this.status);
  final int status;
  bool get retryable =>
      status == 401 ||
      status == 403 ||
      status == 408 ||
      status == 429 ||
      status >= 500;
  @override
  String toString() => 'HTTP $status';
}

/// The server has more than the caller was willing to fetch.
class DownloadTooLargeException implements Exception {
  @override
  String toString() => 'The file is too large';
}

/// Transfers one audio resource into a stable, private staging directory.
Future<File> downloadDirect(
  ResolvedStream stream,
  Directory staging,
  String extension,
  RequestCancellation cancellation,
  void Function(double) progress, {
  http.Client? client,
  int? maxBytes,
}) async {
  final complete = File(p.join(staging.path, 'audio.$extension'));
  if (await complete.exists()) return complete;
  final part = File(p.join(staging.path, 'direct.part'));
  final sidecar = File(p.join(staging.path, 'direct.json'));
  final uri = Uri.parse(stream.url);
  // Never put signed URLs or cookies into the resume metadata.
  final resource = uri.replace(query: '', fragment: '').toString();
  final saved = await _ResumeInfo.read(sidecar);
  var offset = saved?.resource == resource && await part.exists()
      ? await part.length()
      : 0;
  if (offset >= (saved?.total ?? 0)) offset = 0;

  // The shared client (offline mode, one connection pool); pausing or
  // finishing aborts this transfer's connection only.
  final finished = Completer<void>();
  final abort = Future.any([cancellation.signal, finished.future]);
  try {
    if (cancellation.isCancelled) {
      throw const SocketException('Download paused');
    }
    // Dart drops cookies when a redirect leaves the host, and archive.org
    // always sends a download on to one of its servers: follow those here,
    // keeping the login as long as the address is still archive.org's.
    final signedIn =
        (stream.headers?.containsKey('Cookie') ?? false) &&
        ArchiveAccount.isArchiveUrl(stream.url);
    Future<http.StreamedResponse> request(int from) async {
      var target = uri;
      for (var hop = 0; ; hop++) {
        final get = http.AbortableRequest('GET', target, abortTrigger: abort)
          ..headers.addAll(stream.headers ?? const {})
          ..headers['User-Agent'] = userAgent
          ..headers['Accept-Encoding'] = 'identity'
          ..headers.addAll(
            from == 0
                ? const {}
                : {
                    HttpHeaders.rangeHeader: 'bytes=$from-',
                    HttpHeaders.ifRangeHeader: saved!.validator,
                  },
          );
        if (signedIn) {
          get.followRedirects = false;
          if (!ArchiveAccount.isArchiveUrl('$target')) {
            get.headers.remove('Cookie');
          }
        }
        final response = await (client ?? httpClient)
            .send(get)
            .timeout(const Duration(seconds: 25));
        final location = response.headers['location'];
        if (!signedIn ||
            hop >= 5 ||
            location == null ||
            !const [301, 302, 303, 307, 308].contains(response.statusCode)) {
          return response;
        }
        await response.stream.listen(null).cancel();
        target = target.resolve(location);
      }
    }

    var response = await request(offset);
    if (offset > 0) {
      final range = response.headers['content-range'];
      final validator = _validator(response);
      final matches =
          response.statusCode == 206 &&
          range == 'bytes $offset-${saved!.total - 1}/${saved.total}' &&
          (validator == null || validator == saved.validator);
      if (!matches && response.statusCode != 200) {
        if (response.statusCode != 206 && response.statusCode != 416) {
          throw DownloadHttpException(response.statusCode);
        }
        await response.stream.listen(null).cancel();
        response = await request(0);
      }
      if (!matches) offset = 0;
    }
    if (response.statusCode != (offset == 0 ? 200 : 206)) {
      throw DownloadHttpException(response.statusCode);
    }
    final total = offset == 0 ? response.contentLength : saved!.total;
    if (offset == 0) {
      // Reset the old bytes before recording a new validator.
      await part.writeAsBytes(const []);
      if (await sidecar.exists()) await sidecar.delete();
      final validator = _validator(response);
      final encoding = response.headers['content-encoding'];
      if (validator != null &&
          total != null &&
          total > 0 &&
          (encoding == null || encoding == 'identity')) {
        await sidecar.writeAsString(
          jsonEncode({
            'resource': resource,
            'validator': validator,
            'total': total,
          }),
          flush: true,
        );
      }
    }
    if (maxBytes != null && total != null && total > maxBytes) {
      await response.stream.listen(null).cancel();
      throw DownloadTooLargeException();
    }
    var received = offset;
    final output = await part.open(mode: FileMode.append);
    final sinceUpdate = Stopwatch()..start();
    if (offset > 0) progress(offset / total!);
    try {
      await for (final chunk in response.stream.timeout(
        const Duration(seconds: 45),
      )) {
        if (cancellation.isCancelled) {
          throw const SocketException('Download paused');
        }
        received += chunk.length;
        if (total != null && received > total) {
          throw const HttpException('Audio exceeds the advertised size');
        }
        if (maxBytes != null && received > maxBytes) throw DownloadTooLargeException();
        await output.writeFrom(chunk);
        if (total != null &&
            total > 0 &&
            sinceUpdate.elapsedMilliseconds >= 150) {
          progress(received / total);
          sinceUpdate.reset();
        }
      }
    } finally {
      await output.close();
    }
    if (cancellation.isCancelled) {
      throw const SocketException('Download paused');
    }
    if (received == 0 || (total != null && received != total)) {
      throw const HttpException('Audio stream ended early');
    }
    return await part.rename(complete.path);
  } finally {
    if (!finished.isCompleted) finished.complete();
  }
}

String? _validator(http.StreamedResponse response) {
  final etag = response.headers['etag'];
  if (etag != null && etag.startsWith('"')) return etag;
  return response.headers['last-modified'];
}

class _ResumeInfo {
  _ResumeInfo(this.resource, this.validator, this.total);
  final String resource;
  final String validator;
  final int total;

  static Future<_ResumeInfo?> read(File file) async {
    try {
      final json = jsonDecode(savedText(await file.readAsString())) as Map;
      return _ResumeInfo(
        json['resource'] as String,
        json['validator'] as String,
        json['total'] as int,
      );
    } catch (_) {
      return null;
    }
  }
}
