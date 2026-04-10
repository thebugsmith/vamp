import 'package:flutter/foundation.dart';

import '../models/app_settings.dart';
import 'chord_parser.dart';

/// Standard guitar open-string MIDI pitches (low E2 to high E4).
const List<int> guitarOpenMidi = [40, 45, 50, 55, 59, 64];

/// Standard ukulele open-string MIDI pitches (re-entrant G4 C4 E4 A4).
const List<int> ukuleleOpenMidi = [67, 60, 64, 69];

/// Playable chord voicing for Guitar (6 strings) or Ukulele (4 strings).
@immutable
class ChordVoicing {
  const ChordVoicing({
    required this.frets,
    required this.fingers,
    required this.baseFret,
    required this.barres,
    required this.midiNotes,
    required this.label,
  });

  /// Absolute fret per string (`-1` = muted, `0` = open, `>0` = fretted).
  final List<int> frets;

  /// Suggested finger per string (`0` = none/open, `1..4` = index..pinky).
  final List<int> fingers;

  /// 1-based starting fret shown at the top of the chord diagram.
  final int baseFret;

  /// Absolute fret numbers where a barre is held across strings.
  final List<int> barres;

  /// MIDI note number for each sounded string (same order as [frets], `-1` skipped).
  final List<int> midiNotes;

  /// Short label describing the shape (e.g. "Open", "E-shape 3fr").
  final String label;

  int get stringCount => frets.length;

  /// Returns all sounded pitch classes (0..11).
  Set<int> get pitchClasses => midiNotes.map((m) => m % 12).toSet();

  /// Computes a playable voicing from absolute [frets] and tuning [openMidi].
  factory ChordVoicing.build({
    required List<int> frets,
    required List<int> fingers,
    required List<int> openMidi,
    List<int> barres = const [],
    String? label,
  }) {
    final midi = <int>[];
    var minPos = 99;
    var maxPos = 0;

    for (var i = 0; i < frets.length; i++) {
      final f = frets[i];
      if (f >= 0) {
        midi.add(openMidi[i] + f);
      }
      if (f > 0) {
        if (f < minPos) minPos = f;
        if (f > maxPos) maxPos = f;
      }
    }

    final baseFret = (minPos == 99 || maxPos <= 4) ? 1 : minPos;
    final resolvedLabel = label ?? (baseFret == 1 ? 'Open' : 'Pos ${baseFret}fr');

    return ChordVoicing(
      frets: List.unmodifiable(frets),
      fingers: List.unmodifiable(fingers),
      baseFret: baseFret,
      barres: List.unmodifiable(barres),
      midiNotes: List.unmodifiable(midi),
      label: resolvedLabel,
    );
  }

  String get fretsKey => frets.join(',');

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChordVoicing && fretsKey == other.fretsKey;

  @override
  int get hashCode => fretsKey.hashCode;

  @override
  String toString() => 'ChordVoicing($label [$fretsKey])';
}

class _ShapeTemplate {
  const _ShapeTemplate({
    required this.frets,
    required this.fingers,
    required this.rootPc,
    required this.shapeName,
    this.barres = const [],
    this.movable = true,
    this.maxShift = 11,
  });

  final List<int> frets;
  final List<int> fingers;
  final int rootPc;
  final String shapeName;
  final List<int> barres;
  final bool movable;
  final int maxShift;
}

// ============================================================================
// GUITAR TEMPLATES (6 strings: E2 A2 D3 G3 B3 E4)
// ============================================================================

