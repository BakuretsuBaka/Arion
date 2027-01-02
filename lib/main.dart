import 'dart:math' show max;
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart' hide Track;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/track.dart';
import 'core/track_query.dart';
import 'core/upload_title.dart';
import 'services/hifi_servers.dart';
import 'services/ios_container.dart';
import 'services/snapshot_writer.dart';
import 'services/network_status.dart';
import 'services/settings_file.dart';
import 'services/next_preload.dart';
import 'services/page_songs.dart';
import 'services/artist_memory.dart';
import 'services/artist_names.dart';
import 'services/genre_lookup.dart';
import 'services/year_lookup.dart';
import 'services/archive_account.dart';
import 'services/auto_backup.dart';
import 'services/sharing.dart' show backupData;
import 'services/artist_images.dart';
import 'services/artwork_cache.dart';
import 'services/app_shutdown.dart';
import 'services/album_folders.dart';
import 'services/clean_names.dart';
import 'services/remix_render.dart';
import 'services/automatic_cover_backfill.dart';
import 'services/device_sync.dart';
import 'services/downloads.dart';
import 'services/explicit_first.dart';
import 'services/flac_first.dart';
import 'services/large_cover.dart';
import 'services/library.dart';
import 'services/links.dart' show songAtLink;
import 'services/liked_copies.dart';
import 'services/listening_history.dart';
import 'services/login_sync.dart';
import 'services/discord_presence.dart';
import 'services/listenbrainz.dart';
import 'services/home_widget.dart';
import 'services/recap_season.dart';
import 'ui/recap_art.dart';
import 'services/open_files.dart';
import 'services/podcast_library.dart';
import 'sources/podcasts.dart';
import 'services/offline_mode.dart';
import 'services/music_app.dart';
import 'services/lyrics.dart';
import 'l10n/tr.dart';
import 'services/desktop_window.dart';
import 'services/jam.dart';
import 'services/loudness.dart';
import 'services/waveform.dart';
import 'services/non_music_skips.dart';
import 'services/jam_files.dart';
import 'services/media_session.dart';
import 'ui/switch_theme.dart';
import 'ui/widgets/track_actions.dart' show appMessenger, toastAnywhere;
import 'ui/widgets/portrait_phones.dart';
import 'ui/widgets/sheet_route.dart';
import 'ui/mini_window.dart';
import 'services/new_episodes.dart';
import 'services/april_first.dart';
import 'services/player.dart';
import 'services/replacement.dart';
import 'services/app_icon.dart';
import 'services/settings.dart';
import 'services/song_details.dart';
import 'services/songlink.dart';
import 'services/updater.dart';
import 'services/url_scheme.dart';
import 'services/user_library.dart';
import 'services/window_state.dart';
import 'sources/radio_browser.dart';
import 'services/song_radio.dart';
import 'services/steady_frames.dart';
import 'services/lrc_files.dart';
import 'services/track_metadata.dart';
import 'sources/archive.dart';
import 'sources/audius.dart';
import 'sources/bandcamp.dart';
import 'sources/listenfree.dart';
import 'sources/mailru.dart';
import 'sources/direct_streams.dart';
import 'sources/hifi.dart';
import 'sources/netease.dart';
import 'services/game_songs.dart';
import 'sources/khinsider.dart';
import 'sources/zophar.dart';
import 'sources/musify.dart';
import 'sources/saavn.dart';
import 'sources/soundcloud.dart';
import 'sources/soundcloud_web.dart';
import 'sources/youtube_music.dart';
import 'services/ytdlp.dart';
import 'sources/resolver.dart';
import 'sources/source.dart';
import 'ui/home.dart';
import 'ui/search_request.dart';
import 'ui/widgets/pointer_popup.dart';

