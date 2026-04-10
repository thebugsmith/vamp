import 'package:flutter/foundation.dart';

/// A rhythmic strumming pattern displayed along the player's beat bar.
@immutable
class StrummingPattern {
  const StrummingPattern({
    required this.id,
    required this.name,
    required this.timeSignature,
    required this.subdivisionsPerBar,
    required this.steps,
    required this.accents,
    required this.bpmMin,
    required this.bpmMax,
    required this.description,
  });

  final String id;
  final String name;
  final String timeSignature;
  final int subdivisionsPerBar;

  /// Step markers per subdivision: `'D'` down, `'U'` up, `'x'` mute, `'-'` rest.
  final List<String> steps;

  /// Accent indices (0-based into [steps]).
  final Set<int> accents;
  final double bpmMin;
  final double bpmMax;
  final String description;

  /// Compact text notation such as `D - D U - U D U`.
  String get notation => steps.join(' ');
}

const List<StrummingPattern> strummingPatterns = [
  StrummingPattern(
    id: 'island',
    name: 'Island Strum',
    timeSignature: '4/4',
    subdivisionsPerBar: 8,
    steps: ['D', '-', 'D', 'U', '-', 'U', 'D', 'U'],
    accents: {0, 2, 6},
    bpmMin: 76,
    bpmMax: 128,
    description: 'Relaxed pop and acoustic staple with an off-beat lift.',
  ),
  StrummingPattern(
    id: 'folk_4_4',
    name: 'Folk 4/4',
    timeSignature: '4/4',
    subdivisionsPerBar: 8,
    steps: ['D', '-', 'D', 'U', 'D', '-', 'D', 'U'],
    accents: {0, 4},
    bpmMin: 84,
    bpmMax: 140,
    description: 'Steady campfire groove suited for singer-songwriter verses.',
  ),
  StrummingPattern(
    id: 'rock_8ths',
    name: 'Rock 8ths',
    timeSignature: '4/4',
    subdivisionsPerBar: 8,
    steps: ['D', 'U', 'D', 'U', 'D', 'U', 'D', 'U'],
    accents: {0, 2, 4, 6},
    bpmMin: 112,
    bpmMax: 175,
    description: 'Driving constant eighth-note pulse for upbeat choruses.',
  ),
  StrummingPattern(
    id: 'acoustic_ballad',
    name: 'Acoustic Ballad',
    timeSignature: '4/4',
    subdivisionsPerBar: 8,
    steps: ['D', '-', '-', 'U', '-', 'U', 'D', '-'],
    accents: {0, 6},
    bpmMin: 56,
    bpmMax: 84,
    description: 'Open spacious strumming that leaves room for slow vocals.',
  ),
  StrummingPattern(
    id: 'waltz_3_4',
    name: 'Waltz 3/4',
    timeSignature: '3/4',
    subdivisionsPerBar: 6,
    steps: ['D', '-', 'D', 'U', 'D', 'U'],
    accents: {0},
    bpmMin: 70,
    bpmMax: 138,
    description: 'Classic one-two-three sway with a strong downbeat.',
  ),
  StrummingPattern(
    id: 'compound_6_8',
    name: '6/8 Compound',
    timeSignature: '6/8',
    subdivisionsPerBar: 6,
    steps: ['D', '-', 'D', 'U', 'D', '-'],
    accents: {0, 3},
    bpmMin: 48,
    bpmMax: 96,
    description: 'Rolling two-feel pulse for slow folk and indie ballads.',
  ),
  StrummingPattern(
    id: 'reggae_skank',
    name: 'Reggae Skank',
    timeSignature: '4/4',
    subdivisionsPerBar: 8,
    steps: ['-', 'x', '-', 'D', '-', 'x', '-', 'D'],
    accents: {3, 7},
    bpmMin: 68,
    bpmMax: 108,
    description: 'Crisp off-beat chops with light palm-muted ghosts.',
  ),
  StrummingPattern(
    id: 'muted_groove',
    name: 'Muted Groove',
    timeSignature: '4/4',
    subdivisionsPerBar: 8,
    steps: ['D', '-', 'x', 'U', '-', 'U', 'x', 'U'],
    accents: {0, 2, 6},
    bpmMin: 86,
    bpmMax: 126,
    description: 'Percussive chuck on beats 2 and 4 for tight rhythmic feel.',
  ),
];

/// Looks up a strumming pattern by id, falling back to Island Strum.
StrummingPattern findStrummingPattern(String? id) {
  if (id != null && id.isNotEmpty) {
    for (final pattern in strummingPatterns) {
      if (pattern.id == id) return pattern;
    }
  }
  return strummingPatterns.first;
}

/// Suggests an appropriate strumming pattern from tempo and meter.
StrummingPattern suggestPatternFor(double? bpm, int beatsPerBar) {
  if (beatsPerBar == 3) {
    return strummingPatterns.firstWhere((p) => p.id == 'waltz_3_4');
  }
  if (beatsPerBar == 6) {
    return strummingPatterns.firstWhere((p) => p.id == 'compound_6_8');
  }
  if (bpm == null || bpm <= 0) {
    return strummingPatterns.firstWhere((p) => p.id == 'island');
  }
  if (bpm < 80) {
    return strummingPatterns.firstWhere((p) => p.id == 'acoustic_ballad');
  }
  if (bpm > 132) {
    return strummingPatterns.firstWhere((p) => p.id == 'rock_8ths');
  }
  if (bpm >= 112) {
    return strummingPatterns.firstWhere((p) => p.id == 'folk_4_4');
  }
  return strummingPatterns.firstWhere((p) => p.id == 'island');
}