const Map<String, List<_ShapeTemplate>> _guitarOpenShapes = {
  'maj': [
    _ShapeTemplate(
      rootPc: 0,
      frets: [-1, 3, 2, 0, 1, 0],
      fingers: [0, 3, 2, 0, 1, 0],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 2,
      frets: [-1, -1, 0, 2, 3, 2],
      fingers: [0, 0, 0, 1, 3, 2],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 4,
      frets: [0, 2, 2, 1, 0, 0],
      fingers: [0, 2, 3, 1, 0, 0],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 5,
      frets: [-1, -1, 3, 2, 1, 1],
      fingers: [0, 0, 3, 2, 1, 1],
      barres: [1],
      shapeName: 'Easy F',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 7,
      frets: [3, 2, 0, 0, 0, 3],
      fingers: [2, 1, 0, 0, 0, 3],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 7,
      frets: [3, 2, 0, 0, 3, 3],
      fingers: [2, 1, 0, 0, 3, 4],
      shapeName: 'Open alt',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 9,
      frets: [-1, 0, 2, 2, 2, 0],
      fingers: [0, 0, 1, 2, 3, 0],
      shapeName: 'Open',
      movable: false,
    ),
  ],
  'min': [
    _ShapeTemplate(
      rootPc: 2,
      frets: [-1, -1, 0, 2, 3, 1],
      fingers: [0, 0, 0, 2, 3, 1],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 4,
      frets: [0, 2, 2, 0, 0, 0],
      fingers: [0, 2, 3, 0, 0, 0],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 9,
      frets: [-1, 0, 2, 2, 1, 0],
      fingers: [0, 0, 2, 3, 1, 0],
      shapeName: 'Open',
      movable: false,
    ),
  ],
  '7': [
    _ShapeTemplate(
      rootPc: 0,
      frets: [-1, 3, 2, 3, 1, 0],
      fingers: [0, 3, 2, 4, 1, 0],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 2,
      frets: [-1, -1, 0, 2, 1, 2],
      fingers: [0, 0, 0, 2, 1, 3],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 4,
      frets: [0, 2, 0, 1, 0, 0],
      fingers: [0, 2, 0, 1, 0, 0],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 7,
      frets: [3, 2, 0, 0, 0, 1],
      fingers: [3, 2, 0, 0, 0, 1],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 9,
      frets: [-1, 0, 2, 0, 2, 0],
      fingers: [0, 0, 2, 0, 3, 0],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 11,
      frets: [-1, 2, 1, 2, 0, 2],
      fingers: [0, 2, 1, 3, 0, 4],
      shapeName: 'Open',
      movable: false,
    ),
  ],
  'maj7': [
    _ShapeTemplate(
      rootPc: 0,
      frets: [-1, 3, 2, 0, 0, 0],
      fingers: [0, 3, 2, 0, 0, 0],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 2,
      frets: [-1, -1, 0, 2, 2, 2],
      fingers: [0, 0, 0, 1, 1, 1],
      barres: [2],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 4,
      frets: [0, 2, 1, 1, 0, 0],
      fingers: [0, 3, 1, 2, 0, 0],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 5,
      frets: [-1, -1, 3, 2, 1, 0],
      fingers: [0, 0, 3, 2, 1, 0],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 7,
      frets: [3, 2, 0, 0, 0, 2],
      fingers: [3, 2, 0, 0, 0, 1],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 9,
      frets: [-1, 0, 2, 1, 2, 0],
      fingers: [0, 0, 2, 1, 3, 0],
      shapeName: 'Open',
      movable: false,
    ),
  ],
  'min7': [
    _ShapeTemplate(
      rootPc: 2,
      frets: [-1, -1, 0, 2, 1, 1],
      fingers: [0, 0, 0, 2, 1, 1],
      barres: [1],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 4,
      frets: [0, 2, 0, 0, 0, 0],
      fingers: [0, 2, 0, 0, 0, 0],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 4,
      frets: [0, 2, 2, 0, 3, 0],
      fingers: [0, 1, 2, 0, 4, 0],
      shapeName: 'Open alt',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 9,
      frets: [-1, 0, 2, 0, 1, 0],
      fingers: [0, 0, 2, 0, 1, 0],
      shapeName: 'Open',
      movable: false,
    ),
  ],
  'sus2': [
    _ShapeTemplate(
      rootPc: 0,
      frets: [-1, 3, 0, 0, 1, 3],
      fingers: [0, 2, 0, 0, 1, 3],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 2,
      frets: [-1, -1, 0, 2, 3, 0],
      fingers: [0, 0, 0, 1, 3, 0],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 4,
      frets: [0, 2, 4, 4, 0, 0],
      fingers: [0, 1, 3, 4, 0, 0],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 7,
      frets: [3, 0, 0, 0, 3, 3],
      fingers: [1, 0, 0, 0, 3, 4],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 9,
      frets: [-1, 0, 2, 2, 0, 0],
      fingers: [0, 0, 1, 2, 0, 0],
      shapeName: 'Open',
      movable: false,
    ),
  ],
  'sus4': [
    _ShapeTemplate(
      rootPc: 2,
      frets: [-1, -1, 0, 2, 3, 3],
      fingers: [0, 0, 0, 1, 2, 3],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 4,
      frets: [0, 2, 2, 2, 0, 0],
      fingers: [0, 1, 2, 3, 0, 0],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 7,
      frets: [3, 3, 0, 0, 1, 3],
      fingers: [2, 3, 0, 0, 1, 4],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 9,
      frets: [-1, 0, 2, 2, 3, 0],
      fingers: [0, 0, 1, 2, 4, 0],
      shapeName: 'Open',
      movable: false,
    ),
  ],
  '6': [
    _ShapeTemplate(
      rootPc: 0,
      frets: [-1, 3, 2, 2, 1, 0],
      fingers: [0, 3, 2, 4, 1, 0],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 2,
      frets: [-1, -1, 0, 2, 0, 2],
      fingers: [0, 0, 0, 1, 0, 2],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 4,
      frets: [0, 2, 2, 1, 2, 0],
      fingers: [0, 2, 3, 1, 4, 0],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 7,
      frets: [3, 2, 0, 0, 0, 0],
      fingers: [2, 1, 0, 0, 0, 0],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 9,
      frets: [-1, 0, 2, 2, 2, 2],
      fingers: [0, 0, 1, 1, 1, 1],
      barres: [2],
      shapeName: 'Open',
      movable: false,
    ),
  ],
  'min6': [
    _ShapeTemplate(
      rootPc: 2,
      frets: [-1, -1, 0, 2, 0, 1],
      fingers: [0, 0, 0, 2, 0, 1],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 4,
      frets: [0, 2, 2, 0, 2, 0],
      fingers: [0, 1, 2, 0, 3, 0],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 9,
      frets: [-1, 0, 2, 2, 1, 2],
      fingers: [0, 0, 2, 3, 1, 4],
      shapeName: 'Open',
      movable: false,
    ),
  ],
  'add9': [
    _ShapeTemplate(
      rootPc: 0,
      frets: [-1, 3, 2, 0, 3, 0],
      fingers: [0, 2, 1, 0, 3, 0],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 4,
      frets: [0, 2, 4, 1, 0, 0],
      fingers: [0, 2, 4, 1, 0, 0],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 7,
      frets: [3, 2, 0, 2, 0, 3],
      fingers: [2, 1, 0, 3, 0, 4],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 9,
      frets: [-1, 0, 2, 4, 2, 0],
      fingers: [0, 0, 1, 4, 2, 0],
      shapeName: 'Open',
      movable: false,
    ),
  ],
  '9': [
    _ShapeTemplate(
      rootPc: 4,
      frets: [0, 2, 0, 1, 0, 2],
      fingers: [0, 2, 0, 1, 0, 3],
      shapeName: 'Open',
      movable: false,
    ),
  ],
};

