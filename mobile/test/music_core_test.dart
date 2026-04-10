import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:chordi/audio/chord_synth.dart';
import 'package:chordi/models/app_settings.dart';
import 'package:chordi/models/song_chart.dart';
import 'package:chordi/models/song_overrides.dart';
import 'package:chordi/music/chord_parser.dart';
import 'package:chordi/music/chord_voicings.dart';
import 'package:chordi/music/strumming_patterns.dart';
import 'package:flutter_test/flutter_test.dart';

Set<int> _expectedPitchClasses(int rootPc, String quality) {
  final offsets = switch (quality) {
    'maj' => {0, 4, 7},
    'min' => {0, 3, 7},
    '7' => {0, 4, 7, 10},
    'maj7' => {0, 4, 7, 11},
    'min7' => {0, 3, 7, 10},
    'sus2' => {0, 2, 7},
    'sus4' => {0, 5, 7},
    'dim' => {0, 3, 6},
    'dim7' => {0, 3, 6, 9},
    'aug' => {0, 4, 8},
    '5' => {0, 7},
    '6' => {0, 4, 7, 9},
    'min6' => {0, 3, 7, 9},
    'add9' => {0, 2, 4, 7},
    'hdim7' => {0, 3, 6, 10},
    _ => <int>{},
  };
  return offsets.map((o) => (rootPc + o) % 12).toSet();
}

