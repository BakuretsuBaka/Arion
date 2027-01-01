import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'library.dart' show audioExtensions;

/// Links that arrive one right after another, passed on together, by name:
/// files opened together in Explorer come in no particular order.
class LinkBatch {
  LinkBatch(this._begin, {this.quiet = const Duration(milliseconds: 500)});

  /// Called as the first link of a batch arrives, so that what counts from
  /// then does; returns what takes the batch.
  final void Function(List<String> links) Function() _begin;
  void Function(List<String> links)? _open;
  final Duration quiet;
  final _links = <String>[];
  Timer? _timer;

  void add(String link) {
    _open ??= _begin();
    if (!_links.contains(link)) _links.add(link);
    _timer?.cancel();
    _timer = Timer(quiet, () {
      final links = [..._links]..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      _links.clear();
      final open = _open!;
      _open = null;
      open(links);
    });
  }

  void cancel() => _timer?.cancel();
}

/// The audio file a link or command-line argument points at, or null when it
/// isn't one.
///
/// Files reach Arion as `file:` links (macOS Finder, and Windows and Linux
/// while Arion is running), plain paths (a Windows or Linux double-click that
/// starts Arion), or `content:` links (Android, handled by [isContentLink]).
String? audioFilePathFromLink(String text, {bool? windows}) {
  final isWindows = windows ?? Platform.isWindows;
  final link = text.trim();
  String? path;
  if (link.startsWith('file:')) {
    try {
      path = Uri.parse(link).toFilePath(windows: isWindows);
    } on Object {
      return null;
    }
  } else if (RegExp(r'^[a-zA-Z]:(\\|/|%5[cC]|%2[fF])').hasMatch(link)) {
    // A Windows path, possibly run through Uri.parse and toString on its way
    // here, which turns its backslashes into slashes and escapes spaces.
    // A real path (backslashes or spaces in it) is kept exactly: a % in a
    // file name is just a letter.
    var decoded = link;
    if (!link.contains(r'\') && !link.contains(' ')) {
      try {
        decoded = Uri.decodeFull(link);
      } on ArgumentError {
        decoded = link;
      } on FormatException {
        decoded = link;
      }
    }
    path = decoded[0].toUpperCase() + decoded.substring(1);
    if (isWindows) path = path.replaceAll('/', r'\');
  } else if (link.startsWith('/') || isWindows && link.startsWith(r'\\')) {
    path = link;
  }
  if (path == null) return null;
  return audioExtensions.contains(p.extension(path).toLowerCase())
      ? path
      : null;
}

/// The music in files and folders dropped on the window: the audio files, and
/// those anywhere inside a dropped folder, in name order. Hidden files and
/// everything else are left out.
Future<List<String>> droppedAudioFiles(Iterable<String> paths, {int limit = 2000}) async {
  bool audio(String path) => !p.basename(path).startsWith('.') && audioExtensions.contains(p.extension(path).toLowerCase());
  final out = <String>[];

  Future<void> walk(Directory folder) async {
    final List<FileSystemEntity> entries;
    try {
      entries = await folder.list(followLinks: false).toList();
    } on FileSystemException {
      return; // Not ours to read; the others still play.
    }
    entries.sort((a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()));
    for (final e in entries) {
      if (out.length >= limit) return;
      if (e is Directory && !p.basename(e.path).startsWith('.')) {
        await walk(e);
      } else if (e is File && audio(e.path)) {
        out.add(e.path);
      }
    }
  }

  for (final path in paths) {
    if (out.length >= limit) break;
    if (await FileSystemEntity.isDirectory(path)) {
      await walk(Directory(path));
    } else if (audio(path)) {
      out.add(path);
    }
  }
  return out;
}

/// Android hands over files as `content:` links that only Android can read.
bool isContentLink(String text) => text.trim().startsWith('content://');

/// The audio files among command-line [args], in order. A name on its own, as
/// typed in a terminal, is one in the folder Arion was started from.
List<String> audioFilesFromArguments(List<String> args) => [
  for (final a in args)
    ?(audioFilePathFromLink(a) ?? (File(a).existsSync() ? audioFilePathFromLink(File(a).absolute.path) : null)),
];

/// macOS and Linux hand over opened files through Arion's own channel
/// (app_links drops them). Calls [open] with every file of each request, as
/// `file:` links in the order they came: on macOS also the request that started
/// the app, which on Linux is in [launchFiles].
Future<void> listenForOpenedFiles(Future<void> Function(List<String> links) open) async {
  const channel = MethodChannel('arion/openfile');
  Future<void> first(Object? paths) async {
    if (paths is! List) return;
    final links = [
      for (final path in paths)
        if (path is String) Uri.file(path, windows: false).toString(),
    ];
    if (links.isNotEmpty) await open(links);
  }

  channel.setMethodCallHandler((call) async {
    if (call.method == 'opened') await first(call.arguments);
  });
  try {
    await first(await channel.invokeMethod<Object?>('take'));
  } on MissingPluginException {
    // Not running inside the app (tests).
  }
}

/// Audio files Windows and Linux were started with (`arion song.flac`).
/// Android delivers files through app_links instead, and so does Windows once
/// Arion is running.
List<String> launchFiles = const [];

/// A copy of an Android `content:` file that Arion can read, or null when it
/// can't be copied. Done by the Android side, which is the only one allowed to
/// open it.
Future<String?> copyContentFile(String link) async {
  try {
    return await const MethodChannel(
      'arion/openfile',
    ).invokeMethod<String>('copy', {'uri': link.trim()});
  } on PlatformException {
    return null;
  }
}

/// Deletes copies made by [copyContentFile], of which [copy] is one: all but
/// the newest [spare] and those [keep] says are still used. A song you liked
/// or put into a playlist may have no other file.
Future<void> tidyOpenedFiles(String copy, {required bool Function(String path) keep, int spare = 25}) async {
  // Each copy has a folder of its own.
  final root = Directory(p.dirname(p.dirname(copy)));
  if (p.basename(root.path) != 'opened') return;
  try {
    final folders = <(Directory, DateTime)>[
      for (final entry in await root.list(followLinks: false).toList())
        if (entry is Directory) (entry, (await entry.stat()).modified),
    ]..sort((a, b) => b.$2.compareTo(a.$2));
    for (final (folder, _) in folders.skip(spare)) {
      final files = await folder.list(followLinks: false).toList();
      if (!files.any((file) => keep(file.path))) await folder.delete(recursive: true);
    }
  } on FileSystemException {
    // Next time.
  }
}
