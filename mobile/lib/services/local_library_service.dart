import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/library_song.dart';
import '../models/song_chart.dart';
import '../models/song_overrides.dart';

/// Manages the local ChordBook folder containing offline song bundles.
class LocalLibraryService {
  const LocalLibraryService();

  static const Set<String> _audioExtensions = {
    '.m4a',
    '.mp3',
    '.opus',
    '.ogg',
    '.flac',
    '.webm',
    '.wav',
  };

  static const Set<String> _stemFilenames = {
    'instrumental.wav',
    'vocals.wav',
  };

  static const List<String> _coverFilenames = [
    'cover.jpg',
    'cover.png',
    'cover.webp',
    'cover.jpeg',
  ];

  static const List<String> _chartFilenames = [
    'song.json',
    'chart.json',
  ];

  static final RegExp _unsafeSlugChars = RegExp(r'[^A-Za-z0-9._ -]+');
  static final RegExp _multiSpaces = RegExp(r'\s+');

  /// Resolves the root ChordBook directory.
  ///
  /// Uses [customPath] if non-empty and accessible; otherwise falls back to
  /// `<applicationDocumentsDirectory>/ChordBook`, creating it if missing.
  Future<Directory> resolveRootDirectory({String? customPath}) async {
    final trimmed = customPath?.trim();
    if (trimmed != null && trimmed.isNotEmpty) {
      final candidate = Directory(trimmed);
      try {
        if (!await candidate.exists()) {
          await candidate.create(recursive: true);
        }
        // Probe read access so unreadable custom paths fall back cleanly.
        await candidate.list(followLinks: false).take(1).toList();
        return candidate;
      } catch (_) {
        // Fall through to default app documents folder.
      }
    }

    final docsDir = await getApplicationDocumentsDirectory();
    final rootDir = Directory(p.join(docsDir.path, 'ChordBook'));
    if (!await rootDir.exists()) {
      await rootDir.create(recursive: true);
    }
    return rootDir;
  }

  /// Scans all song bundle subdirectories under the root directory.
  ///
  /// Malformed folders are skipped without throwing.
  Future<List<LibrarySong>> scanSongs({String? customPath}) async {
    final root = await resolveRootDirectory(customPath: customPath);
    if (!await root.exists()) return const [];

    final songs = <LibrarySong>[];
    List<FileSystemEntity> entries;
    try {
      entries = await root.list(followLinks: false).toList();
    } catch (_) {
      return const [];
    }

    for (final entity in entries) {
      if (entity is! Directory) continue;
      final song = await _scanSingleDirectory(entity);
      if (song != null) {
        songs.add(song);
      }
    }

    songs.sort((a, b) => b.lastActivityAt.compareTo(a.lastActivityAt));
    return songs;
  }