// Movable barre / shell templates for guitar.
const Map<String, List<_ShapeTemplate>> _guitarMovableShapes = {
  'maj': [
    _ShapeTemplate(
      rootPc: 4,
      frets: [0, 2, 2, 1, 0, 0],
      fingers: [1, 3, 4, 2, 1, 1],
      barres: [0],
      shapeName: 'E-shape',
    ),
    _ShapeTemplate(
      rootPc: 9,
      frets: [-1, 0, 2, 2, 2, 0],
      fingers: [0, 1, 3, 3, 3, 1],
      barres: [0],
      shapeName: 'A-shape',
    ),
    _ShapeTemplate(
      rootPc: 2,
      frets: [-1, -1, 0, 2, 3, 2],
      fingers: [0, 0, 1, 2, 4, 3],
      shapeName: 'D-shape',
    ),
  ],
  'min': [
    _ShapeTemplate(
      rootPc: 4,
      frets: [0, 2, 2, 0, 0, 0],
      fingers: [1, 3, 4, 1, 1, 1],
      barres: [0],
      shapeName: 'Em-shape',
    ),
    _ShapeTemplate(
      rootPc: 9,
      frets: [-1, 0, 2, 2, 1, 0],
      fingers: [0, 1, 3, 4, 2, 1],
      barres: [0],
      shapeName: 'Am-shape',
    ),
    _ShapeTemplate(
      rootPc: 2,
      frets: [-1, -1, 0, 2, 3, 1],
      fingers: [0, 0, 1, 3, 4, 2],
      shapeName: 'Dm-shape',
    ),
  ],
  '7': [
    _ShapeTemplate(
      rootPc: 4,
      frets: [0, 2, 0, 1, 0, 0],
      fingers: [1, 3, 1, 2, 1, 1],
      barres: [0],
      shapeName: 'E7-shape',
    ),
    _ShapeTemplate(
      rootPc: 9,
      frets: [-1, 0, 2, 0, 2, 0],
      fingers: [0, 1, 3, 1, 4, 1],
      barres: [0],
      shapeName: 'A7-shape',
    ),
    _ShapeTemplate(
      rootPc: 2,
      frets: [-1, -1, 0, 2, 1, 2],
      fingers: [0, 0, 1, 3, 2, 4],
      shapeName: 'D7-shape',
    ),
  ],
  'maj7': [
    _ShapeTemplate(
      rootPc: 9,
      frets: [-1, 0, 2, 1, 2, 0],
      fingers: [0, 1, 3, 2, 4, 1],
      barres: [0],
      shapeName: 'Amaj7-shape',
    ),
    _ShapeTemplate(
      rootPc: 4,
      frets: [0, -1, 1, 1, 0, -1],
      fingers: [1, 0, 3, 4, 2, 0],
      shapeName: 'E-root maj7',
    ),
    _ShapeTemplate(
      rootPc: 2,
      frets: [-1, -1, 0, 2, 2, 2],
      fingers: [0, 0, 1, 3, 3, 3],
      barres: [2],
      shapeName: 'Dmaj7-shape',
    ),
  ],
  'min7': [
    _ShapeTemplate(
      rootPc: 4,
      frets: [0, 2, 0, 0, 0, 0],
      fingers: [1, 3, 1, 1, 1, 1],
      barres: [0],
      shapeName: 'Em7-shape',
    ),
    _ShapeTemplate(
      rootPc: 9,
      frets: [-1, 0, 2, 0, 1, 0],
      fingers: [0, 1, 3, 1, 2, 1],
      barres: [0],
      shapeName: 'Am7-shape',
    ),
    _ShapeTemplate(
      rootPc: 2,
      frets: [-1, -1, 0, 2, 1, 1],
      fingers: [0, 0, 1, 4, 2, 3],
      shapeName: 'Dm7-shape',
    ),
  ],
  'sus2': [
    _ShapeTemplate(
      rootPc: 9,
      frets: [-1, 0, 2, 2, 0, 0],
      fingers: [0, 1, 3, 4, 1, 1],
      barres: [0],
      shapeName: 'Asus2-shape',
    ),
    _ShapeTemplate(
      rootPc: 2,
      frets: [-1, -1, 0, 2, 3, 0],
      fingers: [0, 0, 1, 3, 4, 1],
      shapeName: 'Dsus2-shape',
    ),
  ],
  'sus4': [
    _ShapeTemplate(
      rootPc: 4,
      frets: [0, 2, 2, 2, 0, 0],
      fingers: [1, 2, 3, 4, 1, 1],
      barres: [0],
      shapeName: 'Esus4-shape',
    ),
    _ShapeTemplate(
      rootPc: 9,
      frets: [-1, 0, 2, 2, 3, 0],
      fingers: [0, 1, 2, 3, 4, 1],
      barres: [0],
      shapeName: 'Asus4-shape',
    ),
    _ShapeTemplate(
      rootPc: 2,
      frets: [-1, -1, 0, 2, 3, 3],
      fingers: [0, 0, 1, 2, 3, 4],
      shapeName: 'Dsus4-shape',
    ),
  ],
  'dim': [
    _ShapeTemplate(
      rootPc: 9,
      frets: [-1, 0, 1, 2, 1, -1],
      fingers: [0, 1, 2, 4, 3, 0],
      shapeName: 'A-root dim',
    ),
    _ShapeTemplate(
      rootPc: 4,
      frets: [0, 1, 2, 0, -1, -1],
      fingers: [1, 2, 4, 1, 0, 0],
      shapeName: 'E-root dim',
    ),
    _ShapeTemplate(
      rootPc: 2,
      frets: [-1, -1, 0, 1, 3, 1],
      fingers: [0, 0, 1, 2, 4, 3],
      shapeName: 'D-root dim',
    ),
  ],
  'dim7': [
    _ShapeTemplate(
      rootPc: 2,
      frets: [-1, -1, 0, 1, 0, 1],
      fingers: [0, 0, 1, 3, 2, 4],
      shapeName: 'D-root dim7',
    ),
    _ShapeTemplate(
      rootPc: 10,
      frets: [-1, 1, 2, 0, 2, -1],
      fingers: [0, 2, 3, 1, 4, 0],
      shapeName: 'A-root dim7',
    ),
    _ShapeTemplate(
      rootPc: 5,
      frets: [1, -1, 0, 1, 0, -1],
      fingers: [2, 0, 1, 3, 1, 0],
      shapeName: 'E-root dim7',
    ),
  ],
  'aug': [
    _ShapeTemplate(
      rootPc: 4,
      frets: [-1, -1, 2, 1, 1, 0],
      fingers: [0, 0, 4, 2, 3, 1],
      shapeName: 'E-root aug',
    ),
    _ShapeTemplate(
      rootPc: 9,
      frets: [-1, 0, 3, 2, 2, 1],
      fingers: [0, 1, 4, 2, 3, 1],
      shapeName: 'A-root aug',
    ),
    _ShapeTemplate(
      rootPc: 2,
      frets: [-1, -1, 0, 3, 3, 2],
      fingers: [0, 0, 1, 3, 4, 2],
      shapeName: 'D-root aug',
    ),
  ],
  '5': [
    _ShapeTemplate(
      rootPc: 4,
      frets: [0, 2, 2, -1, -1, -1],
      fingers: [1, 3, 4, 0, 0, 0],
      shapeName: 'E5-shape',
    ),
    _ShapeTemplate(
      rootPc: 9,
      frets: [-1, 0, 2, 2, -1, -1],
      fingers: [0, 1, 3, 4, 0, 0],
      shapeName: 'A5-shape',
    ),
    _ShapeTemplate(
      rootPc: 2,
      frets: [-1, -1, 0, 2, 3, -1],
      fingers: [0, 0, 1, 3, 4, 0],
      shapeName: 'D5-shape',
    ),
  ],
  '6': [
    _ShapeTemplate(
      rootPc: 4,
      frets: [0, 2, 2, 1, 2, 0],
      fingers: [1, 2, 3, 1, 4, 1],
      barres: [0],
      shapeName: 'E6-shape',
    ),
    _ShapeTemplate(
      rootPc: 9,
      frets: [-1, 0, 2, 2, 2, 2],
      fingers: [0, 1, 3, 3, 3, 3],
      barres: [2],
      shapeName: 'A6-shape',
    ),
  ],
  'min6': [
    _ShapeTemplate(
      rootPc: 5,
      frets: [1, -1, 0, 1, 1, -1],
      fingers: [2, 0, 1, 3, 4, 0],
      shapeName: 'E-root m6',
    ),
    _ShapeTemplate(
      rootPc: 0,
      frets: [-1, 3, 1, 2, 1, -1],
      fingers: [0, 4, 1, 3, 2, 0],
      shapeName: 'A-root m6',
    ),
    _ShapeTemplate(
      rootPc: 2,
      frets: [-1, -1, 0, 2, 0, 1],
      fingers: [0, 0, 1, 3, 1, 2],
      shapeName: 'Dm6-shape',
    ),
  ],
  'add9': [
    _ShapeTemplate(
      rootPc: 9,
      frets: [-1, 0, 2, 4, 2, 0],
      fingers: [0, 1, 2, 4, 3, 1],
      barres: [0],
      shapeName: 'Aadd9-shape',
    ),
    _ShapeTemplate(
      rootPc: 4,
      frets: [0, 2, 4, 1, 0, 0],
      fingers: [1, 3, 4, 2, 1, 1],
      barres: [0],
      shapeName: 'Eadd9-shape',
    ),
  ],
  'hdim7': [
    _ShapeTemplate(
      rootPc: 11,
      frets: [-1, 2, 3, 2, 3, -1],
      fingers: [0, 1, 3, 2, 4, 0],
      shapeName: 'A-root m7b5',
    ),
    _ShapeTemplate(
      rootPc: 6,
      frets: [2, -1, 2, 2, 1, -1],
      fingers: [2, 0, 3, 4, 1, 0],
      shapeName: 'E-root m7b5',
    ),
    _ShapeTemplate(
      rootPc: 2,
      frets: [-1, -1, 0, 1, 1, 1],
      fingers: [0, 0, 1, 2, 3, 4],
      barres: [1],
      shapeName: 'D-root m7b5',
    ),
  ],
  '9': [
    _ShapeTemplate(
      rootPc: 0,
      frets: [-1, 3, 2, 3, 3, 3],
      fingers: [0, 2, 1, 3, 3, 3],
      barres: [3],
      shapeName: 'C9-shape',
    ),
  ],
  'maj9': [
    _ShapeTemplate(
      rootPc: 0,
      frets: [-1, 3, 2, 4, 3, -1],
      fingers: [0, 2, 1, 4, 3, 0],
      shapeName: 'A-root maj9',
    ),
  ],
  'min9': [
    _ShapeTemplate(
      rootPc: 0,
      frets: [-1, 3, 1, 3, 3, -1],
      fingers: [0, 2, 1, 3, 4, 0],
      shapeName: 'A-root m9',
    ),
  ],
};

