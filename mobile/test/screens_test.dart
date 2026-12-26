import 'dart:convert';
import 'dart:io';

import 'package:vamp/models/library_song.dart';
import 'package:vamp/models/song_overrides.dart';
import 'package:vamp/screens/library_screen.dart';
import 'package:vamp/screens/upload_screen.dart';
import 'package:vamp/services/laptop_api_service.dart';
import 'package:vamp/services/local_library_service.dart';
import 'package:vamp/state/providers.dart';
import 'package:vamp/theme/app_theme.dart';
import 'package:dio/dio.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeLocalLibraryService extends LocalLibraryService {
  _FakeLocalLibraryService(this.songs);

  final List<LibrarySong> songs;
  final Map<String, SongOverrides> savedOverrides = {};
  final Map<String, String> versions = {};
  final List<String> savedBundleSlugs = [];
  final List<String> deletedPaths = [];

  @override
  Future<Directory> resolveRootDirectory({String? customPath}) async {
    return Directory(customPath ?? '/tmp/ChordBook');
  }

  @override
  Future<List<LibrarySong>> scanSongs({String? customPath}) async {
    return List<LibrarySong>.from(songs);
  }

  @override
  Future<void> saveOverrides(
    String songDirPath,
    SongOverrides overrides,
  ) async {
    savedOverrides[songDirPath] = overrides;
  }

  @override
  Future<String> computeBundleVersion(LibrarySong song) async {
    return versions[song.slug] ?? '';
  }

  @override
  Future<LibrarySong> saveBundle({
    required String slug,
    required Map<String, dynamic> songJson,
    String? sourceAudioPath,
    List<int>? coverBytes,
    String? audioFilename,
    Future<void> Function(String targetPath)? downloadAudio,
    String? customRootPath,
  }) async {
    savedBundleSlugs.add(slug);
    final saved = LibrarySong(
      slug: slug,
      directoryPath: '/tmp/ChordBook/$slug',
      chartPath: '/tmp/ChordBook/$slug/song.json',
      title: (songJson['title'] ?? slug).toString(),
      modifiedAt: DateTime(2026, 2, 1),
    );
    songs.removeWhere((s) => s.slug == slug);
    songs.add(saved);
    versions[slug] = 'ver-saved-$slug';
    return saved;
  }

  @override
  Future<void> deleteSong(String songDirPath) async {
    deletedPaths.add(songDirPath);
    songs.removeWhere((s) => s.directoryPath == songDirPath);
  }
}

class _FakeLaptopApiService extends LaptopApiService {
  _FakeLaptopApiService({
    this.health = ServerHealth.unreachable,
    this.songs = const [],
    this.songJsonBySlug = const {},
    this.discovered = const [],
  });

  final ServerHealth health;
  final List<RemoteSongSummary> songs;
  final Map<String, Map<String, dynamic>> songJsonBySlug;
  final List<DiscoveredServer> discovered;

  @override
  Future<ServerHealth> checkHealth(String baseUrl) async => health;

  @override
  Future<List<RemoteSongSummary>> listSongs(String baseUrl) async => songs;

  @override
  Future<Map<String, dynamic>> fetchSongJson(
    String baseUrl,
    String slug,
  ) async {
    return songJsonBySlug[slug] ?? {'title': slug, 'key': 'C major'};
  }

  @override
  Future<List<int>?> fetchSongCover(String baseUrl, String slug) async => null;

