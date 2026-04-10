import 'dart:convert';

import 'package:flutter/foundation.dart';

/// Per-song local overrides persisted as `overrides.json` inside each song folder.
@immutable
class SongOverrides {
  const SongOverrides({
    this.favorite = false,
    this.capo,
    this.transpose = 0,
    this.speed = 1.0,
    this.latencyMs = 0,
    this.strummingPattern,
    this.chordOverrides = const {},
    this.lastPlayedAt,
  });

  static const SongOverrides empty = SongOverrides();

  final bool favorite;
  final int? capo;
  final int transpose;
  final double speed;
  final int latencyMs;
  final String? strummingPattern;

  /// Maps chord event id (as string) to replacement Harte chord label.
  final Map<String, String> chordOverrides;
  final DateTime? lastPlayedAt;

  bool get isDefault =>
      !favorite &&
      capo == null &&
      transpose == 0 &&
      (speed - 1.0).abs() < 0.001 &&
      latencyMs == 0 &&
      strummingPattern == null &&
      chordOverrides.isEmpty &&
      lastPlayedAt == null;

  SongOverrides copyWith({
    bool? favorite,
    int? capo,
    bool clearCapo = false,
    int? transpose,
    double? speed,
    int? latencyMs,
    String? strummingPattern,
    bool clearStrummingPattern = false,
    Map<String, String>? chordOverrides,
    DateTime? lastPlayedAt,
    bool clearLastPlayedAt = false,
  }) {
    return SongOverrides(
      favorite: favorite ?? this.favorite,
      capo: clearCapo ? null : (capo ?? this.capo),
      transpose: transpose ?? this.transpose,
      speed: speed ?? this.speed,
      latencyMs: latencyMs ?? this.latencyMs,
      strummingPattern: clearStrummingPattern
          ? null
          : (strummingPattern ?? this.strummingPattern),
      chordOverrides: chordOverrides != null
          ? Map.unmodifiable(Map<String, String>.from(chordOverrides))
          : this.chordOverrides,
      lastPlayedAt:
          clearLastPlayedAt ? null : (lastPlayedAt ?? this.lastPlayedAt),
    );
  }

  /// Resolves the effective Harte label for a chord event id.
  String resolveChordLabel(int chordId, String originalLabel) {
    return chordOverrides[chordId.toString()] ?? originalLabel;
  }

  factory SongOverrides.fromJsonString(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) {
      return SongOverrides.fromJson(decoded);
    }
    if (decoded is Map) {
      return SongOverrides.fromJson(
        decoded.map((k, v) => MapEntry(k.toString(), v)),
      );
    }
    return SongOverrides.empty;
  }

  factory SongOverrides.fromJson(Map<String, dynamic> json) {
    final rawOverrides = json['chord_overrides'] ?? json['chordOverrides'];
    final chordMap = <String, String>{};
    if (rawOverrides is Map) {
      rawOverrides.forEach((k, v) {
        final key = k.toString().trim();
        final val = v?.toString().trim() ?? '';
        if (key.isNotEmpty && val.isNotEmpty) {
          chordMap[key] = val;
        }
      });
    }

    final rawLastPlayed = json['last_played_at'] ?? json['lastPlayedAt'];
    DateTime? parsedLastPlayed;
    if (rawLastPlayed is String && rawLastPlayed.isNotEmpty) {
      parsedLastPlayed = DateTime.tryParse(rawLastPlayed);
    } else if (rawLastPlayed is int) {
      parsedLastPlayed = DateTime.fromMillisecondsSinceEpoch(rawLastPlayed);
    }

    final rawCapo = json['capo'];
    int? capo;
    if (rawCapo is int) {
      capo = rawCapo;
    } else if (rawCapo is num) {
      capo = rawCapo.round();
    }

    final rawSpeed = json['speed'];
    final speed = rawSpeed is num
        ? rawSpeed.toDouble().clamp(0.5, 1.5)
        : 1.0;

    final rawTranspose = json['transpose'];
    final transpose = rawTranspose is num ? rawTranspose.round() : 0;

    final rawLatency = json['latency_ms'] ?? json['latencyMs'];
    final latencyMs = rawLatency is num ? rawLatency.round() : 0;

    final rawPattern = json['strumming_pattern'] ?? json['strummingPattern'];
    final pattern =
        rawPattern is String && rawPattern.trim().isNotEmpty ? rawPattern.trim() : null;

    return SongOverrides(
      favorite: json['favorite'] == true,
      capo: capo,
      transpose: transpose,
      speed: speed,
      latencyMs: latencyMs,
      strummingPattern: pattern,
      chordOverrides: Map.unmodifiable(chordMap),
      lastPlayedAt: parsedLastPlayed,
    );
  }

  Map<String, dynamic> toJson() => {
        'favorite': favorite,
        if (capo != null) 'capo': capo,
        'transpose': transpose,
        'speed': speed,
        'latency_ms': latencyMs,
        if (strummingPattern != null) 'strumming_pattern': strummingPattern,
        'chord_overrides': chordOverrides,
        if (lastPlayedAt != null)
          'last_played_at': lastPlayedAt!.toUtc().toIso8601String(),
      };

  String toJsonString({bool pretty = true}) => pretty
      ? const JsonEncoder.withIndent('  ').convert(toJson())
      : jsonEncode(toJson());
}