// ============================================================================
// UKULELE TEMPLATES (4 strings: G4 C4 E4 A4)
// ============================================================================

const Map<String, List<_ShapeTemplate>> _ukuleleOpenShapes = {
  'maj': [
    _ShapeTemplate(
      rootPc: 0,
      frets: [0, 0, 0, 3],
      fingers: [0, 0, 0, 3],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 2,
      frets: [2, 2, 2, 0],
      fingers: [1, 2, 3, 0],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 4,
      frets: [4, 4, 4, 2],
      fingers: [2, 3, 4, 1],
      shapeName: 'Classic',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 4,
      frets: [1, 4, 0, 2],
      fingers: [1, 4, 0, 2],
      shapeName: 'Open alt',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 5,
      frets: [2, 0, 1, 0],
      fingers: [2, 0, 1, 0],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 7,
      frets: [0, 2, 3, 2],
      fingers: [0, 1, 3, 2],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 9,
      frets: [2, 1, 0, 0],
      fingers: [2, 1, 0, 0],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 10,
      frets: [3, 2, 1, 1],
      fingers: [3, 2, 1, 1],
      barres: [1],
      shapeName: 'Classic',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 11,
      frets: [4, 3, 2, 2],
      fingers: [3, 2, 1, 1],
      barres: [2],
      shapeName: 'Classic',
      movable: false,
    ),
  ],
  'min': [
    _ShapeTemplate(
      rootPc: 0,
      frets: [0, 3, 3, 3],
      fingers: [0, 1, 2, 3],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 2,
      frets: [2, 2, 1, 0],
      fingers: [2, 3, 1, 0],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 4,
      frets: [0, 4, 3, 2],
      fingers: [0, 3, 2, 1],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 7,
      frets: [0, 2, 3, 1],
      fingers: [0, 2, 3, 1],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 9,
      frets: [2, 0, 0, 0],
      fingers: [2, 0, 0, 0],
      shapeName: 'Open',
      movable: false,
    ),
  ],
  '7': [
    _ShapeTemplate(
      rootPc: 0,
      frets: [0, 0, 0, 1],
      fingers: [0, 0, 0, 1],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 2,
      frets: [2, 2, 2, 3],
      fingers: [1, 1, 1, 2],
      barres: [2],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 4,
      frets: [1, 2, 0, 2],
      fingers: [1, 2, 0, 3],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 5,
      frets: [2, 3, 1, 0],
      fingers: [2, 3, 1, 0],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 7,
      frets: [0, 2, 1, 2],
      fingers: [0, 2, 1, 3],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 9,
      frets: [0, 1, 0, 0],
      fingers: [0, 1, 0, 0],
      shapeName: 'Open',
      movable: false,
    ),
  ],
  'maj7': [
    _ShapeTemplate(
      rootPc: 0,
      frets: [0, 0, 0, 2],
      fingers: [0, 0, 0, 2],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 5,
      frets: [2, 4, 1, 3],
      fingers: [2, 4, 1, 3],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 7,
      frets: [0, 2, 2, 2],
      fingers: [0, 1, 2, 3],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 9,
      frets: [1, 1, 0, 0],
      fingers: [1, 2, 0, 0],
      shapeName: 'Open',
      movable: false,
    ),
  ],
  'min7': [
    _ShapeTemplate(
      rootPc: 0,
      frets: [3, 3, 3, 3],
      fingers: [1, 1, 1, 1],
      barres: [3],
      shapeName: 'Barre',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 2,
      frets: [2, 2, 1, 3],
      fingers: [2, 3, 1, 4],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 4,
      frets: [0, 2, 0, 2],
      fingers: [0, 1, 0, 2],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 7,
      frets: [0, 2, 1, 1],
      fingers: [0, 2, 1, 1],
      barres: [1],
      shapeName: 'Open',
      movable: false,
    ),
    _ShapeTemplate(
      rootPc: 9,
      frets: [0, 0, 0, 0],
      fingers: [0, 0, 0, 0],
      shapeName: 'Open',
      movable: false,
    ),
  ],
};