  @override
  Future<void> downloadSongAudio(
    String baseUrl,
    String slug,
    String savePath, {
    void Function(int received, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {}

  @override
  Future<List<DiscoveredServer>> discoverServers({
    Duration timeout = const Duration(seconds: 4),
    int port = LaptopApiService.defaultServerPort,
    bool scanSubnet = true,
    bool includeMdns = true,
  }) async =>
      discovered;
}

Future<Widget> _buildTestApp({
  required Widget home,
  required _FakeLocalLibraryService libraryService,
  _FakeLaptopApiService? apiService,
  Map<String, Object> prefsValues = const {},
}) async {
  SharedPreferences.setMockInitialValues(prefsValues);
  final prefs = await SharedPreferences.getInstance();

  return ProviderScope(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      localLibraryServiceProvider.overrideWithValue(libraryService),
      laptopApiServiceProvider.overrideWithValue(
        apiService ?? _FakeLaptopApiService(),
      ),
    ],
    child: MaterialApp(
      theme: AppTheme.dark(),
      home: home,
    ),
  );
}

LibrarySong _makeSong({
  required String slug,
  required String title,
  String? artist,
  String keyLabel = 'C maj',
  double? bpm = 120,
  int suggestedCapo = 0,
  String? audioPath = '/tmp/audio.m4a',
  bool favorite = false,
  DateTime? modifiedAt,
}) {
  return LibrarySong(
    slug: slug,
    directoryPath: '/tmp/ChordBook/$slug',
    chartPath: '/tmp/ChordBook/$slug/song.json',
    audioPath: audioPath,
    title: title,
    artist: artist,
    keyLabel: keyLabel,
    bpm: bpm,
    suggestedCapo: suggestedCapo,
    overrides: SongOverrides(favorite: favorite),
    modifiedAt: modifiedAt ?? DateTime(2026, 1, 1),
  );
}

void main() {
  group('LibraryScreen', () {
    testWidgets('shows honest empty state and triggers upload callback',
        (tester) async {
      var uploadTapped = false;
      final fakeLibrary = _FakeLocalLibraryService([]);

      final app = await _buildTestApp(
        libraryService: fakeLibrary,
        home: LibraryScreen(
          favoritesOnly: false,
          onOpenSong: (_) {},
          onGoToUpload: () => uploadTapped = true,
        ),
      );

      await tester.pumpWidget(app);
      await tester.pumpAndSettle();

      expect(find.text('No songs in ChordBook yet'), findsOneWidget);
      expect(find.text('Pick folder'), findsOneWidget);
      expect(find.text('Upload or sync'), findsOneWidget);

      await tester.tap(find.text('Upload or sync'));
      await tester.pump();
      expect(uploadTapped, isTrue);
    });

    testWidgets('shows favorites empty state when no tracks are starred',
        (tester) async {
      final fakeLibrary = _FakeLocalLibraryService([
        _makeSong(slug: 'a', title: 'Track A', favorite: false),
      ]);

      final app = await _buildTestApp(
        libraryService: fakeLibrary,
        home: LibraryScreen(
          favoritesOnly: true,
          onOpenSong: (_) {},
          onGoToUpload: () {},
        ),
      );

      await tester.pumpWidget(app);
      await tester.pumpAndSettle();

      expect(find.text('No favorite songs yet'), findsOneWidget);
      expect(
        find.text('Tap the heart on any track to pin it here.'),
        findsOneWidget,
      );
    });

    testWidgets('supports search, sort, and favorite toggle on populated list',
        (tester) async {
      final songs = [
        _makeSong(
          slug: 'yellow',
          title: 'Yellow',
          artist: 'Coldplay',
          keyLabel: 'B maj',
          bpm: 87,
          suggestedCapo: 4,
          modifiedAt: DateTime(2026, 1, 2),
        ),
        _makeSong(
          slug: 'alpha',
          title: 'Alpha Tune',
          artist: 'Indie Band',
          keyLabel: 'G maj',
          bpm: 132,
          audioPath: null,
          modifiedAt: DateTime(2026, 1, 1),
        ),
      ];
      final fakeLibrary = _FakeLocalLibraryService(songs);

      final app = await _buildTestApp(
        libraryService: fakeLibrary,
        home: LibraryScreen(
          favoritesOnly: false,
          onOpenSong: (_) {},
          onGoToUpload: () {},
        ),
      );

      await tester.pumpWidget(app);
      await tester.pumpAndSettle();

      expect(find.text('Yellow'), findsOneWidget);
      expect(find.text('Alpha Tune'), findsOneWidget);
      expect(find.text('Capo 4 · 87 BPM · B maj'), findsOneWidget);
      expect(find.text('No audio'), findsOneWidget);

      // Sort by A-Z puts Alpha Tune above Yellow.
      await tester.tap(find.text('Recent'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('A-Z'));
      await tester.pumpAndSettle();

      final alphaDy = tester.getTopLeft(find.text('Alpha Tune')).dy;
      final yellowDy = tester.getTopLeft(find.text('Yellow')).dy;
      expect(alphaDy, lessThan(yellowDy));

      // Search filters to matching song and shows clear button on mismatch.
      await tester.enterText(find.byType(TextField), 'coldplay');
      await tester.pumpAndSettle();
      expect(find.text('Yellow'), findsOneWidget);
      expect(find.text('Alpha Tune'), findsNothing);

      await tester.enterText(find.byType(TextField), 'zzzzzz');
      await tester.pumpAndSettle();
      expect(find.text("No songs match 'zzzzzz'"), findsOneWidget);

      await tester.tap(find.text('Clear search'));
      await tester.pumpAndSettle();
      expect(find.text('Yellow'), findsOneWidget);
      expect(find.text('Alpha Tune'), findsOneWidget);

      // Toggle favorite on first item (Alpha Tune after A-Z sort).
      await tester.tap(find.byTooltip('Add to favorites').first);
      await tester.pumpAndSettle();
      expect(
        fakeLibrary.savedOverrides['/tmp/ChordBook/alpha']?.favorite,
        isTrue,
      );
    });

    testWidgets('right-clicking a song row opens song actions on desktop',
        (tester) async {
      final songs = [
        _makeSong(slug: 'yellow', title: 'Yellow', artist: 'Coldplay'),
      ];
      final fakeLibrary = _FakeLocalLibraryService(songs);

      final app = await _buildTestApp(
        libraryService: fakeLibrary,
        home: LibraryScreen(
          favoritesOnly: false,
          onOpenSong: (_) {},
          onGoToUpload: () {},
        ),
      );

      await tester.pumpWidget(app);
      await tester.pumpAndSettle();

      await tester.tap(
        find.text('Yellow'),
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();

      expect(find.text('Open song'), findsOneWidget);
      expect(find.text('Toggle favorite'), findsOneWidget);
      expect(find.text('Delete from device'), findsOneWidget);
    });
  });

  group('UploadScreen', () {
    testWidgets('shows offline connection state and toggles Audio File / URL',
        (tester) async {
      final fakeLibrary = _FakeLocalLibraryService([]);
      final app = await _buildTestApp(
        libraryService: fakeLibrary,
        apiService: _FakeLaptopApiService(),
        home: UploadScreen(onOpenSong: (_) {}),
      );

      await tester.pumpWidget(app);
      await tester.pumpAndSettle();

      expect(find.text('Upload & Sync'), findsOneWidget);
      expect(find.text('Not configured'), findsOneWidget);
      expect(find.text('Choose audio'), findsOneWidget);
      expect(find.text('Analyze on Server'), findsOneWidget);

      final listScrollable = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.text('Connect to your server to browse and download songs.'),
        200,
        scrollable: listScrollable,
      );
      expect(
        find.text('Connect to your server to browse and download songs.'),
        findsOneWidget,
      );

      // Scroll back to top before toggling the segmented control.
      await tester.scrollUntilVisible(
        find.text('URL (YouTube / Spotify)'),
        -200,
        scrollable: listScrollable,
      );
      await tester.tap(find.text('URL (YouTube / Spotify)'));
      await tester.pumpAndSettle();

      expect(find.text('Track URL'), findsOneWidget);
      expect(find.text('Analyze URL'), findsOneWidget);
      expect(find.text('Choose audio'), findsNothing);

      // Toggle back to Audio File tab.
      await tester.tap(find.text('Audio File'));
      await tester.pumpAndSettle();
      expect(find.text('Choose audio'), findsOneWidget);
    });

    testWidgets('auto-discovers and connects to a server when no URL is set',
        (tester) async {
      final fakeLibrary = _FakeLocalLibraryService([]);
      final fakeApi = _FakeLaptopApiService(
        health: const ServerHealth(
          reachable: true,
          status: 'ok',
          songsCount: 2,
        ),
        discovered: const [
          DiscoveredServer(
            name: 'Local server',
            host: '127.0.0.1',
            port: 8765,
          ),
        ],
      );
      final app = await _buildTestApp(
        libraryService: fakeLibrary,
        apiService: fakeApi,
        home: UploadScreen(onOpenSong: (_) {}),
      );

      await tester.pumpWidget(app);
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();

      expect(find.text('Online'), findsOneWidget);
      expect(find.text('http://127.0.0.1:8765'), findsOneWidget);
      expect(find.text('Local server · 127.0.0.1:8765'), findsOneWidget);
    });

    testWidgets(
        'Download all skips up-to-date songs, updates outdated and downloads new',
        (tester) async {
      final localOk = _makeSong(slug: 'up-to-date', title: 'Up To Date');
      final localOld = _makeSong(slug: 'old-track', title: 'Old Track');
      final fakeLibrary = _FakeLocalLibraryService([localOk, localOld]);
      fakeLibrary.versions.addAll({
        'up-to-date': 'v1',
        'old-track': 'v-old',
      });

      final remoteSongs = [
        const RemoteSongSummary(
          slug: 'up-to-date',
          title: 'Up To Date',
          version: 'v1',
        ),
        const RemoteSongSummary(
          slug: 'old-track',
          title: 'Old Track',
          version: 'v2',
        ),
        const RemoteSongSummary(
          slug: 'brand-new',
          title: 'Brand New',
          version: 'v1',
        ),
      ];
      final fakeApi = _FakeLaptopApiService(
        health: const ServerHealth(
          reachable: true,
          status: 'ok',
          songsCount: 3,
        ),
        songs: remoteSongs,
        songJsonBySlug: const {
          'old-track': {'title': 'Old Track Updated'},
          'brand-new': {'title': 'Brand New'},
        },
      );

      final app = await _buildTestApp(
        libraryService: fakeLibrary,
        apiService: fakeApi,
        prefsValues: {
          appSettingsPrefsKey: jsonEncode({
            'laptop_base_url': 'http://127.0.0.1:8765',
          }),
        },
        home: UploadScreen(onOpenSong: (_) {}),
      );

      await tester.pumpWidget(app);
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();

      final listScrollable = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.text('Download all'),
        250,
        scrollable: listScrollable,
      );
      await tester.pumpAndSettle();

      expect(find.text('Download all'), findsOneWidget);
      expect(find.text('1 new · 1 update'), findsOneWidget);
      expect(find.text('On device'), findsOneWidget);
      expect(find.text('Update'), findsOneWidget);

      await tester.tap(find.text('Download all'));
      await tester.pumpAndSettle();

      expect(
        fakeLibrary.savedBundleSlugs,
        containsAll(<String>['old-track', 'brand-new']),
      );
      expect(fakeLibrary.savedBundleSlugs, isNot(contains('up-to-date')));
      expect(find.text('Synced: 1 new, 1 updated'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
