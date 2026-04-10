import 'package:flutter/foundation.dart';

/// Pitch class names using sharp spelling (matches `vamp/merge.py`).
const List<String> noteNamesSharp = [
  'C',
  'C#',
  'D',
  'D#',
  'E',
  'F',
  'F#',
  'G',
  'G#',
  'A',
  'A#',
  'B',
];

/// Pitch class names using flat spelling (matches `vamp/merge.py`).
const List<String> noteNamesFlat = [
  'C',
  'Db',
  'D',
  'Eb',
  'E',
  'F',
  'Gb',
  'G',
  'Ab',
  'A',
  'Bb',
  'B',
];

/// Major key indices that conventionally prefer flat spelling.
const Set<int> flatKeyIndices = {1, 3, 5, 8, 10}; // Db, Eb, F, Ab, Bb

/// Minor key indices that conventionally prefer flat spelling.
const Set<int> flatMinorKeyIndices = {0, 2, 5, 7, 10}; // Cm, Dm, Fm, Gm, Bbm

/// Maps note names (including enharmonics) to pitch classes 0..11.
const Map<String, int> noteToPc = {
  'C': 0,
  'B#': 0,
  'C#': 1,
  'Db': 1,
  'D': 2,
  'D#': 3,
  'Eb': 3,
  'E': 4,
  'Fb': 4,
  'F': 5,
  'E#': 5,
  'F#': 6,
  'Gb': 6,
  'G': 7,
  'G#': 8,
  'Ab': 8,
  'A': 9,
  'A#': 10,
  'Bb': 10,
  'B': 11,
  'Cb': 11,
};

/// Maps Harte scale degree bass tokens (e.g. '3', 'b7') to semitone offsets.
const Map<String, int> _degreeToSemitones = {
  '1': 0,
  'b2': 1,
  '2': 2,
  '#2': 3,
  'b3': 3,
  '3': 4,
  '4': 5,
  '#4': 6,
  'b5': 6,
  '5': 7,
  '#5': 8,
  'b6': 8,
  '6': 9,
  'bb7': 9,
  'b7': 10,
  '7': 11,
};

final RegExp _displayChordRegex = RegExp(
  r'^([A-Ga-g])([#b♯♭]?)(.*?)(?:/([A-Ga-g][#b♯♭]?|[#b♯♭]?[1-7]))?$',
);

final RegExp _keyLabelRegex = RegExp(
  r'^([A-Ga-g][#b♯♭]?)\s*(major|minor|maj|min|m)?$',
  caseSensitive: false,
);

/// Structured representation of a parsed chord symbol.
@immutable
class ParsedChord {
  const ParsedChord({
    required this.rootPc,
    required this.quality,
    this.bassPc,
    this.bassDegree,
  });

  final int rootPc;

  /// Canonical Harte-style quality (e.g. 'maj', 'min', '7', 'maj7', 'min7', 'hdim7').
  final String quality;

  /// Resolved bass pitch class (0..11) when a slash note or degree is present.
  final int? bassPc;

  /// Original degree string when Harte degree bass notation was used (e.g. '3').
  final String? bassDegree;

  bool get isMinor => isMinorQuality(quality);

  ParsedChord transpose(int semitones) {
    final shift = semitones % 12;
    final nextRoot = (rootPc + shift + 12) % 12;
    final nextBass = bassPc != null ? (bassPc! + shift + 12) % 12 : null;
    return ParsedChord(
      rootPc: nextRoot,
      quality: quality,
      bassPc: nextBass,
      bassDegree: bassDegree,
    );
  }

  /// Renders back into Harte notation (e.g. 'A:min7', 'F#:min', 'E:maj/3').
  String toHarteString({bool useFlats = false}) {
    final names = useFlats ? noteNamesFlat : noteNamesSharp;
    final root = names[rootPc % 12];
    final q = quality.isEmpty ? 'maj' : quality;
    if (bassDegree != null && bassDegree!.isNotEmpty) {
      return '$root:$q/$bassDegree';
    }
    if (bassPc != null && bassPc != rootPc) {
      return '$root:$q/${names[bassPc! % 12]}';
    }
    return '$root:$q';
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is ParsedChord &&
            rootPc == other.rootPc &&
            quality == other.quality &&
            bassPc == other.bassPc &&
            bassDegree == other.bassDegree;
  }

  @override
  int get hashCode => Object.hash(rootPc, quality, bassPc, bassDegree);

  @override
  String toString() => toHarteString();
}

/// Returns true if [quality] represents a minor or diminished triad family.
bool isMinorQuality(String quality) {
  final q = quality.toLowerCase();
  return q.startsWith('min') ||
      (q.startsWith('m') && !q.startsWith('maj')) ||
      q.startsWith('dim') ||
      q.startsWith('hdim');
}

String _normalizeAccidentals(String input) {
  return input.replaceAll('♯', '#').replaceAll('♭', 'b').trim();
}