const Map<String, List<_ShapeTemplate>> _ukuleleMovableShapes = {
  'maj': [
    _ShapeTemplate(
      rootPc: 9,
      frets: [2, 1, 0, 0],
      fingers: [3, 2, 1, 1],
      barres: [0],
      shapeName: 'A-shape',
    ),
    _ShapeTemplate(
      rootPc: 0,
      frets: [0, 0, 0, 3],
      fingers: [1, 1, 1, 4],
      barres: [0],
      shapeName: 'C-shape',
    ),
    _ShapeTemplate(
      rootPc: 7,
      frets: [0, 2, 3, 2],
      fingers: [0, 1, 3, 2],
      shapeName: 'G-shape',
      maxShift: 9,
    ),
    _ShapeTemplate(
      rootPc: 5,
      frets: [2, 0, 1, 0],
      fingers: [3, 1, 2, 1],
      barres: [0],
      shapeName: 'F-shape',
    ),
  ],
  'min': [
    _ShapeTemplate(
      rootPc: 9,
      frets: [2, 0, 0, 0],
      fingers: [3, 1, 1, 1],
      barres: [0],
      shapeName: 'Am-shape',
    ),
    _ShapeTemplate(
      rootPc: 0,
      frets: [0, 3, 3, 3],
      fingers: [1, 4, 4, 4],
      barres: [3],
      shapeName: 'Cm-shape',
    ),
    _ShapeTemplate(
      rootPc: 4,
      frets: [0, 4, 3, 2],
      fingers: [0, 4, 3, 2],
      shapeName: 'Em-shape',
      maxShift: 8,
    ),
    _ShapeTemplate(
      rootPc: 2,
      frets: [2, 2, 1, 0],
      fingers: [3, 4, 2, 1],
      shapeName: 'Dm-shape',
    ),
  ],
  '7': [
    _ShapeTemplate(
      rootPc: 0,
      frets: [0, 0, 0, 1],
      fingers: [1, 1, 1, 2],
      barres: [0],
      shapeName: 'C7-shape',
    ),
    _ShapeTemplate(
      rootPc: 7,
      frets: [0, 2, 1, 2],
      fingers: [1, 3, 2, 4],
      shapeName: 'G7-shape',
    ),
    _ShapeTemplate(
      rootPc: 9,
      frets: [0, 1, 0, 0],
      fingers: [1, 2, 1, 1],
      barres: [0],
      shapeName: 'A7-shape',
    ),
  ],
  'maj7': [
    _ShapeTemplate(
      rootPc: 0,
      frets: [0, 0, 0, 2],
      fingers: [1, 1, 1, 3],
      barres: [0],
      shapeName: 'Cmaj7-shape',
    ),
    _ShapeTemplate(
      rootPc: 7,
      frets: [0, 2, 2, 2],
      fingers: [1, 3, 3, 3],
      barres: [2],
      shapeName: 'Gmaj7-shape',
    ),
  ],
  'min7': [
    _ShapeTemplate(
      rootPc: 9,
      frets: [0, 0, 0, 0],
      fingers: [1, 1, 1, 1],
      barres: [0],
      shapeName: 'Am7-shape',
    ),
    _ShapeTemplate(
      rootPc: 7,
      frets: [0, 2, 1, 1],
      fingers: [1, 4, 2, 3],
      shapeName: 'Gm7-shape',
    ),
    _ShapeTemplate(
      rootPc: 4,
      frets: [0, 2, 0, 2],
      fingers: [1, 3, 1, 4],
      shapeName: 'Em7-shape',
    ),
  ],
  'sus2': [
    _ShapeTemplate(
      rootPc: 0,
      frets: [0, 2, 3, 3],
      fingers: [1, 2, 3, 4],
      shapeName: 'Csus2-shape',
    ),
    _ShapeTemplate(
      rootPc: 7,
      frets: [0, 2, 3, 0],
      fingers: [1, 2, 4, 1],
      barres: [0],
      shapeName: 'Gsus2-shape',
    ),
  ],
  'sus4': [
    _ShapeTemplate(
      rootPc: 0,
      frets: [0, 0, 1, 3],
      fingers: [1, 1, 2, 4],
      barres: [0],
      shapeName: 'Csus4-shape',
    ),
    _ShapeTemplate(
      rootPc: 9,
      frets: [2, 2, 0, 0],
      fingers: [2, 3, 1, 1],
      barres: [0],
      shapeName: 'Asus4-shape',
    ),
  ],
  'dim': [
    _ShapeTemplate(
      rootPc: 7,
      frets: [0, 1, 3, 1],
      fingers: [0, 1, 4, 2],
      shapeName: 'Gdim-shape',
      maxShift: 9,
    ),
    _ShapeTemplate(
      rootPc: 1,
      frets: [0, 1, 0, 4],
      fingers: [1, 2, 1, 4],
      shapeName: 'C#dim-shape',
      maxShift: 8,
    ),
    _ShapeTemplate(
      rootPc: 4,
      frets: [0, 4, 3, 1],
      fingers: [0, 4, 3, 1],
      shapeName: 'Edim-shape',
      maxShift: 8,
    ),
  ],
  'dim7': [
    _ShapeTemplate(
      rootPc: 0,
      frets: [2, 3, 2, 3],
      fingers: [1, 3, 2, 4],
      shapeName: 'dim7-shape',
    ),
    _ShapeTemplate(
      rootPc: 1,
      frets: [0, 1, 0, 1],
      fingers: [1, 2, 1, 3],
      shapeName: 'dim7-alt',
    ),
  ],
  'aug': [
    _ShapeTemplate(
      rootPc: 0,
      frets: [1, 0, 0, 3],
      fingers: [2, 1, 1, 4],
      shapeName: 'aug-shape',
    ),
    _ShapeTemplate(
      rootPc: 9,
      frets: [2, 1, 1, 0],
      fingers: [3, 1, 2, 0],
      shapeName: 'aug-alt',
    ),
  ],
  '5': [
    _ShapeTemplate(
      rootPc: 0,
      frets: [0, 0, 3, 3],
      fingers: [1, 1, 3, 4],
      shapeName: '5-shape',
    ),
    _ShapeTemplate(
      rootPc: 7,
      frets: [0, 2, 3, 5],
      fingers: [1, 2, 3, 4],
      shapeName: '5-alt',
      maxShift: 7,
    ),
  ],
  '6': [
    _ShapeTemplate(
      rootPc: 0,
      frets: [0, 0, 0, 0],
      fingers: [1, 1, 1, 1],
      barres: [0],
      shapeName: '6-shape',
    ),
    _ShapeTemplate(
      rootPc: 7,
      frets: [0, 2, 0, 2],
      fingers: [1, 2, 1, 3],
      shapeName: '6-alt',
    ),
  ],
  'min6': [
    _ShapeTemplate(
      rootPc: 9,
      frets: [2, 0, 2, 0],
      fingers: [2, 1, 3, 1],
      barres: [0],
      shapeName: 'm6-shape',
    ),
    _ShapeTemplate(
      rootPc: 2,
      frets: [2, 2, 1, 2],
      fingers: [2, 3, 1, 4],
      shapeName: 'm6-alt',
    ),
  ],
  'add9': [
    _ShapeTemplate(
      rootPc: 0,
      frets: [0, 2, 0, 3],
      fingers: [1, 2, 1, 4],
      shapeName: 'add9-shape',
    ),
    _ShapeTemplate(
      rootPc: 7,
      frets: [2, 2, 3, 2],
      fingers: [1, 1, 2, 1],
      barres: [2],
      shapeName: 'add9-alt',
    ),
  ],
  'hdim7': [
    _ShapeTemplate(
      rootPc: 9,
      frets: [2, 3, 3, 3],
      fingers: [1, 2, 3, 4],
      shapeName: 'm7b5-shape',
    ),
    _ShapeTemplate(
      rootPc: 11,
      frets: [2, 2, 1, 2],
      fingers: [2, 3, 1, 4],
      shapeName: 'm7b5-alt',
    ),
  ],
  '9': [
    _ShapeTemplate(
      rootPc: 0,
      frets: [0, 2, 0, 1],
      fingers: [0, 2, 0, 1],
      shapeName: '9-shape',
    ),
  ],
  'maj9': [
    _ShapeTemplate(
      rootPc: 0,
      frets: [0, 2, 0, 2],
      fingers: [0, 1, 0, 2],
      shapeName: 'maj9-shape',
    ),
  ],
  'min9': [
    _ShapeTemplate(
      rootPc: 9,
      frets: [2, 4, 3, 0],
      fingers: [2, 4, 3, 1],
      shapeName: 'm9-shape',
    ),
  ],
};

