import 'package:flutter/foundation.dart';

import 'song_overrides.dart';

/// Metadata for a locally stored song bundle on the device.
@immutable
class LibrarySong {
  const LibrarySong({
    required this.slug,
    required this.directoryPath,
    required this.chartPath,
    required this.title,
    required this.modifiedAt,
    this.audioPath,
    this.coverPath,
    this.artist,
    this.keyLabel = 'Unknown',
    this.bpm,
    this.suggestedCapo = 0,
    this.durationHint,
    this.overrides = SongOverrides.empty,
  });

  final String slug;
  final String directoryPath;
  final String chartPath;
  final String? audioPath;
  final String? coverPath;
  final String title;
  final String? artist;
  final String keyLabel;
  final double? bpm;
  final int suggestedCapo;
  final double? durationHint;
  final SongOverrides overrides;
  final DateTime modifiedAt;

  bool get hasAudio => audioPath != null && audioPath!.isNotEmpty;
  bool get hasCover => coverPath != null && coverPath!.isNotEmpty;
  bool get isFavorite => overrides.favorite;
  int get effectiveCapo => overrides.capo ?? suggestedCapo;

  DateTime get lastActivityAt => overrides.lastPlayedAt ?? modifiedAt;

  String get displaySubtitle {
    final parts = <String>[];
    if (artist != null && artist!.isNotEmpty) {
      parts.add(artist!);
    }
    if (keyLabel.isNotEmpty && keyLabel != 'Unknown') {
      parts.add(keyLabel);
    }
    if (bpm != null && bpm! > 0) {
      parts.add('${bpm!.round()} BPM');
    }
    return parts.join(' · ');
  }

  LibrarySong copyWith({
    String? slug,
    String? directoryPath,
    String? chartPath,
    String? audioPath,
    bool clearAudioPath = false,
    String? coverPath,
    bool clearCoverPath = false,
    String? title,
    String? artist,
    bool clearArtist = false,
    String? keyLabel,
    double? bpm,
    bool clearBpm = false,
    int? suggestedCapo,
    double? durationHint,
    bool clearDurationHint = false,
    SongOverrides? overrides,
    DateTime? modifiedAt,
  }) {
    return LibrarySong(
      slug: slug ?? this.slug,
      directoryPath: directoryPath ?? this.directoryPath,
      chartPath: chartPath ?? this.chartPath,
      audioPath: clearAudioPath ? null : (audioPath ?? this.audioPath),
      coverPath: clearCoverPath ? null : (coverPath ?? this.coverPath),
      title: title ?? this.title,
      artist: clearArtist ? null : (artist ?? this.artist),
      keyLabel: keyLabel ?? this.keyLabel,
      bpm: clearBpm ? null : (bpm ?? this.bpm),
      suggestedCapo: suggestedCapo ?? this.suggestedCapo,
      durationHint:
          clearDurationHint ? null : (durationHint ?? this.durationHint),
      overrides: overrides ?? this.overrides,
      modifiedAt: modifiedAt ?? this.modifiedAt,
    );
  }
}
