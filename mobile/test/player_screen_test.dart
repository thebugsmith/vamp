import 'dart:convert';
import 'dart:io';

import 'package:vamp/models/app_settings.dart';
import 'package:vamp/models/library_song.dart';
import 'package:vamp/music/chord_voicings.dart';
import 'package:vamp/screens/player_screen.dart';
import 'package:vamp/services/audio_controller.dart';
import 'package:vamp/state/providers.dart';
import 'package:vamp/theme/app_theme.dart';
import 'package:vamp/widgets/chord_timeline_rail.dart';
import 'package:vamp/widgets/fretboard_painter.dart';
import 'package:vamp/widgets/telemetry_sheets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _FakeAudioController implements VampAudioController {
  @override
  final ValueNotifier<double> positionSeconds = ValueNotifier<double>(0.0);

  @override
  final ValueNotifier<double> durationSeconds = ValueNotifier<double>(0.0);

  @override
  final ValueNotifier<bool> isPlaying = ValueNotifier<bool>(false);

  @override
  final ValueNotifier<double> speed = ValueNotifier<double>(1.0);

  @override
  final ValueNotifier<int> latencyMs = ValueNotifier<int>(0);

  @override
  final ValueNotifier<double?> loopStart = ValueNotifier<double?>(null);

  @override
  final ValueNotifier<double?> loopEnd = ValueNotifier<double?>(null);

  @override
  final ValueNotifier<String?> errorMessage = ValueNotifier<String?>(null);

  @override
  final ValueNotifier<double> effectivePositionSecondsNotifier =
      ValueNotifier<double>(0.0);

  ChordVoicing? lastPreviewedVoicing;
  double? lastSeekSeconds;
  final List<double> skipDeltas = <double>[];

  @override
  double get effectivePositionSeconds =>
      (positionSeconds.value + latencyMs.value / 1000.0).clamp(0.0, 9999.0);

  @override
  Future<void> loadFile(
    String audioPath, {
    double? initialSpeed,
    int? initialLatencyMs,
  }) async {
    if (initialSpeed != null) speed.value = initialSpeed;
    if (initialLatencyMs != null) latencyMs.value = initialLatencyMs;
  }

  @override
  Future<void> play() async => isPlaying.value = true;

  @override
  Future<void> pause() async => isPlaying.value = false;

  @override
  Future<void> togglePlayPause() async => isPlaying.value = !isPlaying.value;

  @override
  Future<void> seekTo(
    double seconds, {
    bool withPreRoll = false,
    double? bpm,
  }) async {
    var target = seconds;
    if (withPreRoll) {
      final safeBpm = (bpm != null && bpm > 0) ? bpm : 100.0;
      target -= 4.0 * 60.0 / safeBpm;
    }
    if (target < 0) target = 0;
    lastSeekSeconds = target;
    positionSeconds.value = target;
    effectivePositionSecondsNotifier.value = effectivePositionSeconds;
  }

  @override
  Future<void> skipBy(double deltaSeconds) {
    skipDeltas.add(deltaSeconds);
    return seekTo(positionSeconds.value + deltaSeconds);
  }

  @override
  Future<void> setSpeed(double newSpeed) async {
    speed.value = newSpeed.clamp(0.5, 1.5);
  }

  @override
  void setLatencyMs(int ms) {
    latencyMs.value = ms.clamp(-500, 500);
    effectivePositionSecondsNotifier.value = effectivePositionSeconds;
  }

  @override
  void setLoopRange(double? start, double? end) {
    if (start != null && end != null && end > start) {
      loopStart.value = start;
      loopEnd.value = end;
    } else {
      clearLoop();
    }
  }

  @override
  void clearLoop() {
    loopStart.value = null;
    loopEnd.value = null;
  }

  @override
  Future<void> playChordVoicing(
    ChordVoicing voicing, {
    InstrumentType instrument = InstrumentType.guitar,
  }) async {
    lastPreviewedVoicing = voicing;
  }

  @override
  Future<void> dispose() async {
    positionSeconds.dispose();
    durationSeconds.dispose();
    isPlaying.dispose();
    speed.dispose();
    latencyMs.dispose();
    loopStart.dispose();
    loopEnd.dispose();
    errorMessage.dispose();
    effectivePositionSecondsNotifier.dispose();
  }
}