/// Resolves unknown/extended qualities to the closest playable template key.
String _templateQualityKey(String quality) {
  final q = normalizeQuality(quality);
  const supported = {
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
    '9',
    'maj9',
    'min9',
  };
  if (supported.contains(q)) return q;
  if (q.startsWith('minmaj')) return 'min7';
  if (q.startsWith('min11') || q.startsWith('min13')) return 'min7';
  if (q.startsWith('min')) return 'min';
  if (q.startsWith('maj11') || q.startsWith('maj13')) return 'maj7';
  if (q.startsWith('maj')) return 'maj';
  if (q == '11' || q == '13') return '7';
  if (q.contains('sus2')) return 'sus2';
  if (q.contains('sus')) return 'sus4';
  if (q.contains('dim7')) return 'dim7';
  if (q.contains('hdim') || q.contains('7b5')) return 'hdim7';
  if (q.contains('dim')) return 'dim';
  if (q.contains('aug')) return 'aug';
  if (q.contains('add9') || q.contains('add2')) return 'add9';
  return 'maj';
}

/// Returns playable voicings for [chordLabel] on [instrument].
///
/// Always prefers open positions first, followed by movable barre/shell shapes
/// ordered from lowest fret to highest fret. Dedupes identical fret shapes.
List<ChordVoicing> getChordVoicings(
  String chordLabel, {
  InstrumentType instrument = InstrumentType.guitar,
  int maxVoicings = 4,
}) {
  final parsed = parseChordLabel(chordLabel);
  if (parsed == null) return const [];
  return getVoicingsForParsedChord(
    parsed,
    instrument: instrument,
    maxVoicings: maxVoicings,
  );
}