void main() {
  group('SongChart JSON parsing', () {
    test('parses realistic song.json with leading, trailing, native script, and legacy chord_id', () {
      final raw = jsonEncode({
        'title': 'Sample Track',
        'bpm': 93.75,
        'key': 'B major',
        'key_confidence': 0.512,
        'key_sections': [
          {
            'start': 2.54,
            'end': 142.4,
            'key': 'B major',
            'tonic': 'B',
            'mode': 'major',
            'use_flats': false,
          }
        ],
        'capo': 4,
        'capo_open_chord_ratio': 1.0,
        'language': 'en',
        'beats': [0.04, 0.7, 1.28, 1.9],
        'downbeats': [0.04, 2.54],
        'chords': [
          {
            'id': 0,
            'start': 2.54,
            'end': 10.12,
            'chord': 'E:maj',
            'display': 'E',
            'source_index': 1,
          },
          {
            'id': 1,
            'start': 10.12,
            'end': 15.16,
            'chord': 'Ab:min',
            'display': 'G#m',
            'source_index': 2,
          },
          {
            'id': 2,
            'start': 15.16,
            'end': 20.22,
            'chord': 'E:maj/3',
            'display': 'E',
            'source_index': 3,
          },
        ],
        'lines': [
          {
            'type': 'instrumental',
            'start': 2.54,
            'end': 10.12,
            'chords': [
              {
                'chord_id': 0,
                'start': 2.54,
                'end': 10.12,
                'chord': 'E:maj',
                'display': 'E',
              }
            ],
            'words': [],
          },
          {
            'type': 'lyric',
            'section': 'Verse 1',
            'start': 10.12,
            'end': 15.16,
            'text': 'Hello world',
            'text_native': 'नमस्ते दुनिया',
            'leading_chords': [
              {
                'chord_id': 1,
                'start': 9.8,
                'end': 10.12,
                'chord': 'Ab:min',
                'display': 'G#m',
              }
            ],
            'trailing_chords': [
              {
                'chord_id': 2,
                'start': 15.16,
                'end': 16.0,
                'chord': 'E:maj/3',
                'display': 'E',
              }
            ],
            'words': [
              {
                'word': 'Hello',
                'word_native': 'नमस्ते',
                'start': 10.12,
                'end': 11.0,
                'anchored': true,
                'chord_id': 1,
              },
              {
                'word': 'world',
                'word_native': 'दुनिया',
                'start': 11.0,
                'end': 12.2,
                'anchored': true,
                'chord_ids': [1, 2],
              },
            ],
          },
        ],
      });

      final chart = SongChart.fromJsonString(raw);
      expect(chart.title, 'Sample Track');
      expect(chart.bpm, 93.75);
      expect(chart.key, 'B major');
      expect(chart.capo, 4);
      expect(chart.beats.length, 4);
      expect(chart.chords.length, 3);
      expect(chart.chordAt(12.0)?.chord, 'Ab:min');
      expect(chart.chordAt(1.0), isNull);

      expect(chart.lines.length, 2);
      expect(chart.lines[0].isInstrumental, isTrue);
      expect(chart.lines[0].chords.single.display, 'E');

      final lyric = chart.lines[1];
      expect(lyric.isLyric, isTrue);
      expect(lyric.section, 'Verse 1');
      expect(lyric.textNative, 'नमस्ते दुनिया');
      expect(lyric.leadingChords.single.chordId, 1);
      expect(lyric.trailingChords.single.chordId, 2);
      expect(lyric.words[0].chordIds, [1]);
      expect(lyric.words[0].wordNative, 'नमस्ते');
      expect(lyric.words[1].chordIds, [1, 2]);
    });

    test('parses real fixture file if present in repository', () {
      final file = File(
        '/home/cookie/aaa/apushtogh/chordi/outputs/Gigi Perez - Sailor Song/song.json',
      );
      if (!file.existsSync()) return;

      final chart = SongChart.fromJsonString(file.readAsStringSync());
      expect(chart.title, 'Sailor Song');
      expect(chart.key, 'B major');
      expect(chart.capo, 4);
      expect(chart.chords, isNotEmpty);
      expect(chart.lines, isNotEmpty);
      expect(chart.chords.any((c) => c.chord == 'E:maj/3'), isTrue);
    });

    test('handles minimal chart.json variant with missing optional fields', () {
      final chart = SongChart.fromJson({
        'chords': [
          {'start': 0.0, 'end': 4.0, 'chord': 'C:maj'}
        ],
      });
      expect(chart.title, 'Untitled');
      expect(chart.key, 'Unknown');
      expect(chart.capo, 0);
      expect(chart.chords.single.id, 0);
      expect(chart.chords.single.display, 'C:maj');
      expect(chart.lines, isEmpty);
    });
  });

  group('SongOverrides serialization', () {
    test('round-trips JSON cleanly and resolves chord overrides', () {
      final now = DateTime.utc(2026, 12, 21, 10, 30);
      final original = SongOverrides(
        favorite: true,
        capo: 2,
        transpose: -3,
        speed: 0.85,
        latencyMs: 40,
        strummingPattern: 'island',
        chordOverrides: const {'4': 'E:min7'},
        lastPlayedAt: now,
      );

      final decoded = SongOverrides.fromJsonString(original.toJsonString());
      expect(decoded.favorite, isTrue);
      expect(decoded.capo, 2);
      expect(decoded.transpose, -3);
      expect(decoded.speed, 0.85);
      expect(decoded.latencyMs, 40);
      expect(decoded.strummingPattern, 'island');
      expect(decoded.resolveChordLabel(4, 'E:maj'), 'E:min7');
      expect(decoded.resolveChordLabel(5, 'B:maj'), 'B:maj');
      expect(decoded.lastPlayedAt, now);
    });
  });

  group('Chord parser, transposition, and simplification', () {
    test('parses Harte notation including degree bass', () {
      final eb = parseChordLabel('Eb:maj');
      expect(eb, isNotNull);
      expect(eb!.rootPc, 3);
      expect(eb.quality, 'maj');

      final fmin7 = parseChordLabel('F:min7/C');
      expect(fmin7, isNotNull);
      expect(fmin7!.rootPc, 5);
      expect(fmin7.quality, 'min7');
      expect(fmin7.bassPc, 0);
      expect(fmin7.bassDegree, isNull);

      final eMaj3 = parseChordLabel('E:maj/3');
      expect(eMaj3, isNotNull);
      expect(eMaj3!.rootPc, 4);
      expect(eMaj3.bassDegree, '3');
      expect(eMaj3.bassPc, 8);
      expect(formatChord('E:maj/3'), 'E');

      expect(parseChordLabel('N'), isNull);
      expect(parseChordLabel('X'), isNull);
    });

    test('parses display notation for chord-fixer overrides', () {
      expect(parseChordLabel('Am7')?.toHarteString(), 'A:min7');
      expect(parseChordLabel('F#m')?.toHarteString(), 'F#:min');
      expect(parseChordLabel('Cmaj7')?.toHarteString(), 'C:maj7');
      expect(parseChordLabel('Bm7b5')?.toHarteString(), 'B:hdim7');
      expect(parseChordLabel('G/B')?.toHarteString(), 'G:maj/B');
    });

    test('formats, transposes, and simplifies chords', () {
      expect(formatChord('Ab:min', useFlats: false), 'G#m');
      expect(formatChord('Ab:min', useFlats: true), 'Abm');
      expect(formatChord('F:min7/C', transpose: 2), 'Gm7/D');
      expect(formatChord('B:hdim7'), 'Bm7b5');

      expect(formatChord('C:maj7', simplify: true), 'C');
      expect(formatChord('A:min7', simplify: true), 'Am');
      expect(formatChord('G:7', simplify: true), 'G');
      expect(formatChord('D:sus4', simplify: true), 'D');
      expect(formatChord('F:min7/C', simplify: true), 'Fm');
      expect(formatChord('B:hdim7', simplify: true), 'Bm');
      expect(formatChord('F#:dim7', simplify: true), 'F#dim');
      expect(formatChord('E:aug', simplify: true), 'Eaug');
    });

    test('transposes key labels accurately', () {
      expect(transposeKeyLabel('B major', -4), 'G major');
      expect(transposeKeyLabel('G major', 4), 'B major');
      expect(transposeKeyLabel('F# minor', 2), 'G# minor');
      expect(transposeKeyLabel('Eb major', 2), 'F major');
      expect(transposeKeyLabel('Unknown', 3), 'Unknown');
    });
  });

  group('Chord voicings engine', () {
    const coreQualities = [
      'maj',
      'min',
      '7',
      'maj7',
      'min7',
      'sus2',
      'sus4',
      'dim',
      'dim7',
      'aug',
      '5',
      '6',
      'min6',
      'add9',
      'hdim7',
    ];

    test('provides multiple voicings for common chords on guitar and ukulele', () {
      for (final symbol in ['G', 'C', 'Am', 'F#m', 'B', 'Em7', 'Dsus4']) {
        final guitar = getChordVoicings(symbol, instrument: InstrumentType.guitar);
        final uke = getChordVoicings(symbol, instrument: InstrumentType.ukulele);
        expect(guitar.length, greaterThanOrEqualTo(2), reason: 'Guitar $symbol');
        expect(uke.length, greaterThanOrEqualTo(2), reason: 'Ukulele $symbol');
        for (final v in guitar) {
          expect(v.stringCount, 6);
          expect(v.fingers.length, 6);
          expect(v.midiNotes, isNotEmpty);
        }
        for (final v in uke) {
          expect(v.stringCount, 4);
          expect(v.fingers.length, 4);
          expect(v.midiNotes, isNotEmpty);
        }
      }
    });

    test('all generated guitar voicings contain only valid chord tones', () {
      for (var root = 0; root < 12; root++) {
        for (final quality in coreQualities) {
          final parsed = ParsedChord(rootPc: root, quality: quality);
          final allowed = _expectedPitchClasses(root, quality);
          final voicings = getVoicingsForParsedChord(
            parsed,
            instrument: InstrumentType.guitar,
          );
          expect(
            voicings,
            isNotEmpty,
            reason: 'Missing guitar voicing for $parsed',
          );
          for (final v in voicings) {
            final invalid = v.pitchClasses.difference(allowed);
            expect(
              invalid,
              isEmpty,
              reason: 'Invalid pitch classes $invalid in guitar $parsed $v',
            );
          }
        }
      }
    });

    test('all generated ukulele voicings contain only valid chord tones', () {
      for (var root = 0; root < 12; root++) {
        for (final quality in coreQualities) {
          final parsed = ParsedChord(rootPc: root, quality: quality);
          final allowed = _expectedPitchClasses(root, quality);
          final voicings = getVoicingsForParsedChord(
            parsed,
            instrument: InstrumentType.ukulele,
          );
          expect(
            voicings,
            isNotEmpty,
            reason: 'Missing ukulele voicing for $parsed',
          );
          for (final v in voicings) {
            final invalid = v.pitchClasses.difference(allowed);
            expect(
              invalid,
              isEmpty,
              reason: 'Invalid pitch classes $invalid in ukulele $parsed $v',
            );
          }
        }
      }
    });
  });

  group('Strumming patterns', () {
    test('defines 8 patterns and suggests by BPM and meter', () {
      expect(strummingPatterns.length, 8);
      expect(suggestPatternFor(68, 4).id, 'acoustic_ballad');
      expect(suggestPatternFor(96, 4).id, 'island');
      expect(suggestPatternFor(122, 4).id, 'folk_4_4');
      expect(suggestPatternFor(148, 4).id, 'rock_8ths');
      expect(suggestPatternFor(100, 3).id, 'waltz_3_4');
      expect(suggestPatternFor(72, 6).id, 'compound_6_8');
    });
  });

  group('Karplus-Strong chord synth', () {
    test('produces valid 16-bit mono PCM WAV with non-silent unclipped audio', () {
      final voicing = getChordVoicings('G', instrument: InstrumentType.guitar).first;
      final wav = synthesizeChordWav(
        voicing,
        instrument: InstrumentType.guitar,
        sampleRate: 22050,
        durationSec: 1.0,
        staggerMs: 26,
      );

      expect(wav.length, 44 + 22050 * 2);
      expect(ascii.decode(wav.sublist(0, 4)), 'RIFF');
      expect(ascii.decode(wav.sublist(8, 12)), 'WAVE');
      expect(ascii.decode(wav.sublist(12, 16)), 'fmt ');
      expect(ascii.decode(wav.sublist(36, 40)), 'data');

      final bd = ByteData.sublistView(wav);
      expect(bd.getUint16(20, Endian.little), 1); // PCM
      expect(bd.getUint16(22, Endian.little), 1); // Mono
      expect(bd.getUint32(24, Endian.little), 22050); // Sample rate
      expect(bd.getUint16(34, Endian.little), 16); // Bits per sample
      expect(bd.getUint32(40, Endian.little), 22050 * 2); // Data bytes

      var maxAbs = 0;
      for (var i = 44; i < wav.length; i += 2) {
        final s = bd.getInt16(i, Endian.little).abs();
        if (s > maxAbs) maxAbs = s;
      }
      expect(maxAbs, greaterThan(10000));
      expect(maxAbs, lessThanOrEqualTo(32767));
    });

    test('synthesizes ukulele voicings cleanly', () {
      final voicing = getChordVoicings('C', instrument: InstrumentType.ukulele).first;
      final wav = synthesizeChordWav(
        voicing,
        instrument: InstrumentType.ukulele,
        sampleRate: 16000,
        durationSec: 0.6,
      );
      expect(wav.length, 44 + 9600 * 2);
    });
  });
}