void main() {
  late Directory tempRoot;
  late Directory songDir;
  late File chartFile;
  late LibrarySong sampleSong;

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('vamp_player_test_');
    songDir = Directory(p.join(tempRoot.path, 'Test Artist - Test Song'));
    await songDir.create(recursive: true);

    final chartMap = <String, dynamic>{
      'title': 'Test Song',
      'artist': 'Test Artist',
      'bpm': 120.0,
      'key': 'G major',
      'key_confidence': 0.92,
      'capo': 0,
      'key_sections': [
        {'start': 0.0, 'end': 8.0, 'key': 'G major', 'use_flats': false},
        {'start': 8.0, 'end': 16.0, 'key': 'A major', 'use_flats': false},
      ],
      'beats': List<double>.generate(33, (i) => i * 0.5),
      'downbeats': [0.0, 2.0, 4.0, 6.0, 8.0, 10.0, 12.0, 14.0, 16.0],
      'chords': [
        {'id': 0, 'start': 0.0, 'end': 4.0, 'chord': 'G:maj', 'display': 'G'},
        {'id': 1, 'start': 4.0, 'end': 8.0, 'chord': 'E:min', 'display': 'Em'},
        {'id': 2, 'start': 8.0, 'end': 12.0, 'chord': 'A:maj', 'display': 'A'},
        {'id': 3, 'start': 12.0, 'end': 16.0, 'chord': 'D:maj', 'display': 'D'},
      ],
      'lines': [
        {
          'type': 'instrumental',
          'section': 'Intro',
          'start': 0.0,
          'end': 4.0,
          'chords': [
            {
              'chord_id': 0,
              'start': 0.0,
              'end': 4.0,
              'chord': 'G:maj',
              'display': 'G',
            },
          ],
        },
        {
          'type': 'lyric',
          'section': 'Verse',
          'start': 4.0,
          'end': 8.0,
          'text': 'Walk down the quiet road',
          'words': [
            {'word': 'Walk', 'start': 4.0, 'end': 5.0, 'chord_ids': [1]},
            {'word': 'down', 'start': 5.0, 'end': 6.0},
            {'word': 'the', 'start': 6.0, 'end': 6.5},
            {'word': 'quiet', 'start': 6.5, 'end': 7.2},
            {'word': 'road', 'start': 7.2, 'end': 8.0},
          ],
        },
        {
          'type': 'lyric',
          'section': 'Chorus',
          'start': 8.0,
          'end': 16.0,
          'text': 'Bright lights rise above',
          'words': [
            {'word': 'Bright', 'start': 8.0, 'end': 10.0, 'chord_ids': [2]},
            {'word': 'lights', 'start': 10.0, 'end': 12.0},
            {'word': 'rise', 'start': 12.0, 'end': 14.0, 'chord_ids': [3]},
            {'word': 'above', 'start': 14.0, 'end': 16.0},
          ],
        },
      ],
    };

    chartFile = File(p.join(songDir.path, 'song.json'));
    await chartFile.writeAsString(jsonEncode(chartMap));

    sampleSong = LibrarySong(
      slug: 'Test Artist - Test Song',
      directoryPath: songDir.path,
      chartPath: chartFile.path,
      title: 'Test Song',
      artist: 'Test Artist',
      keyLabel: 'G major',
      bpm: 120.0,
      suggestedCapo: 0,
      durationHint: 16.0,
      modifiedAt: DateTime.utc(2026, 1, 1),
    );
  });

  tearDown(() async {
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  });

  Future<SharedPreferences> createPrefs({bool isDarkMode = true}) async {
    SharedPreferences.setMockInitialValues({
      appSettingsPrefsKey: jsonEncode({
        'is_dark_mode': isDarkMode,
        'custom_folder_path': tempRoot.path,
      }),
    });
    return SharedPreferences.getInstance();
  }

  testWidgets('PlayerScreen renders telemetry strip, dock, lyrics and toggles modes',
      (tester) async {
    final prefs = await createPrefs(isDarkMode: true);
    final fakeAudio = _FakeAudioController();
    addTearDown(fakeAudio.dispose);

    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: PlayerScreen(
            song: sampleSong,
            audioController: fakeAudio,
          ),
        ),
      ),
    );

    for (var i = 0; i < 20 && find.text('Key: G').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump();
    }
    await tester.pumpAndSettle();

    // Top bar subtitle and no-audio notice.
    expect(find.text('Test Song'), findsOneWidget);
    expect(find.text('Test Artist · 120 BPM · 4/4'), findsOneWidget);
    expect(find.text('No audio file - chart view only'), findsOneWidget);

    // Header pill row replaces old telemetry strip.
    expect(find.text('Key: G'), findsOneWidget);
    expect(find.text('Capo: 0'), findsOneWidget);
    expect(find.text('Strum'), findsOneWidget);
    expect(find.text('KEY G'), findsNothing);
    expect(find.text('CAPO 0'), findsNothing);
    expect(find.text('120 BPM'), findsNothing);
    expect(find.text('4/4'), findsNothing);
    expect(find.text('STRUM'), findsNothing);

    // Progress row: scrubber does not span edge-to-edge and sits between timers.
    final scrubber = find.byKey(const ValueKey('progress_scrubber'));
    final posLabel = find.byKey(const ValueKey('position_label'));
    final durLabel = find.byKey(const ValueKey('duration_label'));
    expect(scrubber, findsOneWidget);
    expect(posLabel, findsOneWidget);
    expect(durLabel, findsOneWidget);
    final scrubberRect = tester.getRect(scrubber);
    expect(scrubberRect.width, lessThan(390.0));
    expect(tester.getRect(posLabel).right, lessThanOrEqualTo(scrubberRect.left));
    expect(tester.getRect(durLabel).left, greaterThanOrEqualTo(scrubberRect.right));

    // Transport layout: speed left, centered [back, play, forward], A-B right.
    final backBtn = find.byKey(const ValueKey('transport_seek_back'));
    final fwdBtn = find.byKey(const ValueKey('transport_seek_forward'));
    final playBtn = find.byKey(const ValueKey('transport_play_button'));
    final speedBtn = find.byKey(const ValueKey('transport_speed_button'));
    final loopBtn = find.byKey(const ValueKey('transport_loop_button'));
    final centerControls = find.byKey(
      const ValueKey('transport_controls_center'),
    );
    expect(find.byTooltip('Back 5 seconds'), findsOneWidget);
    expect(find.byTooltip('Forward 5 seconds'), findsOneWidget);
    expect(find.byIcon(Icons.replay_5_rounded), findsOneWidget);
    expect(find.byIcon(Icons.forward_5_rounded), findsOneWidget);
    expect(playBtn, findsOneWidget);
    expect(find.text('1.00x'), findsOneWidget);
    expect(find.text('A-B'), findsOneWidget);
    expect(tester.widget<IconButton>(backBtn).onPressed, isNull);
    expect(tester.widget<IconButton>(fwdBtn).onPressed, isNull);

    final centerRect = tester.getRect(centerControls);
    expect(centerRect.center.dx, closeTo(390 / 2, 1.0));
    expect(tester.getRect(speedBtn).right, lessThanOrEqualTo(centerRect.left));
    expect(tester.getRect(loopBtn).left, greaterThanOrEqualTo(centerRect.right));

    // Default split dock renders both FretboardDiagram and ChordTimelineRail.
    expect(find.byType(FretboardDiagram), findsOneWidget);
    expect(find.byType(ChordTimelineRail), findsOneWidget);

    // Lyrics, section headers, instrumental tag, and key change banner.
    expect(find.text('INTRO'), findsOneWidget);
    expect(find.text('INST'), findsOneWidget);
    expect(find.text('VERSE'), findsOneWidget);
    expect(find.text('Walk'), findsOneWidget);
    expect(find.text('CHORUS'), findsOneWidget);
    expect(find.text('KEY CHANGE: A major'), findsOneWidget);

    // Toggle inline strumming bar.
    await tester.ensureVisible(find.text('Strum'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Strum'));
    await tester.pumpAndSettle();
    expect(find.byType(StrummingOverlayBar), findsOneWidget);

    // Advance playback position and confirm active state updates cleanly.
    fakeAudio.positionSeconds.value = 4.2;
    fakeAudio.effectivePositionSecondsNotifier.value = 4.2;
    await tester.pump();

    // Toggle view mode: Split -> All Chords.
    await tester.tap(find.byKey(const ValueKey('chord_view_mode_toggle')));
    await tester.pumpAndSettle();
    expect(find.text('ALL CHORDS (4)'), findsOneWidget);
    expect(find.byType(FretboardDiagram), findsNWidgets(4));

    // Toggle view mode: All Chords -> Fullscreen.
    await tester.tap(find.byKey(const ValueKey('chord_view_mode_toggle')));
    await tester.pumpAndSettle();
    expect(find.text('CHORD FOCUS'), findsOneWidget);
    expect(find.text('Play'), findsOneWidget);
    expect(find.text('NEXT A'), findsOneWidget);
    expect(find.byType(ChordTimelineRail), findsOneWidget);

    // Preview button calls audio controller.
    await tester.tap(find.text('Play'));
    await tester.pump();
    expect(fakeAudio.lastPreviewedVoicing, isNotNull);

    // Toggle view mode: Fullscreen -> Split.
    await tester.tap(find.byKey(const ValueKey('chord_view_mode_toggle')));
    await tester.pumpAndSettle();
    expect(find.byType(FretboardDiagram), findsOneWidget);
    expect(find.byType(ChordTimelineRail), findsOneWidget);

    // Long-press a lyric line to start A-B loop, then clear it.
    await tester.longPress(find.text('Walk'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Loop A:'), findsOneWidget);
    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Loop A:'), findsNothing);

    expect(tester.takeException(), isNull);
  });

  testWidgets('PlayerScreen renders cleanly at narrow 320px width in light mode',
      (tester) async {
    final prefs = await createPrefs(isDarkMode: false);
    final fakeAudio = _FakeAudioController();
    addTearDown(fakeAudio.dispose);

    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: PlayerScreen(
            song: sampleSong,
            audioController: fakeAudio,
          ),
        ),
      ),
    );

    for (var i = 0; i < 20 && find.text('Key: G').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump();
    }
    await tester.pumpAndSettle();

    expect(find.text('Test Artist · 120 BPM · 4/4'), findsOneWidget);
    expect(find.text('Key: G'), findsOneWidget);
    expect(find.text('Capo: 0'), findsOneWidget);
    expect(find.text('Strum'), findsOneWidget);
    expect(find.byType(FretboardDiagram), findsOneWidget);
    expect(find.byType(ChordTimelineRail), findsOneWidget);

    final scrubberRect = tester.getRect(find.byKey(const ValueKey('progress_scrubber')));
    expect(scrubberRect.width, lessThan(320.0));
    expect(
      tester.getRect(find.byKey(const ValueKey('position_label'))).right,
      lessThanOrEqualTo(scrubberRect.left),
    );
    expect(
      tester.getRect(find.byKey(const ValueKey('duration_label'))).left,
      greaterThanOrEqualTo(scrubberRect.right),
    );

    final centerRect = tester.getRect(find.byKey(const ValueKey('transport_controls_center')));
    expect(centerRect.center.dx, closeTo(320 / 2, 1.0));
    expect(
      tester.getRect(find.byKey(const ValueKey('transport_speed_button'))).right,
      lessThanOrEqualTo(centerRect.left),
    );
    expect(
      tester.getRect(find.byKey(const ValueKey('transport_loop_button'))).left,
      greaterThanOrEqualTo(centerRect.right),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('5-second seek buttons call skipBy on audio song',
      (tester) async {
    final prefs = await createPrefs(isDarkMode: true);
    final fakeAudio = _FakeAudioController();
    fakeAudio.durationSeconds.value = 60.0;
    fakeAudio.positionSeconds.value = 10.0;
    fakeAudio.effectivePositionSecondsNotifier.value = 10.0;
    addTearDown(fakeAudio.dispose);

    final audioSong = sampleSong.copyWith(
      audioPath: p.join(songDir.path, 'audio.mp3'),
    );

    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: PlayerScreen(
            song: audioSong,
            audioController: fakeAudio,
          ),
        ),
      ),
    );

    for (var i = 0; i < 20 && find.text('Key: G').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump();
    }
    await tester.pumpAndSettle();

    final backBtn = find.byKey(const ValueKey('transport_seek_back'));
    final fwdBtn = find.byKey(const ValueKey('transport_seek_forward'));
    expect(tester.widget<IconButton>(backBtn).onPressed, isNotNull);
    expect(tester.widget<IconButton>(fwdBtn).onPressed, isNotNull);

    await tester.tap(fwdBtn);
    await tester.pump();
    expect(fakeAudio.skipDeltas, [5.0]);
    expect(fakeAudio.positionSeconds.value, 15.0);

    await tester.tap(backBtn);
    await tester.pump();
    expect(fakeAudio.skipDeltas, [5.0, -5.0]);
    expect(fakeAudio.positionSeconds.value, 10.0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Space key toggles play and pause on desktop', (tester) async {
    final prefs = await createPrefs(isDarkMode: true);
    final fakeAudio = _FakeAudioController();
    addTearDown(fakeAudio.dispose);

    final audioSong = sampleSong.copyWith(
      audioPath: p.join(songDir.path, 'audio.mp3'),
    );

    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: PlayerScreen(
            song: audioSong,
            audioController: fakeAudio,
          ),
        ),
      ),
    );

    for (var i = 0; i < 20 && find.text('Key: G').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump();
    }
    await tester.pumpAndSettle();

    expect(fakeAudio.isPlaying.value, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(fakeAudio.isPlaying.value, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(fakeAudio.isPlaying.value, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Mid-word chord changes render above their character position',
      (tester) async {
    final prefs = await createPrefs(isDarkMode: true);
    final fakeAudio = _FakeAudioController();
    addTearDown(fakeAudio.dispose);

    final midChart = File(p.join(songDir.path, 'song_midword.json'));
    midChart.writeAsStringSync(
      jsonEncode({
        'title': 'Midword Test',
        'bpm': 100.0,
        'key': 'C major',
        'capo': 0,
        'beats': [27.0, 28.0, 29.0],
        'downbeats': [27.0, 29.0],
        'chords': [
          {
            'id': 0,
            'start': 27.38,
            'end': 28.4,
            'chord': 'C:maj',
            'display': 'C',
          },
          {
            'id': 1,
            'start': 28.4,
            'end': 29.42,
            'chord': 'G:maj',
            'display': 'G',
          },
        ],
        'lines': [
          {
            'type': 'lyric',
            'start': 27.381,
            'end': 29.101,
            'text': 'Qaabil-e-taareef',
            'words': [
              {
                'word': 'Qaabil-e-taareef',
                'start': 27.381,
                'end': 29.101,
                'chord_ids': [0, 1],
                'chord_id': 1,
              },
            ],
          },
        ],
      }),
    );
    final midSong = sampleSong.copyWith(
      chartPath: midChart.path,
      title: 'Midword Test',
    );

    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: PlayerScreen(
            song: midSong,
            audioController: fakeAudio,
          ),
        ),
      ),
    );

    for (var i = 0; i < 20 && find.text('Qaabil-e-taareef').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Qaabil-e-taareef'), findsOneWidget);

    Finder lyricChordBadge(String label) => find.byWidgetPredicate(
          (widget) =>
              widget is Text &&
              widget.data == label &&
              (widget.style?.fontSize ?? 99) <= 12.5,
        );
    expect(lyricChordBadge('C'), findsOneWidget);
    expect(lyricChordBadge('G'), findsOneWidget);

    final wordTopLeft = tester.getTopLeft(find.text('Qaabil-e-taareef'));
    final wordWidth = tester.getSize(find.text('Qaabil-e-taareef')).width;
    final cTopLeft = tester.getTopLeft(lyricChordBadge('C'));
    final gTopLeft = tester.getTopLeft(lyricChordBadge('G'));

    // First chord (C) sits above the start of the word.
    expect(cTopLeft.dx - wordTopLeft.dx, lessThan(8.0));
    // Second chord (G) moves to the mid-word character position (~9/16 into it).
    final gOffset = gTopLeft.dx - wordTopLeft.dx;
    expect(gOffset, greaterThan(wordWidth * 0.45));
    expect(gOffset, lessThan(wordWidth * 0.75));
    expect(gTopLeft.dx, greaterThan(cTopLeft.dx + 25.0));
    // Chord badges render above the lyric line.
    expect(gTopLeft.dy, lessThan(wordTopLeft.dy));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Mid-word single chord and overlapping chords position by time',
      (tester) async {
    final prefs = await createPrefs(isDarkMode: true);
    final fakeAudio = _FakeAudioController();
    addTearDown(fakeAudio.dispose);

    final chart = File(p.join(songDir.path, 'song_midword_extra.json'));
    chart.writeAsStringSync(
      jsonEncode({
        'title': 'Midword Extra',
        'bpm': 100.0,
        'key': 'C major',
        'capo': 0,
        'beats': [10.0, 20.0, 30.0],
        'downbeats': [10.0],
        'chords': [
          {'id': 0, 'start': 11.0, 'end': 12.0, 'chord': 'C:maj', 'display': 'C'},
          {'id': 1, 'start': 20.35, 'end': 21.0, 'chord': 'F:maj', 'display': 'F'},
          {'id': 2, 'start': 21.0, 'end': 25.0, 'chord': 'G:maj', 'display': 'G'},
          {'id': 3, 'start': 35.0, 'end': 36.0, 'chord': 'A7', 'display': 'A7'},
        ],
        'lines': [
          {
            'type': 'lyric',
            'start': 10.0,
            'end': 12.0,
            'text': 'hello',
            'words': [
              {
                'word': 'hello',
                'start': 10.0,
                'end': 12.0,
                'chord_ids': [0],
                'chord_id': 0,
              },
            ],
          },
          {
            'type': 'lyric',
            'start': 20.0,
            'end': 25.0,
            'text': 'oh',
            'words': [
              {
                'word': 'oh',
                'start': 20.0,
                'end': 25.0,
                'chord_ids': [1, 2],
                'chord_id': 2,
              },
            ],
          },
          {
            'type': 'lyric',
            'start': 30.0,
            'end': 30.2,
            'text': 'stale',
            'words': [
              {
                'word': 'stale',
                'start': 30.0,
                'end': 30.2,
                'chord_ids': [3],
                'chord_id': 3,
              },
            ],
          },
        ],
      }),
    );
    final extraSong = sampleSong.copyWith(
      chartPath: chart.path,
      title: 'Midword Extra',
    );

    await tester.binding.setSurfaceSize(const Size(390, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: PlayerScreen(song: extraSong, audioController: fakeAudio),
        ),
      ),
    );

    for (var i = 0; i < 20 && find.text('hello').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 100));

    Finder lyricChordBadge(String label) => find.byWidgetPredicate(
          (widget) =>
              widget is Text &&
              widget.data == label &&
              (widget.style?.fontSize ?? 99) <= 12.5,
        );

    // Single chord on a word is placed at its mid-word onset (50% of 'hello').
    final helloLeft = tester.getTopLeft(find.text('hello')).dx;
    final helloWidth = tester.getSize(find.text('hello')).width;
    final cLeft = tester.getTopLeft(lyricChordBadge('C')).dx;
    final cOffset = cLeft - helloLeft;
    expect(cOffset, greaterThan(helloWidth * 0.3));
    expect(cOffset, lessThan(helloWidth * 0.7));

    // Two chords landing close together at the start of 'oh' still separate.
    final fLeft = tester.getTopLeft(lyricChordBadge('F')).dx;
    final gLeft = tester.getTopLeft(lyricChordBadge('G')).dx;
    expect(gLeft, greaterThan(fLeft + 12.0));

    // A chord attached from a distant gap is not drawn over the word.
    expect(find.text('stale'), findsOneWidget);
    expect(lyricChordBadge('A7'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