/// Returns playable voicings for a [ParsedChord] on [instrument].
List<ChordVoicing> getVoicingsForParsedChord(
  ParsedChord chord, {
  InstrumentType instrument = InstrumentType.guitar,
  int maxVoicings = 4,
}) {
  final openMidi =
      instrument == InstrumentType.guitar ? guitarOpenMidi : ukuleleOpenMidi;
  final openMap =
      instrument == InstrumentType.guitar ? _guitarOpenShapes : _ukuleleOpenShapes;
  final movableMap = instrument == InstrumentType.guitar
      ? _guitarMovableShapes
      : _ukuleleMovableShapes;

  final qualityKey = _templateQualityKey(chord.quality);
  final seen = <String>{};
  final openResults = <ChordVoicing>[];
  final movableResults = <ChordVoicing>[];

  // 1. Canonical open / classic shapes for this exact pitch class.
  final openShapes = openMap[qualityKey] ?? const [];
  for (final tpl in openShapes) {
    if (tpl.rootPc != chord.rootPc) continue;
    final voicing = ChordVoicing.build(
      frets: tpl.frets,
      fingers: tpl.fingers,
      openMidi: openMidi,
      barres: tpl.barres,
      label: tpl.shapeName,
    );
    if (seen.add(voicing.fretsKey)) {
      openResults.add(voicing);
    }
  }

  // 2. Movable CAGED / barre / shell templates transposed to target rootPc.
  final movables = movableMap[qualityKey] ?? const [];
  for (final tpl in movables) {
    final shift = (chord.rootPc - tpl.rootPc + 12) % 12;
    if (shift > tpl.maxShift) continue;

    final shiftedFrets = <int>[
      for (final f in tpl.frets) f < 0 ? -1 : f + shift,
    ];
    final maxFret = shiftedFrets.fold<int>(0, (m, f) => f > m ? f : m);
    if (maxFret > 12) continue;

    final shiftedBarres = <int>[
      for (final b in tpl.barres)
        if (b + shift > 0) b + shift,
    ];
    final shiftedFingers = shift == 0
        ? [
            for (var i = 0; i < tpl.fingers.length; i++)
              shiftedFrets[i] <= 0 ? 0 : tpl.fingers[i],
          ]
        : tpl.fingers;

    final minFret = shiftedFrets
        .where((f) => f > 0)
        .fold<int>(99, (m, f) => f < m ? f : m);
    final label = shift == 0
        ? 'Open'
        : '${tpl.shapeName} ${minFret == 99 ? shift : minFret}fr';

    final voicing = ChordVoicing.build(
      frets: shiftedFrets,
      fingers: shiftedFingers,
      openMidi: openMidi,
      barres: shiftedBarres,
      label: label,
    );
    if (seen.add(voicing.fretsKey)) {
      movableResults.add(voicing);
    }
  }

  movableResults.sort((a, b) => a.baseFret.compareTo(b.baseFret));

  final combined = <ChordVoicing>[...openResults, ...movableResults];

  // 3. Guarantee at least one playable voicing by falling back to core triad.
  if (combined.isEmpty && qualityKey != 'maj' && qualityKey != 'min') {
    final fallbackQuality = isMinorQuality(qualityKey) ? 'min' : 'maj';
    return getVoicingsForParsedChord(
      ParsedChord(rootPc: chord.rootPc, quality: fallbackQuality),
      instrument: instrument,
      maxVoicings: maxVoicings,
    );
  }

  if (combined.length > maxVoicings) {
    return List.unmodifiable(combined.sublist(0, maxVoicings));
  }
  return List.unmodifiable(combined);
}
