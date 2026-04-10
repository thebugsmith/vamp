import 'dart:convert';

import 'package:flutter/foundation.dart';

double _asDouble(dynamic value, [double fallback = 0.0]) {
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value) ?? fallback;
  return fallback;
}

double? _asNullableDouble(dynamic value) {
  if (value == null) return null;
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value);
  return null;
}

int _asInt(dynamic value, [int fallback = 0]) {
  if (value is int) return value;
  if (value is num) return value.round();
  if (value is String) return int.tryParse(value) ?? fallback;
  return fallback;
}

int? _asNullableInt(dynamic value) {
  if (value == null) return null;
  if (value is int) return value;
  if (value is num) return value.round();
  if (value is String) return int.tryParse(value);
  return null;
}

String? _asNullableString(dynamic value) {
  if (value == null) return null;
  final str = value.toString().trim();
  return str.isEmpty ? null : str;
}

List<dynamic> _asList(dynamic value) {
  if (value is List) return value;
  return const [];
}

Map<String, dynamic> _asMap(dynamic value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) {
    return value.map((k, v) => MapEntry(k.toString(), v));
  }
  return const {};
}

@immutable
class KeySection {
  const KeySection({
    required this.start,
    required this.end,
    required this.key,
    this.tonic,
    this.mode,
    this.useFlats = false,
  });

  final double start;
  final double end;
  final String key;
  final String? tonic;
  final String? mode;
  final bool useFlats;