Future<void> main(List<String> args) async {
  launchFiles = audioFilesFromArguments(args);
  WidgetsFlutterBinding.ensureInitialized();
  watchPointer();
  if (Platform.isIOS) {
    SteadyFrames(refreshRate: () => ui.PlatformDispatcher.instance.implicitView?.display.refreshRate ?? 60).install();
  }
  MediaKit.ensureInitialized();
  unawaited(RemixRender.check());
  PaintingBinding.instance.imageCache
    ..maximumSize = 400
    ..maximumSizeBytes = 64 * 1024 * 1024;
  final supportFuture = getApplicationSupportDirectory();
  final settingsRead = !(Platform.isWindows || Platform.isLinux) || await checkSettingsFile(await supportFuture);
  final prefs = await SharedPreferences.getInstance();
  // Read before anything is saved: no settings (and below, no library) means
  // Arion was never used here.
  final unused = prefs.getKeys().isEmpty;
  final windowReady = WindowState.restore(prefs);
  final settings = SettingsService(prefs);
  final support = await supportFuture;
    if (Platform.isIOS) {
    final home = SettingsService.iosHome = (await getApplicationDocumentsDirectory()).parent.path;
    movedPaths = await followIosContainer(home: home, support: support, prefs: prefs);
  }
  if (unused && !File(p.join(support.path, 'library.json')).existsSync()) settings.setupPending = true;
  // Every service that acts differently offline binds to this one switch.
  final offlineMode = OfflineMode(settings.offlineMode);
  final artwork = ArtworkCache(
    Directory(p.join(support.path, 'download_covers')),
  );
  offlineMode.bind((v) => artwork.offline = v);
  offlineMode.bind((v) => httpClient.offline = v);
  final user = await UserLibrary.load(directory: support, downloadFolder: settings.downloadFolder);
  FieldQuery.fileOf = user.playableFileForDisplay;
  final library = LibraryService(
    user,
    artworkDirectory: Directory(p.join(support.path, 'local_covers')),
  );
  offlineMode.bind((v) => library.offlineMode = v);
  UploadTitle.followed = () => user.followedArtists;
  UploadTitle.credits = () => [
    for (final t in library.tracks)
      if (!t.isRadio && !t.isPodcast) (t.artist, isCatalogueCredit(t)),
  ];
  final coverBackfill = AutomaticCoverBackfill(
    library,
    user,
    settings,
    artwork,
    File(p.join(support.path, 'cover_checks.json')),
  );
  final cleanNames = CleanNames(library, user, settings)..onWritten = (n) => toastAnywhere(tr('Cleaned up names in {0} files', ['$n']));
  // After a scan, and when a setting that changes the names does.
  var contentSeen = -1;
  library.addListener(() {
    if (library.scanning || contentSeen == library.contentRevision) return;
    contentSeen = library.contentRevision;
    unawaited(cleanNames.run());
  });
  final musify = MusifySource();
  final ytdlp = YtDlp();
  offlineMode.bind((v) => ytdlp.offline = v);
  final readGames = ReadGames(Directory(p.join(support.path, 'read_games')));
  late final DownloadService downloads;
  final khinsiderSongs = KhinsiderSongs(Directory(p.join(support.path, 'khinsider_songs')), allowed: () => downloads.mayFetchNow());
  final khinsider = KhinsiderSource(preferFlac: () => settings.preferFlac, songs: khinsiderSongs, read: readGames);
  final hifi = HifiSource(server: () => settings.hifiHost, preferFlac: () => settings.preferFlac, moreMirrors: HifiServers(prefs, enabled: () => settings.findHifiServers).call);
  final netease = NetEaseSource(enabled: () => settings.sourceEnabled(NetEaseSource.sourceId), preferFlac: () => settings.preferFlac);
  final youtube = YouTubeMusicSource();
  final soundcloudWeb = SoundCloudWeb();
  final artistImages = ArtistImageService(youtube);
  offlineMode.bind((v) => artistImages.offline = v);
  final archiveAccount = ArchiveAccount(prefs, client: httpClient);
  final resolver = StreamResolver(
    musify,
    ytdlp,
    khinsider,
    archive: archiveAccount,
    hifi: hifi,
    netease: netease,
    direct: DirectStreams(join: ytdlp.joined, soundcloud: soundcloudWeb),
  );
  resolver.anyPage = settings.mayOpenAnyPage;
  downloads = DownloadService(
    resolver,
    artwork: artwork,
    downloadedPath: user.downloadedPath,
    journal: Directory(p.join(support.path, 'download_jobs')),
  );
  offlineMode.bind((v) => downloads.offline = v);
  final musicApp = MusicApp(settings);
  user.downloadRoot = () => settings.downloadFolder;
  final updater = UpdateService();
  offlineMode.bind((v) => updater.offline = v);

  /// Runs [apply] when the part of the settings that [read] picks out
  /// changes, not on every change (theme, recent searches, …).
  void watch<T>(T Function() read, void Function(T value) apply) {
    var last = read();
    settings.addListener(() {
      final value = read();
      if (value == last) return;
      last = value;
      apply(value);
    });
  }

  String saavnHost() =>
      settings.saavnHost.isEmpty ? SaavnSource.defaultHost : settings.saavnHost;
  final listenFree = ListenFreeSource(quality: settings.saavnQuality);
  final publicSaavn = ListenFreeSource(quality: settings.saavnQuality, hosts: ListenFreeSource.publicHosts);
  final saavn = SaavnSource(
    quality: settings.saavnQuality,
    host: saavnHost(),
    fallback: () => settings.offlineMode
        ? null
        : settings.sourceEnabled(listenFree.id)
        ? listenFree
        // Without ListenFree the public servers still stand in, but not for a
        // server of your own.
        : settings.saavnHost.isEmpty
        ? publicSaavn
        : null,
  );
  watch(
    () => (settings.saavnQuality, saavnHost()),
    (v) => saavn
      ..quality = v.$1
      ..host = v.$2,
  );
  watch(() => settings.saavnQuality, (q) => listenFree.quality = publicSaavn.quality = q);
  downloads
    ..ownCover = user.coverPath
    ..standInCover = SongDetails.shared.listCover
    ..completeDetails = SongDetails(musify: musify, sharpCover: MusifySource.sharperCover).complete
    ..onDownloaded = (track, path) {
      user.applyDetails(track);
      user.markDownloaded(track, path);
      if (Platform.isMacOS && settings.addToMusicApp && !track.isPodcast) unawaited(musicApp.add([(track.id, path)]));
    }
    ..onRecorded = user.flushed
    ..shouldRestore = user.wantsDownload
    ..indexArtwork = library.indexDownloadArtwork
    ..exactOnly = user.onlyForRemixes
    ..hasRemix = user.isRemixOriginal
    ..shouldRecoverMissing = (track) => user.requestsOfflineDownload(
      track,
      includeLiked: settings.downloadLiked,
    );
  // Liked Songs are kept offline: liking downloads, unliking deletes the copy.
  user.onLiked = (tracks) {
    if (!settings.downloadLiked) return;
    for (final t in tracks.map(user.toDownload).where((t) => t.isDownloadable)) {
      downloads.download(t, settings.downloadFolder);
    }
  };
  user.onWantOffline = (tracks) {
    for (final t in tracks.map(user.toDownload).where((t) => t.isDownloadable)) {
      downloads.download(t, settings.downloadFolder);
    }
  };
  user.onUnliked = downloads.forget;
  user.onPruned = downloads.forgetUnwanted;
  downloads
    ..shareCopy = user.shareDownload
    ..sameSong = user.sameDownload;
  final radio = RadioBrowser(client: httpClient);
  final player = PlayerService(user, resolver)
    ..cachedArtwork = ((track) =>
        artwork.archivePathFor(track, verify: false) ??
        library.resolveForDisplay(track).artPath ??
        (track.artBytes == null
            ? artwork.pathFor(track.artUrl, verify: false)
            : null))
    ..fetchArtwork = ((url) => artwork.cache(url, forDisplay: true))
    ..autoSkip = settings.skipUnplayable
    ..gapless = settings.gapless
    ..onStationStarted = radio.countClick
    ..findRadioAlternatives = radio.alternatives
    ..onUnreadableDownload = ((track) {
      if (user.wantsDownload(track)) {
        unawaited(downloads.download(track, settings.downloadFolder));
      }
    })
    ..onDurationKnown = (track, length) => user.learnDuration(track, length);
  offlineMode.bind(player.setOfflineMode);
  // A phone's volume is the system's.
  if (!Platform.isAndroid && !Platform.isIOS) {
    unawaited(player.setVolume(settings.volume));
    Timer? saving;
    player.onVolume = (v) {
      saving?.cancel();
      // Muted counts as loud as it was before.
      if (v > 0) saving = Timer(const Duration(seconds: 1), () => settings.volume = v);
    };
  }
  player.hasInternet = reachesInternet;
  player.onBlocked = () => toastAnywhere(tr('You chose not to play this artist'));
  player.preload = NextPreload(
    downloads.fetchAhead,
    () async => Directory(p.join((await getTemporaryDirectory()).path, 'next_song')),
    allowed: downloads.mayFetchAhead,
  );
  String? lastCover;
  void refreshCurrentCover() {
    final track = player.current;
    final path = track == null ? null : player.cachedArtwork?.call(track);
    if (path == lastCover) return;
    lastCover = path;
    player.refreshArtwork();
  }

  artwork.addListener(refreshCurrentCover);
  library.addListener(refreshCurrentCover);
  final sessionFile = File(p.join(support.path, 'queue.json'));
  if (settings.resumeSession) {
    player.setSessionFile(sessionFile);
  }
  final lyrics = LyricsService(fileFor: user.playableFileForDisplay)..enabled = settings.lyricsEnabled..searchLyrics = settings.searchLyrics;
  FieldQuery.sung = lyrics.sings;
  offlineMode.bind((v) => lyrics.offline = v);
  // Saved albums keep their downloads in a folder of their own.
  final albumFolders = AlbumFolders(
    user,
    root: () => settings.downloadFolder,
    busy: (id) => player.current?.id == id,
    onMoved: (paths) async {
      for (final path in paths) {
        await library.indexDownloadArtwork(path);
      }
      // Forget the old places, so no ghost copies show up as local songs.
      await library.scan([...settings.libraryFolders, settings.downloadFolder]);
    },
  );

  /// Keeps a download's lyrics where the settings say: in Arion, in the
  /// file's tags, beside it.
  /// [written]: the file has them already.
  Future<void> keepLyrics(Track t, String? path, {bool written = false}) async {
    if (!lyrics.enabled || t.isRadio || t.isPodcast) return;
    try {
      if (settings.lyricsWithDownloads) await lyrics.save(t);
      final mode = settings.lyricsInTags;
      if (written || path == null || (mode == 'off' && !settings.lyricsLrcFiles)) return;
      // Only files Arion downloaded itself are ever written to.
      if (!p.isWithin(settings.downloadFolder, path)) return;
      final found = await lyrics.get(t);
      if (found == null) return;
      final lines = found.synced;
      // Not moved into or out of an album folder while it is written to.
      await albumFolders.hold(t.id, () async {
        final path = user.downloadedPath(t);
        if (path == null) return;
        if (mode != 'off') {
          final words = lines == null
              ? found.plain ?? ''
              : mode == 'timed'
              ? lrcText(lines)
              : lines.map((l) => l.text).join('\n');
          await TrackMetadata.addLyrics(path, words);
        }
        if (settings.lyricsLrcFiles && lines != null) await writeLrc(path, lines);
      });
    } catch (e) {
      debugPrint('Could not keep lyrics: ${e.runtimeType}');
    }
  }

  final downloaded = downloads.onDownloaded;
  downloads.onDownloaded = (track, path) {
    downloaded?.call(track, path);
    unawaited(keepLyrics(track, path));
  };
  // Songs downloaded before, one at a time.
  var savingLyrics = false, lyricsAgain = false;
  Future<void> saveLyricsOfDownloads() async {
    if (savingLyrics) {
      lyricsAgain = true;
      return;
    }
    savingLyrics = true;
    final tracks = user.downloadedTracksForDisplay.toList();
    // Looked up in one go: most files have theirs from an earlier start.
    final without = await TrackMetadata.withoutLyrics(
      [for (final t in tracks) ?user.downloadedPath(t)],
      tags: settings.lyricsInTags != 'off',
      lrc: settings.lyricsLrcFiles,
    );
    for (final t in tracks) {
      if (!lyrics.enabled || offlineMode.value) break;
      final path = user.downloadedPath(t);
      await keepLyrics(t, path, written: !without.contains(path));
    }
    savingLyrics = false;
    if (lyricsAgain) {
      lyricsAgain = false;
      await saveLyricsOfDownloads();
    }
  }
  // Back online: catch up on what was skipped while offline.
  offlineMode.addListener(() {
    if (offlineMode.value) return;
    downloads.recoverMissing(
      user.missingOfflineDownloads(includeLiked: settings.downloadLiked),
      settings.downloadFolder,
    );
    unawaited(artwork.backfill(user.downloadedTracksForDisplay));
    unawaited(ytdlp.update());
    unawaited(saveLyricsOfDownloads());
  });
  final loudness = LoudnessService(support);
  player.loudness = loudness;
  AppShutdown.register(() async => loudness.save());
  final waveforms = WaveformService(support);
  AppShutdown.register(() async => waveforms.save());
  player.silence = settings.skipSilence ? waveforms : null;
  watch(() => settings.skipSilence, (v) => player.silence = v ? waveforms : null);
  void applyAudio() {
    player.fadeSeconds = settings.fadeSeconds;
    player.setAudioEffects(
      normalize: settings.normalizeVolume,
      eq: settings.eqOn ? settings.eqGains : null,
    );
  }

  applyAudio();
  downloads.wifiOnly = settings.wifiOnlyDownloads;
  watch(() => settings.wifiOnlyDownloads, (v) => downloads.wifiOnly = v);
  downloads.aheadWifiOnly = settings.wifiOnlyAhead;
  watch(() => settings.wifiOnlyAhead, (v) => downloads.aheadWifiOnly = v);
  final network = Platform.isAndroid || Platform.isIOS ? NetworkStatus() : null;
  watch(() => settings.offlineMode, (v) {
    offlineMode.value = v;
    if (!v) network?.choseOfflineMode = false;
  });
  watch(
    () => (settings.fadeSeconds, settings.normalizeVolume, settings.eqOn, settings.eqGains.join(',')),
    (_) => applyAudio(),
  );
  watch(() => settings.lyricsEnabled, (v) => lyrics.enabled = v);
  watch(() => settings.searchLyrics, (v) => lyrics.searchLyrics = v);
  watch(
    () => (settings.lyricsEnabled, settings.lyricsWithDownloads, settings.lyricsInTags, settings.lyricsLrcFiles),
    (_) => unawaited(saveLyricsOfDownloads()),
  );
  lyrics.otherSource = (artist, title, duration) => youtube.lyricsFor(artist, title, duration: duration);
  lyrics.otherSources = settings.lyricsOtherSources;
  watch(() => settings.lyricsOtherSources, (v) => lyrics.otherSources = v);
  lyrics.wordByWord = settings.wordLyrics;
  watch(() => settings.wordLyrics, (v) => lyrics.wordByWord = v);
  artistImages.lookupsEnabled = settings.lookupArtistPhotos;
  watch(() => settings.lookupArtistPhotos, (v) => artistImages.lookupsEnabled = v);
  // A Musify song that is played or liked is told its real album.
  Future<void> nameAlbum(Track t) async {
    final full = await musify.withRelease(t);
    if (identical(full, t)) return;
    user.applyDetails(full);
    player.refreshTrack(full);
  }

  // A KHInsider song opened while the mirror was away knows little of itself:
  // its album is asked for again when it plays, and any album read fills in
  // what saved songs of it lack.
  khinsider.savedFromList = (url) => user.storedUnder('${KhinsiderSource.scheme}$url#');
  khinsider.onRead = (songs) {
    final lacking = [
      for (final s in songs)
        if (user.stored(s.id) case final kept? when KhinsiderSource.lacksDetails(kept)) s,
    ];
    if (lacking.isNotEmpty) user.fillIn(lacking, KhinsiderSource.filled);
    final playing = player.current;
    if (playing == null || !KhinsiderSource.lacksDetails(playing)) return;
    final full = songs.where((s) => s.id == playing.id).firstOrNull;
    if (full != null) player.refreshTrack(library.resolve(KhinsiderSource.filled(playing, full)));
  };
  String? khinsiderAsked;
  player.addListener(() {
    final t = player.current;
    if (t == null || !player.playing || t.id == khinsiderAsked || settings.offlineMode) return;
    khinsiderAsked = t.id;
    unawaited(khinsider.completeLater(t));
  });

  String? albumAsked;
  player.addListener(() {
    final t = player.current;
    if (t == null || !t.albumIsPlaceholder || t.id == albumAsked || settings.offlineMode) return;
    albumAsked = t.id;
    unawaited(nameAlbum(t));
  });
  // A page's song whose file couldn't be read is tried again when it plays.
  Future<void> readAgain(Track t) async {
    final now = await PageSongs.readAgain(t, user, library.ownFiles);
    if (now == null) return;
    now.id == t.id ? player.refreshTrack(library.resolve(now)) : player.replaceTrack(t.id, now);
  }

  String? tagsAsked;
  player.addListener(() {
    final t = player.current;
    if (t == null || !player.playing || t.id == tagsAsked || settings.offlineMode) return;
    tagsAsked = t.id;
    unawaited(readAgain(t));
  });
  // Likes too; more than one at once is an album, which names itself.
  final downloadLiked = user.onLiked;
  user.onLiked = (tracks) {
    if (tracks.length == 1 && !settings.offlineMode) unawaited(nameAlbum(tracks.single));
    downloadLiked?.call(tracks);
  };
  SongLink.shareAsSongLink = settings.shareSongLinks;
  watch(() => settings.shareSongLinks, (v) => SongLink.shareAsSongLink = v);
  SongLink.enabled = settings.songLinkLookup;
  watch(() => settings.songLinkLookup, (v) => SongLink.enabled = v);
  SongDetails.lookupAnyCover = settings.lookupCovers;
  watch(() => settings.lookupCovers, (v) {
    SongDetails.lookupAnyCover = v;
    library.genresChanged();
  });
  // Android's side has to be told at every start; iOS remembers.
  if (Platform.isAndroid) unawaited(AppIcon.set(settings.appIcon));
  UploadTitle.verify = settings.checkTitleArtists;
  watch(() => settings.checkTitleArtists, (v) => UploadTitle.verify = v);
  UploadTitle.enabled = settings.namesFromTitles;
  watch(() => settings.namesFromTitles, (v) => UploadTitle.enabled = v);
  watch(() => (settings.cleanNamesInFiles, settings.namesFromTitles, settings.featuredArtists, settings.producerCredits), (_) => unawaited(cleanNames.run()));
  watch(() => settings.skipUnplayable, (v) => player.autoSkip = v);
  watch(() => settings.gapless, (v) => player.gapless = v);
  watch(() => settings.resumeSession, (v) => player.setSessionFile(v ? sessionFile : null));
  // Fetch lyrics in the background as each song starts, so they're ready
  // when you open them (and saved for offline).
  (String, String?)? lyricsFor;
  player.addListener(() {
    var t = player.current;
    if (t == null || t.isRadio) return;
    // A remix is sung to its original's words.
    if (t.remix != null) t = user.sourceOf(t);
    final file = user.playableFile(t);
    if ((t.id, file) == lyricsFor) return;
    lyricsFor = (t.id, file);
    if (t.origin == TrackOrigin.archive) {
      final original = user.stored(t.id);
      unawaited(
        artwork.cacheArchiveCover(
          original != null && original.path == null ? original : t,
        localPath: file,
          headers: archiveAccount.signedIn ? archiveAccount.headers : null,
        ),
      );
    }
    if (settings.lyricsEnabled && !t.isPodcast) lyrics.get(t);
  });
  // Musify's large covers are looked up elsewhere: have this one and the next
  // ready, and on the song itself.
  Object? coversFor;
  player.addListener(() {
    final songs = [?player.current, ?player.firstUpNext];
    final key = [for (final s in songs) '${s.id}|${s.album}|${s.artUrl}'].join('\n');
    if (key == coversFor || offlineMode.value) return;
    coversFor = key;
    for (final song in songs) {
      if (song.origin != TrackOrigin.musify || song.artBytes != null || library.resolveForDisplay(song).artPath != null) continue;
      unawaited(useLargeCover(song, user: user, player: player, cache: artwork));
    }
  });
  MusifySource.covers = settings.musifyCovers;
  watch(() => settings.musifyCovers, (v) {
    MusifySource.covers = v;
    coversFor = null;
    user.forgetLargeCovers();
    player.refreshArtwork();
  });

  final archive = ArchiveSource()..podcasts = settings.podcasts;
  watch(() => settings.podcasts, (v) => archive.podcasts = v);
  final onlineSources = <OnlineSource>[
    saavn,
    youtube,
    SoundCloudSource(ytdlp, web: soundcloudWeb),
    archive,
    musify,
    khinsider,
    BandcampSource(),
    AudiusSource(),
    MailRuSource(),
    listenFree,
    ZopharSource(preferFlac: () => settings.preferFlac, read: readGames),
    hifi,
    netease,
  ];
  artistImages.allSources = () => onlineSources;
  artistImages.yourSources = library.sourcesOf;
  artistImages.sources = () => [
    for (final s in onlineSources)
      if (settings.sourceEnabled(s.id)) s,
  ];
  player.findReplacements = (song) => findReplacements(song, [
    for (final s in onlineSources)
      if (settings.sourceEnabled(s.id)) s,
  ]);
  downloads.findReplacements = player.findReplacements;
  final flac = FlacFirst(
    sources: () => [
      if (settings.preferFlac && !settings.offlineMode)
        // The two that have FLAC, in the order of your sources.
        for (final s in settings.inSourceOrder(onlineSources, (s) => s.id))
          if (settings.sourceEnabled(s.id))
            if (s == hifi)
              (origin: TrackOrigin.hifi, search: hifi.search, stream: hifi.stream)
            else if (s == netease)
              (origin: TrackOrigin.netease, search: netease.searchFlac, stream: netease.stream),
    ],
  );
  player.flac = flac;
  downloads.flac = flac;
  final explicit = ExplicitFirst(
    enabled: () => settings.preferExplicit && !settings.offlineMode,
    // The sources that mark explicit songs.
    searches: () => [
      for (final s in onlineSources)
        if ((s is YouTubeMusicSource || s is HifiSource || s is ListenFreeSource || s is SaavnSource) && settings.sourceEnabled(s.id))
          (query) async => [for (final r in await s.search(query)) ?r.track],
    ],
  );
  player.explicit = explicit;
  downloads.explicit = explicit;
  final names = ArtistNames(File(p.join(support.path, 'artist_names.json')));
  await names.load();
  ArtistNames.shared = names;
  final artists = ArtistMemory(File(p.join(support.path, 'artists.json')));
  await artists.load();
  artists.enabled = settings.rememberArtists;
  watch(() => settings.rememberArtists, (v) => artists.enabled = v);
  ArtistMemory.shared = artists;
  // Deezer lists odd strings as artists too, followed by next to nobody.
  UploadTitle.exists = (name) async => ((await names.followers(name).catchError((Object _) => null)) ?? 0) >= 50;
  names.enabled = settings.lookupArtistNames;
  watch(() => settings.lookupArtistNames, (v) => names.enabled = v);
  names.addListener(library.artistNamesChanged);
  void applyYourNames() => names.setYours(settings.artistsTogether, settings.artistsApart);
  applyYourNames();
  void applyGuests() {
    Track.featured = settings.featuredArtists;
    Track.producers = settings.producerCredits;
  }
  applyGuests();
  watch(() => '${settings.featuredArtists} ${settings.producerCredits}', (_) {
    applyGuests();
    Track.namesRevision++;
    library.artistNamesChanged();
  });
  watch(() => '${settings.artistsTogether.join('\n')}\n\n${settings.artistsApart.join('\n')}', (_) => applyYourNames());
  final genreLookup = GenreLookup(File(p.join(support.path, 'genres.json')));
  await genreLookup.load();
  GenreLookup.shared = genreLookup;
  genreLookup.enabled = settings.lookupGenres;
  watch(() => settings.lookupGenres, (v) => genreLookup.enabled = v);
  genreLookup.addListener(library.genresChanged);
  final yearLookup = YearLookup(File(p.join(support.path, 'years.json')));
  await yearLookup.load();
  YearLookup.shared = yearLookup;
  yearLookup.addListener(library.genresChanged);
  GenreLookup.limit = settings.genreLimit;
  watch(() => settings.genreLimit, (v) {
    GenreLookup.limit = v;
    library.genresChanged();
  });
  final nonMusic = NonMusicSkips(File(p.join(support.path, 'sponsorblock.json')));
  await nonMusic.load();
  nonMusic.unrated = settings.skipNonMusicUnrated;
  player.nonMusic = settings.skipNonMusic ? nonMusic : null;
  watch(() => settings.skipNonMusic, (v) => player.nonMusic = v ? nonMusic : null);
  watch(() => settings.skipNonMusicUnrated, (v) => nonMusic.unrated = v);
  final history = await ListeningHistory.load(File(p.join(support.path, 'history.json')));
  player
    ..musicSpeed = settings.musicSpeed
    ..podcastSpeed = settings.podcastSpeed;
  watch(() => (settings.musicSpeed, settings.podcastSpeed), (_) => player.useSpeeds(settings.musicSpeed, settings.podcastSpeed));
  if (!settings.preservePitch) player.setPreservePitch(false).ignore();
  if (Platform.isAndroid) HomeWidget(player);
  final listenBrainz = ListenBrainz(settings);
  PlayCounter(player, settings, history, listenBrainz);
  // What couldn't be sent last time.
  listenBrainz.flush().ignore();
  offlineMode.addListener(() {
    if (!offlineMode.value) listenBrainz.flush().ignore();
  });
  if (Platform.isMacOS || Platform.isWindows || Platform.isLinux) DiscordPresence(player, settings);
  // In its season: the recap, and the year's Top Songs playlist.
  final recapSeason = RecapSeason(prefs, user, history, settings, drawCover: TopSongsArt.png);
  recapSeason.refresh();
  // Also once there are enough songs, or the settings are turned on, later.
  history.addListener(recapSeason.refresh);
  settings.addListener(recapSeason.refresh);
  // Downloaded Arion playlists follow what is in them now.
  void followMixes() {
    if (user.mix('onRepeat') != null) user.updateMix('onRepeat', history.onRepeat());
    if (user.mix('repeatRewind') != null) user.updateMix('repeatRewind', history.repeatRewind());
  }

  history.addListener(followMixes);
  followMixes();
  final podcasts = await PodcastLibrary.load(support);
  final autoBackup = AutoBackup(settings, () => backupData(user, settings, history, podcasts, lyrics));
  final jamFiles = JamFiles(
    user: user,
    library: library,
    temporary: Directory(p.join(support.path, 'jam')),
    keepIn: () => p.join(settings.downloadFolder, 'Jam'),
    folders: () => [...settings.libraryFolders, settings.downloadFolder],
    onKept: (id, kept) {
      player.replaceTrack(id, kept);
      history.replaceTrack(id, kept);
      unawaited(lyrics.moveChoice(id, kept.id));
    },
  );
  TrackMetadata.aboutToEdit = user.aboutToEdit;
  final likedCopies = LikedCopies(
    user: user,
    library: library,
    enabled: () => settings.copyLikedFiles,
    folders: () => [...settings.libraryFolders, settings.downloadFolder],
    keepIn: () => p.join(settings.downloadFolder, 'Liked'),
    skip: p.join(support.path, 'jam'),
    onCopied: (id, copy) {
      player.replaceTrack(id, copy);
      history.replaceTrack(id, copy);
      unawaited(lyrics.moveChoice(id, copy.id));
    },
  );
  final likedBefore = user.onLiked;
  user.onLiked = (tracks) {
    likedBefore?.call(tracks);
    unawaited(likedCopies.keep(tracks).catchError((Object e) => debugPrint('Could not copy liked files: ${e.runtimeType}')));
  };
  // What an earlier Jam left behind.
  unawaited(jamFiles.clear().catchError((Object e) => debugPrint('Could not clear Jam files: ${e.runtimeType}')));
  youtube.onIncomplete = () => toastAnywhere(tr('Couldn’t load the whole list'));
  final jam = JamService(player, onlineSources, files: jamFiles)
    ..sourceOn = ((id) => !settings.offlineMode && settings.sourceEnabled(id))
    ..onNotice = toastAnywhere
    ..myName = (() => settings.shareName)
    ..myPicture = (() => settings.profilePicture)
    ..onlineCopy = user.onlineCopy
    ..sourceOf = user.sourceOf
    ..uploadLink = (file) {
      if (settings.localLinkHours == 0) return null;
      try {
        return user.uploadLink(file.id, size: File(file.path!).lengthSync());
      } on FileSystemException {
        return null;
      }
    };
  watch(() => (settings.shareName, settings.profilePicture), (_) => jam.introduce());
  user
    ..keepCopy = jam.keepCopy
    ..onCopyAdded = ((pl) => toastAnywhere(tr('Added to “{0}”', [pl.name])))
    ..onCopyFailed = (_) => toastAnywhere(tr('Couldn’t get that song'));
  // In someone's Jam, "Add to queue" and "Play next" are for that Jam.
  player.jamTakeover = (tracks, {bool next = false}) {
    if (jam.role != JamRole.guest) return false;
    unawaited(jam.addAllFromAnywhere(tracks, next: next));
    return true;
  };
  // Playing a song while in a Jam plays it in the Jam, not on this device.
  player.jamPlay = (tapped) {
    if (jam.role != JamRole.guest || jam.rendering) return false;
    // An earlier version of Arion can't take these. A station never ends, so
    // it isn't put at the end of a queue the guest can't change.
    if ((tapped.isRadio || tapped.isPodcast) && !jam.takesAll || tapped.isRadio && !jam.hostAllowsControl) return false;
    unawaited(jam.playFromAnywhere(tapped));
    return true;
  };
  player.jamSkip = ({required back}) {
    if (jam.role != JamRole.guest || !jam.listenHere || jam.rendering || !(back ? jam.canControl : jam.hostAllowsControl)) return false;
    back ? jam.previous() : jam.skip();
    return true;
  };
  player.aprilFirst = AprilFirst(prefs);
  player.inJam = () => jam.active;
  // Everyone hears a Jam wait for a song: the host has the next five ready.
  player.preloadCount = () => jam.role == JamRole.host ? max(5, settings.preloadSongs) : settings.preloadSongs;
  jam.addListener(player.jamChanged);
  player.followingJam = () => jam.rendering;
  player.carryOnWanted = () => settings.radioWhenDone && jam.role != JamRole.guest;
  player.findMoreMusic = (last) async {
    final songs = await buildSongRadio(last, [
      for (final s in onlineSources)
        if (settings.sourceEnabled(s.id)) s,
    ]);
    return [for (final t in songs.skip(1)) user.resolve(t)];
  };
  player.smartShuffleEnabled = settings.smartShuffle;
  watch(() => settings.smartShuffle, (v) => player.smartShuffleEnabled = v);
  player.smartShuffleEvery = settings.smartShuffleEvery;
  watch(() => settings.smartShuffleEvery, (v) => player.smartShuffleEvery = v);
  watch(() => (settings.preloadSongs, settings.wifiOnlyAhead, settings.wifiOnlyDownloads), (_) => player.preloadCountChanged());
  player.turnedDown = settings.turnedDown;
  player.onTurnedDown = settings.turnDown;
  player.similarTo = (seed) async {
    final songs = await buildSongRadio(seed, [
      for (final s in onlineSources)
        if (settings.sourceEnabled(s.id)) s,
    ]);
    return [for (final t in songs.skip(1)) user.resolve(t)];
  };
  player.podcasts = podcasts;
  final podcastSource = PodcastSource()..otherDirectories = settings.podcastsOtherDirectories;
  watch(() => settings.podcastsOtherDirectories, (v) => podcastSource.otherDirectories = v);
  lyrics.transcriptOf = (episode) async => Lyrics.transcript(await podcastSource.transcriptOf(episode));
  NewEpisodes(
    podcasts: podcasts,
    user: user,
    settings: settings,
    fetch: podcastSource.feed,
    playingId: () => player.current?.id,
  ).start(player);

  final deviceSync = DeviceSyncService(
    directory: support,
    user: user,
    library: library,
    podcasts: podcasts,
    settings: settings,
    logins: LoginSync(settings, archiveAccount),
    lyrics: lyrics,
    player: player,
    downloads: downloads,
    history: history,
    recordsHistory: () => settings.recordHistory,
    folders: () => [...settings.libraryFolders, settings.downloadFolder],
    incoming: () => p.join(settings.downloadFolder, 'Synced'),
  );
  deviceSync.onRetagged = player.refreshTrack;
  deviceSync.songAtLink = (link) => songAtLink(link, onlineSources, ytdlp);
  deviceSync.onArrived = (id, file) {
    player.replaceTrack(id, file);
    history.replaceTrack(id, file);
    unawaited(lyrics.moveChoice(id, file.id, alias: true));
  };
  // Where you paused goes to the sync server before the app falls asleep.
  var wasPlaying = false;
  void watchPlaying() {
    if (player.playing == wasPlaying) return;
    wasPlaying = player.playing;
    if (wasPlaying) return;
    deviceSync.server.soon(library: false);
    unawaited(deviceSync.server.sync());
  }

  player.addListener(watchPlaying);
  // Songs borrowed from a paired device last only until the next start.
  final borrowed = Directory(p.join(support.path, 'borrowed'));
  try {
    if (borrowed.existsSync()) borrowed.deleteSync(recursive: true);
  } on FileSystemException catch (e) {
    debugPrint('Could not clear borrowed songs: ${e.runtimeType}');
  }
  downloads.fromPaired = (song, staging, cancelled, flacOnly) =>
      deviceSync.borrow(song, staging, cancelled: cancelled, reachableOnly: true, flacOnly: flacOnly);
  player.borrowFromPaired = (song, cancelled) async {
    final file = await deviceSync.borrow(song, borrowed, cancelled: cancelled);
    return file == null
        ? null
        : Track(
            id: song.id,
            title: song.rawTitle,
            artist: song.rawArtist,
            album: song.album,
            origin: TrackOrigin.link,
            uri: file.path,
            duration: song.duration,
          );
  };
  unawaited(deviceSync.start().catchError((Object e) => debugPrint('Could not start sync: ${e.runtimeType}')));

  await windowReady;
  // Quitting from the tray or for an update waits for these saves first.
  AppShutdown.register(user.flush);
  AppShutdown.register(history.flush);
  AppShutdown.register(player.flushSession);
  AppShutdown.closeAudio = player.shutdown;
  AppShutdown.register(artistImages.flush);
  AppShutdown.register(coverBackfill.flush);
  AppShutdown.register(podcasts.flush);
  AppShutdown.register(genreLookup.flush);
  AppShutdown.register(yearLookup.flush);
  AppShutdown.register(artists.flush);
  AppShutdown.register(deviceSync.stop);
  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider<NetworkStatus?>.value(value: network),
        ChangeNotifierProvider.value(value: waveforms),
        ChangeNotifierProvider.value(value: archiveAccount),
        ChangeNotifierProvider.value(value: user),
        ChangeNotifierProvider.value(value: library),
        Provider<List<OnlineSource>>.value(value: onlineSources),
        ChangeNotifierProvider.value(value: khinsiderSongs),
        ChangeNotifierProvider.value(value: jam),
        ChangeNotifierProvider.value(value: deviceSync),
        ChangeNotifierProvider.value(value: podcasts),
        Provider.value(value: podcastSource),
        ChangeNotifierProvider.value(value: downloads),
        ChangeNotifierProvider.value(value: ytdlp),
        ChangeNotifierProvider.value(value: artistImages),
        ChangeNotifierProvider.value(value: artwork),
        Provider.value(value: coverBackfill),
        Provider.value(value: musicApp),
        ChangeNotifierProvider.value(value: history),
        ChangeNotifierProvider.value(value: recapSeason),
        ChangeNotifierProvider.value(value: autoBackup),
        ChangeNotifierProvider.value(value: updater),
        ChangeNotifierProvider.value(value: player),
        ChangeNotifierProvider.value(value: lyrics),
        Provider.value(value: radio),
        Provider(create: (_) => SearchRequests(), dispose: (_, r) => r.dispose()),
      ],
      child: const ArionApp(),
    ),
  );
  if (!settingsRead) {
    WidgetsBinding.instance.addPostFrameCallback((_) => toastAnywhere(tr('Your settings couldn’t be read, so some may be older or back to normal.')));
  }
  Future<void> restoreDownloads() async {
    try {
      await downloads.restore();
    } on FileSystemException catch (error) {
      debugPrint('Could not read the download journal: ${error.runtimeType}');
    }
    downloads.recoverMissing(
      user.missingOfflineDownloads(includeLiked: settings.downloadLiked),
      settings.downloadFolder,
    );
  }

  // Once: earlier versions saved songs without artist, album and so on.
  Future<void> tagOldDownloads() async {
    if (prefs.getBool('downloadsTagged') == true) return;
    await Future<void>.delayed(const Duration(seconds: 15));
    await downloads.tagExisting(user.downloadedTracksForDisplay.toList(), user.downloadedPath);
    await prefs.setBool('downloadsTagged', true);
  }

  // Once: coverless Mail.ru downloads get the picture Arion shows for them.
  Future<void> coverOldDownloads() async {
    if (prefs.getBool('standInCovers') == true || settings.offlineMode) return;
    await Future<void>.delayed(const Duration(seconds: 25));
    await downloads.tagExisting(user.downloadedTracksForDisplay.where(SongDetails.needsCover).toList(), user.downloadedPath);
    await prefs.setBool('standInCovers', true);
  }

  user.addListener(albumFolders.libraryChanged);
  player.addListener(() {
    if (albumFolders.pending) albumFolders.schedule();
  });

  WidgetsBinding.instance.addPostFrameCallback((_) {
    albumFolders.schedule();
    autoBackup.start();
    unawaited(tagOldDownloads().then((_) => coverOldDownloads()));
    coverBackfill.start();
    unawaited(artistImages.load());
    unawaited(restoreDownloads());
    unawaited(ytdlp.update());
    unawaited(registerWindowsUrlScheme(prefs));
    unawaited(artwork.backfill(user.downloadedTracksForDisplay));
    unawaited(saveLyricsOfDownloads());
    unawaited(
      library.scan([...settings.libraryFolders, settings.downloadFolder]),
    );
    unawaited(updater.readVersion());
    if (settings.autoUpdate && !Platform.isIOS) unawaited(updater.check());
    unawaited(startMediaSession(player));
    unawaited(DesktopWindow.startTray(player).then((_) async {
      await DesktopWindow.keepPlayingWhenClosed(settings.keepPlayingWhenClosed);
      watch(() => settings.keepPlayingWhenClosed, DesktopWindow.keepPlayingWhenClosed);
    }));
    if (settings.resumeSession) unawaited(player.restoreSession());
  });
}

