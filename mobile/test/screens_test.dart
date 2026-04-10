import 'dart:io';

import 'package:chordi/models/library_song.dart';
import 'package:chordi/models/song_overrides.dart';
import 'package:chordi/screens/library_screen.dart';
import 'package:chordi/screens/upload_screen.dart';
import 'package:chordi/services/laptop_api_service.dart';
import 'package:chordi/services/local_library_service.dart';
import 'package:chordi/state/providers.dart';
import 'package:chordi/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeLocalLibraryService extends LocalLibraryService {
  _FakeLocalLibraryService(this.songs);

  final List<LibrarySong> songs;
  final Map<String, SongOverrides> savedOverrides = {};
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
  Future<void> deleteSong(String songDirPath) async {
    deletedPaths.add(songDirPath);
    songs.removeWhere((s) => s.directoryPath == songDirPath);
  }
}

class _FakeLaptopApiService extends LaptopApiService {
  _FakeLaptopApiService();

  @override
  Future<ServerHealth> checkHealth(String baseUrl) async =>
      ServerHealth.unreachable;

  @override
  Future<List<RemoteSongSummary>> listSongs(String baseUrl) async => const [];

  @override
  Future<List<DiscoveredServer>> discoverServers({
    Duration timeout = const Duration(seconds: 4),
  }) async =>
      const [];
}

Future<Widget> _buildTestApp({
  required Widget home,
  required _FakeLocalLibraryService libraryService,
  _FakeLaptopApiService? apiService,
}) async {
  SharedPreferences.setMockInitialValues({});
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
      expect(find.text('Analyze on Laptop'), findsOneWidget);

      final listScrollable = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.text('Connect to your laptop server to browse and download songs.'),
        200,
        scrollable: listScrollable,
      );
      expect(
        find.text('Connect to your laptop server to browse and download songs.'),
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
  });
}
