import 'package:chordi/models/app_settings.dart';
import 'package:chordi/models/song_chart.dart';
import 'package:chordi/music/chord_voicings.dart';
import 'package:chordi/music/strumming_patterns.dart';
import 'package:chordi/theme/app_theme.dart';
import 'package:chordi/widgets/chord_inspector_sheet.dart';
import 'package:chordi/widgets/chord_timeline_rail.dart';
import 'package:chordi/widgets/fretboard_painter.dart';
import 'package:chordi/widgets/telemetry_sheets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _wrapTheme(Widget child, {required bool isDark, double width = 390}) {
  return MaterialApp(
    theme: AppTheme.forMode(isDark: isDark),
    home: Scaffold(
      body: Center(
        child: SizedBox(
          width: width,
          child: child,
        ),
      ),
    ),
  );
}

void main() {
  final sampleChords = <ChordEvent>[
    const ChordEvent(id: 0, start: 0.0, end: 2.0, chord: 'E:maj', display: 'E'),
    const ChordEvent(id: 1, start: 2.0, end: 4.0, chord: 'G#:min', display: 'G#m'),
    const ChordEvent(id: 2, start: 4.0, end: 6.0, chord: 'A:maj', display: 'A'),
    const ChordEvent(id: 3, start: 6.0, end: 8.0, chord: 'B:maj', display: 'B'),
  ];
  final sampleBeats = List<double>.generate(17, (i) => i * 0.5);
  final sampleDownbeats = <double>[0.0, 2.0, 4.0, 6.0, 8.0];

  final guitarOpen = getChordVoicings('C:maj', instrument: InstrumentType.guitar).first;
  final guitarBarre = getChordVoicings('G#:min', instrument: InstrumentType.guitar).first;
  final ukeOpen = getChordVoicings('C:maj', instrument: InstrumentType.ukulele).first;

  for (final isDark in [true, false]) {
    final modeName = isDark ? 'Dark' : 'Light';

    testWidgets('FretboardDiagram renders Guitar, Ukulele, Left-Handed, and empty in $modeName',
        (tester) async {
      await tester.pumpWidget(
        _wrapTheme(
          Row(
            children: [
              Expanded(
                child: FretboardDiagram(
                  voicing: guitarOpen,
                  chordLabel: 'C',
                  instrument: InstrumentType.guitar,
                  height: 150,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FretboardDiagram(
                  voicing: guitarBarre,
                  chordLabel: 'G#m',
                  instrument: InstrumentType.guitar,
                  leftHanded: true,
                  height: 150,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FretboardDiagram(
                  voicing: ukeOpen,
                  chordLabel: 'C',
                  instrument: InstrumentType.ukulele,
                  leftHanded: true,
                  height: 150,
                ),
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: FretboardDiagram(
                  voicing: null,
                  chordLabel: 'N',
                  height: 150,
                ),
              ),
            ],
          ),
          isDark: isDark,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(FretboardDiagram), findsNWidgets(4));
      expect(find.text('G#m'), findsOneWidget);
      expect(find.text('-'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('ChordTimelineRail renders, updates time, taps, and scrubs in $modeName',
        (tester) async {
      final time = ValueNotifier<double>(1.0);
      addTearDown(time.dispose);

      ChordEvent? tapped;
      double? sought;

      await tester.pumpWidget(
        _wrapTheme(
          ChordTimelineRail(
            chords: sampleChords,
            beats: sampleBeats,
            downbeats: sampleDownbeats,
            effectiveTimeListenable: time,
            labelBuilder: (c) => c.display,
            loopStart: 2.0,
            loopEnd: 6.0,
            onChordTap: (c) => tapped = c,
            onSeek: (t) => sought = t,
          ),
          isDark: isDark,
        ),
      );
      await tester.pump();

      // Advance playhead across chords.
      time.value = 3.2;
      await tester.pump();

      // Tap right on playhead (26% of 390px) where G#m (2.0..4.0) sits.
      final railBox = tester.getRect(find.byType(ChordTimelineRail));
      await tester.tapAt(Offset(railBox.left + railBox.width * 0.26, railBox.center.dy));
      await tester.pump();
      expect(tapped?.display, 'G#m');

      // Drag left to scrub forward.
      await tester.drag(find.byType(ChordTimelineRail), const Offset(-68, 0));
      await tester.pump();
      expect(sought, isNotNull);
      expect(sought!, greaterThan(3.2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('StrummingOverlayBar renders without overflow at narrow width in $modeName',
        (tester) async {
      final time = ValueNotifier<double>(0.25);
      addTearDown(time.dispose);

      var tapped = false;
      final pattern = findStrummingPattern('island');

      await tester.pumpWidget(
        _wrapTheme(
          StrummingOverlayBar(
            pattern: pattern,
            effectiveTimeListenable: time,
            beats: sampleBeats,
            downbeats: sampleDownbeats,
            onTap: () => tapped = true,
          ),
          isDark: isDark,
          width: 320,
        ),
      );
      await tester.pump();

      time.value = 1.6;
      await tester.pump();

      await tester.tap(find.byType(StrummingOverlayBar));
      await tester.pump();
      expect(tapped, isTrue);
      expect(find.text('Island Strum'), findsOneWidget);
      expect(find.text('4/4'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('FretboardPainter shouldRepaint responds to property changes',
      (tester) async {
    final p1 = FretboardPainter(
      voicing: guitarOpen,
      colors: ChordiColors.dark,
      leftHanded: false,
      showFingerNumbers: true,
    );
    final pSame = FretboardPainter(
      voicing: guitarOpen,
      colors: ChordiColors.dark,
      leftHanded: false,
      showFingerNumbers: true,
    );
    final pMirrored = FretboardPainter(
      voicing: guitarOpen,
      colors: ChordiColors.dark,
      leftHanded: true,
      showFingerNumbers: true,
    );
    final pLight = FretboardPainter(
      voicing: guitarOpen,
      colors: ChordiColors.light,
      leftHanded: false,
      showFingerNumbers: true,
    );
    final pNoNums = FretboardPainter(
      voicing: guitarOpen,
      colors: ChordiColors.dark,
      leftHanded: false,
      showFingerNumbers: false,
    );

    expect(pSame.shouldRepaint(p1), isFalse);
    expect(pMirrored.shouldRepaint(p1), isTrue);
    expect(pLight.shouldRepaint(p1), isTrue);
    expect(pNoNums.shouldRepaint(p1), isTrue);
  });

  testWidgets('Chord inspector and telemetry sheets open cleanly', (tester) async {
    ChordVoicing? playedVoicing;
    String? savedHarte;
    var capoVal = 0;
    var transposeVal = 0;
    var speedVal = 1.0;
    var latencyVal = 0;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: Builder(
          builder: (context) => Scaffold(
            body: ListView(
              children: [
                TextButton(
                  onPressed: () => showChordInspectorSheet(
                    context,
                    displayLabel: 'C',
                    harteLabel: 'C:maj',
                    instrument: InstrumentType.guitar,
                    leftHanded: true,
                    onPlayVoicing: (v) async => playedVoicing = v,
                  ),
                  child: const Text('OpenInspector'),
                ),
                TextButton(
                  onPressed: () => showCapoTransposeSheet(
                    context,
                    capo: capoVal,
                    suggestedCapo: 2,
                    transpose: transposeVal,
                    originalKey: 'B major',
                    onChanged: (c, t) {
                      capoVal = c;
                      transposeVal = t;
                    },
                  ),
                  child: const Text('OpenCapo'),
                ),
                TextButton(
                  onPressed: () => showSpeedSheet(
                    context,
                    speed: speedVal,
                    onChanged: (s) => speedVal = s,
                  ),
                  child: const Text('OpenSpeed'),
                ),
                TextButton(
                  onPressed: () => showStrummingSheet(
                    context,
                    selected: findStrummingPattern('island'),
                    suggested: findStrummingPattern('folk_4_4'),
                    onSelected: (_) {},
                  ),
                  child: const Text('OpenStrum'),
                ),
                TextButton(
                  onPressed: () => showKeySectionsSheet(
                    context,
                    sections: const [
                      KeySection(start: 0, end: 64, key: 'B major'),
                      KeySection(start: 64, end: 120, key: 'C# major'),
                    ],
                    totalShift: -2,
                    onJumpToTime: (_) {},
                  ),
                  child: const Text('OpenKeys'),
                ),
                TextButton(
                  onPressed: () => showChordFixerSheet(
                    context,
                    originalDisplay: 'Am',
                    currentHarte: 'A:min',
                    hasOverride: true,
                    onSaveHarte: (h) => savedHarte = h,
                  ),
                  child: const Text('OpenFixer'),
                ),
                TextButton(
                  onPressed: () => showPlayerOptionsSheet(
                    context,
                    latencyMs: latencyVal,
                    simplifiedChords: false,
                    leftHanded: false,
                    instrument: InstrumentType.guitar,
                    preRollEnabled: true,
                    autoScroll: true,
                    showNativeScript: false,
                    hasNativeScript: true,
                    onLatencyChanged: (v) => latencyVal = v,
                    onSimplifiedChanged: (_) {},
                    onLeftHandedChanged: (_) {},
                    onInstrumentChanged: (_) {},
                    onPreRollChanged: (_) {},
                    onAutoScrollChanged: (_) {},
                    onNativeScriptChanged: (_) {},
                  ),
                  child: const Text('OpenOptions'),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    // Inspector sheet.
    await tester.tap(find.text('OpenInspector'));
    await tester.pumpAndSettle();
    expect(find.text('Left-handed'), findsOneWidget);
    await tester.tap(find.text('Play'));
    await tester.pumpAndSettle();
    expect(playedVoicing, isNotNull);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    // Capo sheet.
    await tester.tap(find.text('OpenCapo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Suggested: Fret 2'));
    await tester.pumpAndSettle();
    expect(capoVal, 2);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();

    // Speed sheet.
    await tester.tap(find.text('OpenSpeed'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('0.75x'));
    await tester.pumpAndSettle();
    expect(speedVal, 0.75);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();

    // Strumming sheet.
    await tester.tap(find.text('OpenStrum'));
    await tester.pumpAndSettle();
    expect(find.text('Suggested'), findsOneWidget);
    await tester.tap(find.text('Folk 4/4'));
    await tester.pumpAndSettle();

    // Key sections sheet.
    await tester.tap(find.text('OpenKeys'));
    await tester.pumpAndSettle();
    expect(find.text('A major'), findsOneWidget);
    await tester.tap(find.text('A major'));
    await tester.pumpAndSettle();

    // Chord fixer sheet.
    await tester.tap(find.text('OpenFixer'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save fix'));
    await tester.pumpAndSettle();
    expect(savedHarte, 'A:min');

    // Options sheet.
    await tester.tap(find.text('OpenOptions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('+50ms'));
    await tester.pumpAndSettle();
    expect(latencyVal, 50);
    expect(find.text('Native script'), findsOneWidget);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });
}