int? _parseNotePc(String raw) {
  final cleaned = _normalizeAccidentals(raw);
  if (cleaned.isEmpty) return null;
  final normalized = cleaned.length > 1
      ? '${cleaned[0].toUpperCase()}${cleaned.substring(1)}'
      : cleaned.toUpperCase();
  return noteToPc[normalized];
}

/// Canonicalizes Harte or display chord quality suffixes to consistent tokens.
String normalizeQuality(String rawQuality) {
  final q = rawQuality.trim();
  if (q.isEmpty) return 'maj';
  final lower = q.toLowerCase();

  return switch (lower) {
    'maj' || 'major' => 'maj',
    'min' || 'minor' || 'm' => 'min',
    'maj7' || 'major7' || 'Δ7' || 'δ7' => 'maj7',
    'maj9' || 'major9' => 'maj9',
    'maj6' || '6' => '6',
    'min6' || 'm6' => 'min6',
    'min7' || 'm7' || '-7' => 'min7',
    'min9' || 'm9' || '-9' => 'min9',
    'min11' || 'm11' => 'min11',
    'minmaj7' || 'mmaj7' || 'min(maj7)' => 'minmaj7',
    '7' || 'dom7' => '7',
    '9' => '9',
    '11' => '11',
    '13' => '13',
    'sus2' => 'sus2',
    'sus4' || 'sus' => 'sus4',
    'dim' || 'o' || '°' => 'dim',
    'dim7' || 'o7' || '°7' => 'dim7',
    'hdim7' || 'm7b5' || 'min7b5' || 'ø' || 'ø7' => 'hdim7',
    'aug' || '+' => 'aug',
    '5' => '5',
    'add9' || 'maj(9)' => 'add9',
    'add2' => 'add9',
    _ => q == 'm' ? 'min' : (q == 'M' ? 'maj' : lower),
  };
}

/// Parses Harte/JAMS notation ('Eb:maj', 'F:min7/C', 'E:maj/3') or common
/// display notation ('Am7', 'F#m', 'Cmaj7', 'Bm7b5', 'G/B').
/// Returns null for 'N', 'X', or unrecognized strings.
ParsedChord? parseChordLabel(String label) {
  final cleaned = _normalizeAccidentals(label);
  if (cleaned.isEmpty || cleaned == 'N' || cleaned == 'X' || cleaned == '-') {
    return null;
  }

  // Case 1: Harte notation with ':' separator (e.g. 'Ab:min', 'E:maj/3').
  if (cleaned.contains(':')) {
    final slashIdx = cleaned.indexOf('/');
    final mainPart = slashIdx >= 0 ? cleaned.substring(0, slashIdx) : cleaned;
    final bassPart = slashIdx >= 0 ? cleaned.substring(slashIdx + 1).trim() : '';

    final colonIdx = mainPart.indexOf(':');
    final rootStr = mainPart.substring(0, colonIdx).trim();
    final rawQuality = mainPart.substring(colonIdx + 1).trim();

    final rootPc = _parseNotePc(rootStr);
    if (rootPc == null) return null;

    int? bassPc;
    String? bassDegree;
    if (bassPart.isNotEmpty) {
      final noteBass = _parseNotePc(bassPart);
      if (noteBass != null) {
        bassPc = noteBass;
      } else if (_degreeToSemitones.containsKey(bassPart)) {
        bassDegree = bassPart;
        bassPc = (rootPc + _degreeToSemitones[bassPart]!) % 12;
      }
    }

    return ParsedChord(
      rootPc: rootPc,
      quality: rawQuality.isEmpty ? 'maj' : _normalizeHarteQuality(rawQuality),
      bassPc: bassPc,
      bassDegree: bassDegree,
    );
  }

  // Case 2: Display chord notation (e.g. 'Am7', 'F#m', 'Cmaj7', 'G/B').
  final match = _displayChordRegex.firstMatch(cleaned);
  if (match == null) return null;

  final rootStr = '${match.group(1)!.toUpperCase()}${match.group(2) ?? ''}';
  final rootPc = _parseNotePc(rootStr);
  if (rootPc == null) return null;

  final rawSuffix = (match.group(3) ?? '').trim();
  final bassStr = match.group(4)?.trim();

  // Distinguish exact 'M' (major) vs 'm' (minor) before lowercasing.
  final quality = rawSuffix == 'm'
      ? 'min'
      : rawSuffix == 'M'
          ? 'maj'
          : rawSuffix == 'M7'
              ? 'maj7'
              : rawSuffix == 'M9'
                  ? 'maj9'
                  : normalizeQuality(rawSuffix);

  int? bassPc;
  String? bassDegree;
  if (bassStr != null && bassStr.isNotEmpty) {
    final noteBass = _parseNotePc(bassStr);
    if (noteBass != null) {
      bassPc = noteBass;
    } else if (_degreeToSemitones.containsKey(bassStr)) {
      bassDegree = bassStr;
      bassPc = (rootPc + _degreeToSemitones[bassStr]!) % 12;
    }
  }

  return ParsedChord(
    rootPc: rootPc,
    quality: quality,
    bassPc: bassPc,
    bassDegree: bassDegree,
  );
}