class ArionApp extends StatefulWidget {
  const ArionApp({super.key});

  @override
  State<ArionApp> createState() => _ArionAppState();
}

class _ArionAppState extends State<ArionApp> {
  (Color, bool)? _themeKey;
  late ThemeData _light;
  late ThemeData _dark;
  late final AppLifecycleListener _lifecycle;
  bool _visible = true;
  final _covers = SheetHeroController();
  bool _slept = false;

  late final _coverBackfill = context.read<AutomaticCoverBackfill?>();

  void _artworkPointerActivity(PointerEvent event) {
    if (event is PointerDownEvent ||
        event is PointerMoveEvent ||
        event is PointerSignalEvent ||
        event is PointerPanZoomUpdateEvent) {
      _coverBackfill?.markInput();
    }
  }

  bool _artworkKeyActivity(KeyEvent event) {
    _coverBackfill?.markInput();
    return false;
  }

  @override
  void initState() {
    super.initState();
    if (_coverBackfill != null) {
      final state = WidgetsBinding.instance.lifecycleState;
      if (state != null) {
        _coverBackfill.setForeground(state == AppLifecycleState.resumed);
      }
      GestureBinding.instance.pointerRouter.addGlobalRoute(
        _artworkPointerActivity,
      );
      HardwareKeyboard.instance.addHandler(_artworkKeyActivity);
    }
    _lifecycle = AppLifecycleListener(
      // What was changed a moment ago is saved, then the audio engine quits:
      // left running, its thread calls into Dart while the app ends and macOS
      // reports a crash.
      onExitRequested: () async {
        final player = context.read<PlayerService>();
        await AppShutdown.flushAll();
        try {
          await player.shutdown();
        } catch (_) {
          // Quitting goes on even if the player can't be closed.
        }
        return ui.AppExitResponse.exit;
      },
      onStateChange: (state) {
        final visible =
            state == AppLifecycleState.resumed ||
            state == AppLifecycleState.inactive;
        _coverBackfill?.setForeground(state == AppLifecycleState.resumed);
        final jam = context.read<JamService?>();
        if (state == AppLifecycleState.paused) {
          _slept = true;
          unawaited(context.read<DeviceSyncService?>()?.server.sync(force: true));
          jam?.setForeground(false);
        }
        if (state == AppLifecycleState.resumed) {
          // iOS takes a sleeping app's open connections away.
          if (Platform.isIOS && _slept) {
            unawaited(context.read<DeviceSyncService?>()?.reopen());
            unawaited(jam?.reopen());
          }
          jam?.setForeground(true);
          _slept = false;
          _lookForNewFiles();
        }
        if (_visible != visible) setState(() => _visible = visible);
      },
    );
  }