  Future<LibrarySong?> _scanSingleDirectory(Directory dir) async {
    try {
      final chartFile = await _findChartFile(dir);
      if (chartFile == null) return null;

      final rawJson = await chartFile.readAsString();
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map) return null;
      final map = decoded.map((k, v) => MapEntry(k.toString(), v));

      final slug = p.basename(dir.path);
      final (fallbackArtist, fallbackTitle) = _splitFolderName(slug);

      final rawTitle = _asCleanString(map['title']);
      final rawArtist = _asCleanString(map['artist']);
      final title = rawTitle ?? fallbackTitle;
      final artist = rawArtist ?? fallbackArtist;

      var keyLabel = _asCleanString(map['key']);
      if (keyLabel == null) {
        final sections = map['key_sections'];
        if (sections is List && sections.isNotEmpty && sections.first is Map) {
          keyLabel = _asCleanString((sections.first as Map)['key']);
        }
      }
      keyLabel ??= 'Unknown';

      final bpm = _asNullableDouble(map['bpm']);
      final capo = _asInt(map['capo'], 0);
      final durationHint = _extractDurationHint(map);

      final audioFile = await _findAudioFile(dir);
      final coverFile = await _findCoverFile(dir);
      final overrides = await _loadOverrides(dir);

      final chartStat = await chartFile.stat();
      final modifiedAt = chartStat.modified;

      return LibrarySong(
        slug: slug,
        directoryPath: dir.path,
        chartPath: chartFile.path,
        audioPath: audioFile?.path,
        coverPath: coverFile?.path,
        title: title,
        artist: artist,
        keyLabel: keyLabel,
        bpm: bpm,
        suggestedCapo: capo,
        durationHint: durationHint,
        overrides: overrides,
        modifiedAt: modifiedAt,
      );
    } catch (_) {
      return null;
    }
  }

  /// Loads and parses a full [SongChart] from [chartPath].
  Future<SongChart> loadChart(String chartPath) async {
    final file = File(chartPath);
    final raw = await file.readAsString();
    return SongChart.fromJsonString(raw);
  }

  /// Atomically writes [overrides] to `overrides.json` inside [songDirPath].
  Future<void> saveOverrides(
    String songDirPath,
    SongOverrides overrides,
  ) async {
    final dir = Directory(songDirPath);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final targetPath = p.join(songDirPath, 'overrides.json');
    await _writeFileAtomic(targetPath, overrides.toJsonString());
  }

  /// Saves a complete song bundle into `<root>/<sanitizedSlug>/` and returns
  /// its scanned [LibrarySong] metadata.
  Future<LibrarySong> saveBundle({
    required String slug,
    required Map<String, dynamic> songJson,
    String? sourceAudioPath,
    List<int>? coverBytes,
    String? audioFilename,
    Future<void> Function(String targetPath)? downloadAudio,
    String? customRootPath,
  }) async {
    final root = await resolveRootDirectory(customPath: customRootPath);
    final safeSlug = sanitizeSlug(slug);
    final songDir = Directory(p.join(root.path, safeSlug));
    if (!await songDir.exists()) {
      await songDir.create(recursive: true);
    }

    final chartPath = p.join(songDir.path, 'song.json');
    final encodedChart = const JsonEncoder.withIndent('  ').convert(songJson);
    await _writeFileAtomic(chartPath, encodedChart);

    if (sourceAudioPath != null && sourceAudioPath.trim().isNotEmpty) {
      final srcFile = File(sourceAudioPath);
      if (await srcFile.exists()) {
        final ext = _pickAudioExtension(sourceAudioPath, audioFilename);
        final targetAudioPath = p.join(songDir.path, 'audio$ext');
        await _removeExistingAudioFiles(songDir, exceptPath: targetAudioPath);
        await srcFile.copy(targetAudioPath);
      } else if (downloadAudio != null) {
        final ext = _pickAudioExtension(null, audioFilename);
        final targetAudioPath = p.join(songDir.path, 'audio$ext');
        await _removeExistingAudioFiles(songDir, exceptPath: targetAudioPath);
        await downloadAudio(targetAudioPath);
      }
    } else if (downloadAudio != null) {
      final ext = _pickAudioExtension(null, audioFilename);
      final targetAudioPath = p.join(songDir.path, 'audio$ext');
      await _removeExistingAudioFiles(songDir, exceptPath: targetAudioPath);
      await downloadAudio(targetAudioPath);
    }

    if (coverBytes != null && coverBytes.isNotEmpty) {
      final coverPath = p.join(songDir.path, 'cover.jpg');
      await _writeBytesAtomic(coverPath, coverBytes);
    }

    final scanned = await _scanSingleDirectory(songDir);
    if (scanned == null) {
      throw StateError('Failed to scan newly saved bundle at ${songDir.path}');
    }
    return scanned;
  }

  /// Computes a deterministic SHA-256 bundle version matching the server formula.
  ///
  /// Returns an empty string if the chart file is missing or unreadable.
  Future<String> computeBundleVersion(LibrarySong song) async {
    try {
      final chartFile = File(song.chartPath);
      if (!await chartFile.exists()) return '';
      final rawSongJson = await chartFile.readAsString();
      final decoded = jsonDecode(rawSongJson);
      final canonicalSongBytes = utf8.encode(jsonEncode(_sortDeep(decoded)));

      var coverPart = 'nocover';
      final coverPath = song.coverPath;
      if (coverPath != null && coverPath.trim().isNotEmpty) {
        final coverFile = File(coverPath);
        if (await coverFile.exists()) {
          final coverBytes = await coverFile.readAsBytes();
          coverPart = sha256.convert(coverBytes).toString();
        }
      }

      var audioPart = 'noaudio';
      final audioPath = song.audioPath;
      if (audioPath != null && audioPath.trim().isNotEmpty) {
        final audioFile = File(audioPath);
        if (await audioFile.exists()) {
          audioPart = '${await audioFile.length()}';
        }
      }

      final builder = BytesBuilder(copy: false)
        ..add(canonicalSongBytes)
        ..addByte(0)
        ..add(utf8.encode(coverPart))
        ..addByte(0)
        ..add(utf8.encode(audioPart));
      return sha256.convert(builder.toBytes()).toString();
    } catch (_) {
      return '';
    }
  }

  dynamic _sortDeep(dynamic value) {
    if (value is Map) {
      final sortedKeys = value.keys.map((k) => k.toString()).toList()..sort();
      return <String, dynamic>{
        for (final key in sortedKeys) key: _sortDeep(value[key]),
      };
    }
    if (value is List) {
      return value.map(_sortDeep).toList(growable: false);
    }
    return value;
  }

  /// Deletes a song bundle directory and all files inside it.
  Future<void> deleteSong(String songDirPath) async {
    final dir = Directory(songDirPath);
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }

  /// Sanitizes an arbitrary title or slug into a safe single directory name.
  String sanitizeSlug(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return 'song';
    final noSeparators = trimmed.replaceAll(RegExp(r'[/\\]+'), ' ');
    final cleaned = noSeparators
        .replaceAll(_unsafeSlugChars, '_')
        .replaceAll(_multiSpaces, ' ')
        .replaceAll(RegExp(r'^[.\s_-]+|[.\s_-]+$'), '');
    if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') {
      return 'song';
    }
    return cleaned;
  }

  Future<File?> _findChartFile(Directory dir) async {
    for (final name in _chartFilenames) {
      final file = File(p.join(dir.path, name));
      if (await file.exists()) return file;
    }
    return null;
  }

  Future<File?> _findAudioFile(Directory dir) async {
    final entries = await dir.list(followLinks: false).toList();
    final files = entries.whereType<File>().toList()
      ..sort((a, b) =>
          p.basename(a.path).toLowerCase().compareTo(p.basename(b.path).toLowerCase()));
    for (final file in files) {
      final name = p.basename(file.path).toLowerCase();
      if (_stemFilenames.contains(name)) continue;
      final ext = p.extension(name);
      if (_audioExtensions.contains(ext)) {
        return file;
      }
    }
    return null;
  }

  Future<File?> _findCoverFile(Directory dir) async {
    for (final name in _coverFilenames) {
      final file = File(p.join(dir.path, name));
      if (await file.exists()) return file;
    }
    return null;
  }

  Future<SongOverrides> _loadOverrides(Directory dir) async {
    final file = File(p.join(dir.path, 'overrides.json'));
    if (!await file.exists()) return SongOverrides.empty;
    try {
      final raw = await file.readAsString();
      return SongOverrides.fromJsonString(raw);
    } catch (_) {
      return SongOverrides.empty;
    }
  }

  Future<void> _removeExistingAudioFiles(
    Directory dir, {
    required String exceptPath,
  }) async {
    final entries = await dir.list(followLinks: false).toList();
    for (final entity in entries) {
      if (entity is! File) continue;
      if (p.equals(entity.path, exceptPath)) continue;
      final name = p.basename(entity.path).toLowerCase();
      if (_stemFilenames.contains(name)) continue;
      if (_audioExtensions.contains(p.extension(name))) {
        try {
          await entity.delete();
        } catch (_) {
          // Ignore cleanup errors.
        }
      }
    }
  }

  String _pickAudioExtension(String? sourcePath, String? filename) {
    final candidates = [sourcePath, filename];
    for (final candidate in candidates) {
      if (candidate == null || candidate.trim().isEmpty) continue;
      final ext = p.extension(candidate.trim()).toLowerCase();
      if (_audioExtensions.contains(ext)) {
        return ext;
      }
    }
    return '.m4a';
  }

  Future<void> _writeFileAtomic(String targetPath, String content) async {
    final tmpPath = '$targetPath.tmp';
    final tmpFile = File(tmpPath);
    await tmpFile.writeAsString(content, flush: true);
    await tmpFile.rename(targetPath);
  }

  Future<void> _writeBytesAtomic(String targetPath, List<int> bytes) async {
    final tmpPath = '$targetPath.tmp';
    final tmpFile = File(tmpPath);
    await tmpFile.writeAsBytes(bytes, flush: true);
    await tmpFile.rename(targetPath);
  }

  (String?, String) _splitFolderName(String folderName) {
    final idx = folderName.indexOf(' - ');
    if (idx > 0) {
      final artist = folderName.substring(0, idx).trim();
      final title = folderName.substring(idx + 3).trim();
      return (
        artist.isEmpty ? null : artist,
        title.isEmpty ? folderName : title,
      );
    }
    return (null, folderName);
  }

  String? _asCleanString(dynamic value) {
    if (value == null) return null;
    final text = value.toString().trim();
    return text.isEmpty ? null : text;
  }

  double? _asNullableDouble(dynamic value) {
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value);
    return null;
  }

  int _asInt(dynamic value, int fallback) {
    if (value is int) return value;
    if (value is num) return value.round();
    if (value is String) return int.tryParse(value) ?? fallback;
    return fallback;
  }

  double? _extractDurationHint(Map<String, dynamic> map) {
    final explicit = _asNullableDouble(
      map['duration_seconds'] ?? map['duration'],
    );
    if (explicit != null && explicit > 0) return explicit;

    var maxEnd = 0.0;
    final beats = map['beats'];
    if (beats is List && beats.isNotEmpty) {
      final last = _asNullableDouble(beats.last);
      if (last != null && last > maxEnd) maxEnd = last;
    }
    final chords = map['chords'] ?? map['chord_events'];
    if (chords is List && chords.isNotEmpty && chords.last is Map) {
      final last = _asNullableDouble((chords.last as Map)['end']);
      if (last != null && last > maxEnd) maxEnd = last;
    }
    final lines = map['lines'];
    if (lines is List && lines.isNotEmpty && lines.last is Map) {
      final last = _asNullableDouble((lines.last as Map)['end']);
      if (last != null && last > maxEnd) maxEnd = last;
    }
    return maxEnd > 0 ? maxEnd : null;
  }
}