String _normalizeHarteQuality(String rawQuality) {
  final q = rawQuality.trim();
  if (q == 'm') return 'min';
  if (q == 'M') return 'maj';
  if (q == 'maj6') return '6';
  return normalizeQuality(q);
}

/// Simplifies a canonical chord quality to beginner open triads.
String simplifyQuality(String quality) {
  final q = quality.toLowerCase();
  if (q == 'hdim7' || q == 'm7b5') return 'min';
  if (q.startsWith('dim')) return 'dim';
  if (q.startsWith('aug')) return 'aug';
  if (q.startsWith('min') || (q.startsWith('m') && !q.startsWith('maj'))) {
    return 'min';
  }
  return 'maj';
}

/// Converts a Harte or display chord label into compact chord-sheet notation.
///
/// Matches `vamp/merge.py`'s `format_chord()` behavior, with optional
/// beginner [simplify] reduction to open triads (maj, min, dim, aug).
String formatChord(
  String label, {
  int transpose = 0,
  bool useFlats = false,
  bool simplify = false,
}) {
  final parsed = parseChordLabel(label);
  if (parsed == null) return label;

  final names = useFlats ? noteNamesFlat : noteNamesSharp;
  final root = names[(parsed.rootPc + transpose % 12 + 12) % 12];
  final quality = simplify ? simplifyQuality(parsed.quality) : parsed.quality;

  final suffix = _qualityDisplaySuffix(quality);
  var result = '$root$suffix';

  // Omit slash bass when simplified or when bass came from a Harte degree
  // (e.g. 'E:maj/3' renders as 'E', matching vamp/merge.py).
  if (!simplify && parsed.bassDegree == null && parsed.bassPc != null) {
    final bass = names[(parsed.bassPc! + transpose % 12 + 12) % 12];
    if (bass != root) {
      result = '$result/$bass';
    }
  }
  return result;
}

String _qualityDisplaySuffix(String quality) {
  final q = quality.toLowerCase();
  if (q.isEmpty || q == 'maj') return '';
  if (q == 'min') return 'm';
  if (q.startsWith('min')) return 'm${quality.substring(3)}';
  if (q == 'maj7') return 'maj7';
  if (q == 'maj9') return 'maj9';
  if (q == 'maj6' || q == '6') return '6';
  if (q == 'min6') return 'm6';
  if (q == '7') return '7';
  if (q == '9') return '9';
  if (q == '11') return '11';
  if (q == '13') return '13';
  if (q == 'dim') return 'dim';
  if (q == 'dim7') return 'dim7';
  if (q == 'hdim7' || q == 'm7b5') return 'm7b5';
  if (q == 'aug') return 'aug';
  if (q == '5') return '5';
  if (q == 'add9') return 'add9';
  if (q.startsWith('sus')) return q;
  return quality;
}

/// Converts a display or Harte chord label to a canonical Harte label.
/// Returns null if the label cannot be parsed.
String? toHarteChord(String label, {bool useFlats = false}) {
  final parsed = parseChordLabel(label);
  return parsed?.toHarteString(useFlats: useFlats);
}

/// Returns true if a key with [tonicPc] and [isMinor] prefers flat spelling.
bool keyPrefersFlats(int tonicPc, {bool isMinor = false}) {
  final pc = ((tonicPc % 12) + 12) % 12;
  return isMinor ? flatMinorKeyIndices.contains(pc) : flatKeyIndices.contains(pc);
}

/// Transposes a key label such as 'B major' or 'F# minor' by [semitones].
String transposeKeyLabel(
  String keyLabel,
  int semitones, {
  bool? forceFlats,
}) {
  final cleaned = _normalizeAccidentals(keyLabel);
  if (cleaned.isEmpty || cleaned.toLowerCase() == 'unknown') return keyLabel;

  final match = _keyLabelRegex.firstMatch(cleaned);
  if (match == null) return keyLabel;

  final tonicPc = _parseNotePc(match.group(1)!);
  if (tonicPc == null) return keyLabel;

  final rawMode = (match.group(2) ?? 'major').toLowerCase();
  final isMinor = rawMode == 'minor' || rawMode == 'min' || rawMode == 'm';
  final nextPc = ((tonicPc + semitones % 12) + 12) % 12;
  final useFlats = forceFlats ?? keyPrefersFlats(nextPc, isMinor: isMinor);
  final names = useFlats ? noteNamesFlat : noteNamesSharp;
  final modeLabel = isMinor ? 'minor' : 'major';
  return '${names[nextPc]} $modeLabel';
}