  DateTime _lookedForFiles = DateTime.now();

  /// Songs you put into your folders while Arion was in the background.
  void _lookForNewFiles() {
    final now = DateTime.now();
    if (now.difference(_lookedForFiles) < const Duration(seconds: 30)) return;
    _lookedForFiles = now;
    unawaited(context.read<DeviceSyncService?>()?.syncNow());
    final settings = context.read<SettingsService>();
    unawaited(context.read<LibraryService>().scan([...settings.libraryFolders, settings.downloadFolder]));
  }

  @override
  void dispose() {
    _covers.dispose();
    if (_coverBackfill != null) {
      GestureBinding.instance.pointerRouter.removeGlobalRoute(
        _artworkPointerActivity,
      );
      HardwareKeyboard.instance.removeHandler(_artworkKeyActivity);
      _coverBackfill.dispose();
    }
    _lifecycle.dispose();
    super.dispose();
  }

  ThemeData _theme(Color seed, Brightness b, bool pureBlack) {
    // Fidelity keeps the picked accent itself as the main colour; the
    // default (tonal spot) turns every pick into a soft pastel.
    var scheme = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: b,
      dynamicSchemeVariant: DynamicSchemeVariant.fidelity,
    );
    // Material still lightens the main colour in dark mode (a pure red
    // becomes pink), so use the exact pick, like Spotify's green — unless it
    // would barely show against the background.
    final lum = seed.computeLuminance();
    final visible = b == Brightness.dark ? lum > 0.04 : lum < 0.6;
    if (visible) {
      scheme = scheme.copyWith(
        primary: seed,
        onPrimary: lum > 0.3 ? Colors.black : Colors.white,
      );
    }
    // Like Spotify, everything else is neutral grey: no accent tint in the
    // backgrounds, secondary text or tonal buttons.
    final dark = b == Brightness.dark;
    scheme = scheme.copyWith(
      surface: dark
          ? (pureBlack ? Colors.black : const Color(0xFF121212))
          : Colors.white,
      onSurface: dark ? Colors.white : const Color(0xFF121212),
      onSurfaceVariant: dark
          ? const Color(0xFFB3B3B3)
          : const Color(0xFF6A6A6A),
      surfaceContainerLowest: dark ? Colors.black : Colors.white,
      surfaceContainerLow: dark
          ? (pureBlack ? const Color(0xFF0A0A0A) : const Color(0xFF181818))
          : const Color(0xFFF7F7F7),
      surfaceContainer: dark
          ? (pureBlack ? const Color(0xFF0E0E0E) : const Color(0xFF181818))
          : const Color(0xFFF2F2F2),
      surfaceContainerHigh: dark
          ? const Color(0xFF242424)
          : const Color(0xFFEAEAEA),
      surfaceContainerHighest: dark
          ? const Color(0xFF2E2E2E)
          : const Color(0xFFDEDEDE),
      surfaceTint: Colors.transparent,
      outline: dark ? const Color(0xFF727272) : const Color(0xFF8F8F8F),
      outlineVariant: dark ? const Color(0xFF3E3E3E) : const Color(0xFFD6D6D6),
      secondary: dark ? const Color(0xFFB3B3B3) : const Color(0xFF6A6A6A),
      onSecondary: dark ? Colors.black : Colors.white,
      secondaryContainer: dark
          ? const Color(0xFF2E2E2E)
          : const Color(0xFFE4E4E4),
      onSecondaryContainer: dark ? Colors.white : const Color(0xFF121212),
      tertiary: dark ? const Color(0xFFB3B3B3) : const Color(0xFF6A6A6A),
      tertiaryContainer: dark
          ? const Color(0xFF2E2E2E)
          : const Color(0xFFE4E4E4),
      onTertiaryContainer: dark ? Colors.white : const Color(0xFF121212),
      inverseSurface: dark ? Colors.white : const Color(0xFF121212),
      onInverseSurface: dark ? Colors.black : Colors.white,
    );
    return ThemeData(
      colorScheme: scheme,
      useMaterial3: true,
      scaffoldBackgroundColor: scheme.surface,
      // Denser than Material's defaults, closer to Spotify's proportions.
      visualDensity: VisualDensity.compact,
      appBarTheme: AppBarTheme(
        backgroundColor: scheme.surface,
        scrolledUnderElevation: 0,
        toolbarHeight: 52,
        centerTitle: false,
        titleTextStyle: TextStyle(
          fontSize: 22,
          fontWeight: FontWeight.w700,
          color: scheme.onSurface,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: scheme.surfaceContainer,
        height: 60,
        // Spotify marks the current tab with a filled, brighter icon, no pill.
        indicatorColor: Colors.transparent,
        iconTheme: WidgetStateProperty.resolveWith(
          (s) => IconThemeData(
            size: 24,
            color: s.contains(WidgetState.selected)
                ? scheme.onSurface
                : scheme.onSurfaceVariant,
          ),
        ),
        labelTextStyle: WidgetStateProperty.resolveWith(
          (s) => TextStyle(
            fontSize: 11,
            fontWeight: s.contains(WidgetState.selected)
                ? FontWeight.w600
                : FontWeight.w400,
            color: s.contains(WidgetState.selected)
                ? scheme.onSurface
                : scheme.onSurfaceVariant,
          ),
        ),
      ),
      listTileTheme: ListTileThemeData(
        minVerticalPadding: 6,
        titleTextStyle: TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w500,
          color: scheme.onSurface,
        ),
        subtitleTextStyle: TextStyle(
          fontSize: 13,
          color: scheme.onSurfaceVariant,
        ),
      ),
      searchBarTheme: const SearchBarThemeData(
        constraints: BoxConstraints(minHeight: 44, maxHeight: 44),
        textStyle: WidgetStatePropertyAll(TextStyle(fontSize: 15)),
        hintStyle: WidgetStatePropertyAll(TextStyle(fontSize: 15)),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(10)),
          ),
        ),
      ),
      // Accent only where Spotify uses green: switches/checkboxes that are
      // on, the selected chip, the big Play button, the playing song.
      switchTheme: appSwitchTheme(scheme),
      chipTheme: ChipThemeData(
        labelStyle: WidgetStateTextStyle.resolveWith(
          (s) => TextStyle(
            fontSize: 13,
            color: s.contains(WidgetState.selected)
                ? scheme.onPrimary
                : scheme.onSurface,
          ),
        ),
        color: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected)
              ? scheme.primary
              : scheme.surfaceContainerHigh,
        ),
        side: BorderSide.none,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        shape: const StadiumBorder(),
        showCheckmark: false,
      ),
      // Progress / volume bars are white like Spotify's.
      sliderTheme: SliderThemeData(
        activeTrackColor: scheme.onSurface,
        inactiveTrackColor: scheme.onSurface.withValues(alpha: 0.25),
        thumbColor: scheme.onSurface,
        overlayColor: scheme.onSurface.withValues(alpha: 0.1),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: scheme.onSurface,
        linearTrackColor: scheme.surfaceContainerHighest,
      ),
      // Plain buttons are white/black pills; text buttons are bold grey.
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: scheme.onSurface,
          foregroundColor: scheme.surface,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: scheme.onSurface,
          textStyle: const TextStyle(fontWeight: FontWeight.w700),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        floatingLabelStyle: TextStyle(color: scheme.onSurface),
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: scheme.onSurface,
        selectionColor: scheme.onSurface.withValues(alpha: 0.25),
        selectionHandleColor: scheme.onSurface,
      ),
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: QuickPageTransitions(Duration(milliseconds: 250)),
          TargetPlatform.linux: QuickPageTransitions(Duration(milliseconds: 160)),
          TargetPlatform.macOS: QuickPageTransitions(Duration(milliseconds: 160)),
          TargetPlatform.windows: QuickPageTransitions(Duration(milliseconds: 160)),
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final (mode, accent, pureBlack, language) = context.select(
      (SettingsService s) => (s.themeMode, s.accent, s.pureBlack, s.language),
    );
    final key = (accent, pureBlack);
    if (_themeKey != key) {
      if (_themeKey?.$1 != accent) {
        _light = _theme(accent, Brightness.light, false);
      }
      _dark = _theme(accent, Brightness.dark, pureBlack);
      _themeKey = key;
    }
    final languageBefore = Lang.code;
    Lang.set(
      language,
      WidgetsBinding.instance.platformDispatcher.locale.languageCode,
    );
    if (Lang.code != languageBefore) {
      DesktopWindow.relabelTray();
      // Redraw every text in the new language, keeping open pages, search
      // results and scroll positions (a new HomePage would drop them all).
      WidgetsBinding.instance.addPostFrameCallback((_) {
        void redraw(Element e) {
          e.markNeedsBuild();
          e.visitChildren(redraw);
        }

        if (mounted) (context as Element).visitChildren(redraw);
      });
    }
    return MaterialApp(
      scaffoldMessengerKey: appMessenger,
      title: 'Arion',
      debugShowCheckedModeBanner: false,
      themeMode: mode,
      theme: _light,
      darkTheme: _dark,
      home: const HomePage(),
      // The small always-on-top window replaces the app while it's on (it has no
      // Navigator, so no tooltips there).
      builder: (context, child) => ValueListenableBuilder<bool>(
        valueListenable: DesktopWindow.mini,
        builder: (_, mini, _) => TickerMode(
          enabled: _visible,
          child: mini
              ? const MiniWindow()
              : HeroControllerScope(controller: _covers, child: PortraitPhones(child: child!)),
        ),
      ),
    );
  }
}

/// Flutter's fade-and-slide page change, but quicker. Its default (450 ms,
/// both ways) made opening a playlist and going back feel laggy; Spotify's
/// pages change in about a quarter of a second on phones and almost at once
/// on desktop.
class QuickPageTransitions extends FadeForwardsPageTransitionsBuilder {
  const QuickPageTransitions(this.duration);

  final Duration duration;

  @override
  Duration get transitionDuration => duration;
}