  factory KeySection.fromJson(Map<String, dynamic> json) {
    return KeySection(
      start: _asDouble(json['start']),
      end: _asDouble(json['end']),
      key: _asNullableString(json['key']) ?? 'Unknown',
      tonic: _asNullableString(json['tonic']),
      mode: _asNullableString(json['mode']),
      useFlats: json['use_flats'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
        'start': start,
        'end': end,
        'key': key,
        if (tonic != null) 'tonic': tonic,
        if (mode != null) 'mode': mode,
        'use_flats': useFlats,
      };
}

@immutable
class ChordEvent {
  const ChordEvent({
    required this.id,
    required this.start,
    required this.end,
    required this.chord,
    required this.display,
    this.sourceIndex,
  });

  final int id;
  final double start;
  final double end;
  final String chord;
  final String display;
  final int? sourceIndex;

  double get duration => (end - start).clamp(0.0, double.infinity);

  factory ChordEvent.fromJson(Map<String, dynamic> json, {int fallbackId = 0}) {
    final chord = _asNullableString(json['chord']) ??
        _asNullableString(json['label']) ??
        'N';
    final display = _asNullableString(json['display']) ?? chord;
    return ChordEvent(
      id: _asInt(json['id'], fallbackId),
      start: _asDouble(json['start']),
      end: _asDouble(json['end'], _asDouble(json['start'])),
      chord: chord,
      display: display,
      sourceIndex: _asNullableInt(json['source_index']),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'start': start,
        'end': end,
        'chord': chord,
        'display': display,
        if (sourceIndex != null) 'source_index': sourceIndex,
      };
}

@immutable
class ChordRef {
  const ChordRef({
    required this.chordId,
    required this.start,
    required this.end,
    required this.chord,
    required this.display,
  });

  final int chordId;
  final double start;
  final double end;
  final String chord;
  final String display;

  factory ChordRef.fromJson(Map<String, dynamic> json) {
    final chord = _asNullableString(json['chord']) ??
        _asNullableString(json['label']) ??
        'N';
    return ChordRef(
      chordId: _asInt(json['chord_id'] ?? json['id'], -1),
      start: _asDouble(json['start']),
      end: _asDouble(json['end'], _asDouble(json['start'])),
      chord: chord,
      display: _asNullableString(json['display']) ?? chord,
    );
  }

  Map<String, dynamic> toJson() => {
        'chord_id': chordId,
        'start': start,
        'end': end,
        'chord': chord,
        'display': display,
      };
}

@immutable
class WordToken {
  const WordToken({
    required this.word,
    required this.start,
    required this.end,
    this.wordNative,
    this.anchored = true,
    this.chordIds = const [],
  });

  final String word;
  final String? wordNative;
  final double start;
  final double end;
  final bool anchored;
  final List<int> chordIds;

  /// Legacy single-chord getter pointing at the last attached chord id.
  int? get primaryChordId => chordIds.isEmpty ? null : chordIds.last;

  factory WordToken.fromJson(Map<String, dynamic> json) {
    final ids = <int>[];
    final rawIds = json['chord_ids'];
    if (rawIds is List) {
      for (final item in rawIds) {
        final parsed = _asNullableInt(item);
        if (parsed != null && !ids.contains(parsed)) {
          ids.add(parsed);
        }
      }
    }
    final legacyId = _asNullableInt(json['chord_id']);
    if (legacyId != null && !ids.contains(legacyId)) {
      ids.add(legacyId);
    }

    final start = _asDouble(json['start']);
    final end = _asDouble(json['end'], start);
    return WordToken(
      word: (json['word'] ?? json['text'] ?? '').toString(),
      wordNative: _asNullableString(json['word_native']),
      start: start,
      end: end < start ? start : end,
      anchored: json['anchored'] != false,
      chordIds: List.unmodifiable(ids),
    );
  }

  Map<String, dynamic> toJson() => {
        'word': word,
        if (wordNative != null) 'word_native': wordNative,
        'start': start,
        'end': end,
        'anchored': anchored,
        if (chordIds.isNotEmpty) 'chord_ids': chordIds,
        if (chordIds.isNotEmpty) 'chord_id': chordIds.last,
      };
}

enum ChartLineType { lyric, instrumental }

@immutable
class ChartLine {
  const ChartLine({
    required this.type,
    required this.start,
    required this.end,
    this.text = '',
    this.textNative,
    this.section,
    this.words = const [],
    this.chords = const [],
    this.leadingChords = const [],
    this.trailingChords = const [],
  });

  final ChartLineType type;
  final double start;
  final double end;
  final String text;
  final String? textNative;
  final String? section;
  final List<WordToken> words;
  final List<ChordRef> chords;
  final List<ChordRef> leadingChords;
  final List<ChordRef> trailingChords;

  bool get isInstrumental => type == ChartLineType.instrumental;
  bool get isLyric => type == ChartLineType.lyric;

  factory ChartLine.fromJson(Map<String, dynamic> json) {
    final rawType = (_asNullableString(json['type']) ?? 'lyric').toLowerCase();
    final words = _asList(json['words'])
        .map((e) => WordToken.fromJson(_asMap(e)))
        .toList(growable: false);
    final chords = _asList(json['chords'])
        .map((e) => ChordRef.fromJson(_asMap(e)))
        .toList(growable: false);
    final leading = _asList(json['leading_chords'])
        .map((e) => ChordRef.fromJson(_asMap(e)))
        .toList(growable: false);
    final trailing = _asList(json['trailing_chords'])
        .map((e) => ChordRef.fromJson(_asMap(e)))
        .toList(growable: false);

    final type = (rawType == 'instrumental' ||
            (words.isEmpty && chords.isNotEmpty && json['text'] == null))
        ? ChartLineType.instrumental
        : ChartLineType.lyric;

    final start = _asDouble(json['start']);
    final end = _asDouble(json['end'], start);
    final rawText = json['text']?.toString() ??
        words.map((w) => w.word).join(' ').trim();

    return ChartLine(
      type: type,
      start: start,
      end: end < start ? start : end,
      text: rawText,
      textNative: _asNullableString(json['text_native']),
      section: _asNullableString(json['section']),
      words: List.unmodifiable(words),
      chords: List.unmodifiable(chords),
      leadingChords: List.unmodifiable(leading),
      trailingChords: List.unmodifiable(trailing),
    );
  }

  Map<String, dynamic> toJson() => {
        'type': isInstrumental ? 'instrumental' : 'lyric',
        'start': start,
        'end': end,
        if (isLyric) 'text': text,
        if (textNative != null) 'text_native': textNative,
        if (section != null) 'section': section,
        if (chords.isNotEmpty) 'chords': chords.map((c) => c.toJson()).toList(),
        if (leadingChords.isNotEmpty)
          'leading_chords': leadingChords.map((c) => c.toJson()).toList(),
        if (trailingChords.isNotEmpty)
          'trailing_chords': trailingChords.map((c) => c.toJson()).toList(),
        'words': words.map((w) => w.toJson()).toList(),
      };
}

@immutable
class SongChart {
  const SongChart({
    required this.title,
    this.artist,
    this.bpm,
    this.key = 'Unknown',
    this.keyConfidence = 0.0,
    this.keySections = const [],
    this.capo = 0,
    this.capoOpenChordRatio = 0.0,
    this.language,
    this.lyricsSource,
    this.audioPath,
    this.beats = const [],
    this.downbeats = const [],
    this.chords = const [],
    this.lines = const [],
  });

  final String title;
  final String? artist;
  final double? bpm;
  final String key;
  final double keyConfidence;
  final List<KeySection> keySections;
  final int capo;
  final double capoOpenChordRatio;
  final String? language;
  final String? lyricsSource;
  final String? audioPath;
  final List<double> beats;
  final List<double> downbeats;
  final List<ChordEvent> chords;
  final List<ChartLine> lines;

  bool get useFlats =>
      keySections.isNotEmpty ? keySections.first.useFlats : key.contains('b');

  Map<int, ChordEvent> get chordById =>
      {for (final c in chords) c.id: c};

  double get durationSeconds {
    var maxEnd = 0.0;
    if (beats.isNotEmpty && beats.last > maxEnd) maxEnd = beats.last;
    if (chords.isNotEmpty && chords.last.end > maxEnd) maxEnd = chords.last.end;
    if (lines.isNotEmpty && lines.last.end > maxEnd) maxEnd = lines.last.end;
    return maxEnd;
  }

  /// Finds the active chord event at [timeSeconds], or null if none covers it.
  ChordEvent? chordAt(double timeSeconds) {
    if (chords.isEmpty) return null;
    var lo = 0;
    var hi = chords.length - 1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      final c = chords[mid];
      if (timeSeconds < c.start) {
        hi = mid - 1;
      } else if (timeSeconds >= c.end) {
        lo = mid + 1;
      } else {
        return c;
      }
    }
    return null;
  }

  /// Finds the active key section at [timeSeconds], if present.
  KeySection? keySectionAt(double timeSeconds) {
    for (final section in keySections) {
      if (timeSeconds >= section.start && timeSeconds < section.end) {
        return section;
      }
    }
    return keySections.isNotEmpty ? keySections.first : null;
  }

  factory SongChart.fromJsonString(String raw) {
    final decoded = jsonDecode(raw);
    return SongChart.fromJson(_asMap(decoded));
  }

  factory SongChart.fromJson(Map<String, dynamic> json) {
    final rawChords = _asList(
      json['chords'] ?? json['chord_events'],
    );
    final chords = <ChordEvent>[];
    for (var i = 0; i < rawChords.length; i++) {
      final entry = rawChords[i];
      if (entry is Map) {
        chords.add(ChordEvent.fromJson(_asMap(entry), fallbackId: i));
      }
    }

    final keySections = _asList(json['key_sections'])
        .map((e) => KeySection.fromJson(_asMap(e)))
        .toList(growable: false);

    final rawBeats = _asList(json['beats'])
        .map((e) => _asDouble(e))
        .toList(growable: false);
    final rawDownbeats = _asList(json['downbeats'])
        .map((e) => _asDouble(e))
        .toList(growable: false);

    final lines = _asList(json['lines'])
        .map((e) => ChartLine.fromJson(_asMap(e)))
        .toList(growable: false);

    return SongChart(
      title: _asNullableString(json['title']) ?? 'Untitled',
      artist: _asNullableString(json['artist']),
      bpm: _asNullableDouble(json['bpm']),
      key: _asNullableString(json['key']) ??
          (keySections.isNotEmpty ? keySections.first.key : 'Unknown'),
      keyConfidence: _asDouble(json['key_confidence']),
      keySections: List.unmodifiable(keySections),
      capo: _asInt(json['capo']),
      capoOpenChordRatio: _asDouble(json['capo_open_chord_ratio']),
      language: _asNullableString(json['language']),
      lyricsSource: _asNullableString(json['lyrics_source']),
      audioPath: _asNullableString(json['audio_path']),
      beats: List.unmodifiable(rawBeats),
      downbeats: List.unmodifiable(rawDownbeats),
      chords: List.unmodifiable(chords),
      lines: List.unmodifiable(lines),
    );
  }

  Map<String, dynamic> toJson() => {
        'title': title,
        if (artist != null) 'artist': artist,
        'bpm': bpm,
        'key': key,
        'key_confidence': keyConfidence,
        'key_sections': keySections.map((s) => s.toJson()).toList(),
        'capo': capo,
        'capo_open_chord_ratio': capoOpenChordRatio,
        'language': language,
        'lyrics_source': lyricsSource,
        if (audioPath != null) 'audio_path': audioPath,
        'beats': beats,
        'downbeats': downbeats,
        'chords': chords.map((c) => c.toJson()).toList(),
        'lines': lines.map((l) => l.toJson()).toList(),
      };
}
