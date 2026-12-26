import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:vamp/models/song_overrides.dart';
import 'package:vamp/services/laptop_api_service.dart';
import 'package:vamp/services/local_library_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('LocalLibraryService', () {
    late Directory tempRoot;
    late LocalLibraryService service;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('vamp_lib_test_');
      service = const LocalLibraryService();
    });

    tearDown(() async {
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test('sanitizeSlug preserves readable artist-title names and blocks traversal', () {
      expect(service.sanitizeSlug('Gigi Perez - Sailor Song'), 'Gigi Perez - Sailor Song');
      expect(service.sanitizeSlug('../../etc/passwd'), 'etc passwd');
      expect(service.sanitizeSlug('   '), 'song');
      expect(service.sanitizeSlug('..'), 'song');
      expect(service.sanitizeSlug('Track: #1?'), 'Track_ _1');
    });

    test('saveBundle, scanSongs, saveOverrides, loadChart and deleteSong work end to end', () async {
      final srcAudio = File(p.join(tempRoot.path, 'source.mp3'));
      await srcAudio.writeAsBytes([1, 2, 3, 4]);

      final sampleSongJson = <String, dynamic>{
        'title': 'Sailor Song',
        'bpm': 94.0,
        'key': 'B major',
        'capo': 4,
        'beats': [0.5, 1.1, 1.7],
        'chords': [
          {
            'id': 0,
            'start': 0.5,
            'end': 4.5,
            'chord': 'E:maj',
            'display': 'E',
          },
        ],
        'lines': [
          {
            'type': 'lyric',
            'start': 0.5,
            'end': 4.5,
            'text': 'Hello ocean',
            'words': [
              {'word': 'Hello', 'start': 0.5, 'end': 1.2, 'chord_ids': [0]},
              {'word': 'ocean', 'start': 1.2, 'end': 2.0},
            ],
          },
        ],
      };

      final saved = await service.saveBundle(
        slug: 'Gigi Perez - Sailor Song',
        songJson: sampleSongJson,
        sourceAudioPath: srcAudio.path,
        coverBytes: [255, 216, 255, 224],
        customRootPath: tempRoot.path,
      );

      expect(saved.slug, 'Gigi Perez - Sailor Song');
      expect(saved.title, 'Sailor Song');
      // Artist falls back to splitting folder name on ' - '.
      expect(saved.artist, 'Gigi Perez');
      expect(saved.keyLabel, 'B major');
      expect(saved.bpm, 94.0);
      expect(saved.suggestedCapo, 4);
      expect(saved.durationHint, 4.5);
      expect(saved.hasAudio, isTrue);
      expect(p.basename(saved.audioPath!), 'audio.mp3');
      expect(saved.hasCover, isTrue);

      // Verify full chart loading.
      final chart = await service.loadChart(saved.chartPath);
      expect(chart.title, 'Sailor Song');
      expect(chart.chords.single.chord, 'E:maj');

      // Save overrides atomically and verify re-scan picks them up.
      const overrides = SongOverrides(
        favorite: true,
        capo: 2,
        transpose: -2,
        speed: 0.85,
        latencyMs: 35,
      );
      await service.saveOverrides(saved.directoryPath, overrides);

      // Also add a stem file and a malformed directory to verify filtering/resilience.
      await File(p.join(saved.directoryPath, 'instrumental.wav'))
          .writeAsBytes([0, 0]);
      final badDir = Directory(p.join(tempRoot.path, 'Broken Song'));
      await badDir.create();
      await File(p.join(badDir.path, 'song.json')).writeAsString('{not json');

      final scanned = await service.scanSongs(customPath: tempRoot.path);
      expect(scanned.length, 1);
      final song = scanned.single;
      expect(song.isFavorite, isTrue);
      expect(song.effectiveCapo, 2);
      expect(song.overrides.transpose, -2);
      expect(song.overrides.speed, 0.85);
      expect(song.overrides.latencyMs, 35);
      expect(p.basename(song.audioPath!), 'audio.mp3');

      // Delete removes the bundle folder cleanly.
      await service.deleteSong(song.directoryPath);
      expect(await Directory(song.directoryPath).exists(), isFalse);
      final afterDelete = await service.scanSongs(customPath: tempRoot.path);
      expect(afterDelete, isEmpty);
    });

    test('saveBundle calls downloadAudio when sourceAudioPath is absent', () async {
      String? downloadedTarget;
      final saved = await service.saveBundle(
        slug: 'Remote - Track',
        songJson: {'title': 'Track', 'key': 'C major'},
        audioFilename: 'remote_track.opus',
        downloadAudio: (targetPath) async {
          downloadedTarget = targetPath;
          await File(targetPath).writeAsBytes([9, 8, 7]);
        },
        customRootPath: tempRoot.path,
      );

      expect(downloadedTarget, isNotNull);
      expect(p.extension(downloadedTarget!), '.opus');
      expect(saved.hasAudio, isTrue);
      expect(p.basename(saved.audioPath!), 'audio.opus');
    });

    test('scanSongs handles corrupt overrides.json without failing', () async {
      final songDir = Directory(p.join(tempRoot.path, 'Artist - Song'));
      await songDir.create();
      await File(p.join(songDir.path, 'chart.json')).writeAsString(
        jsonEncode({'title': 'Fallback Chart', 'key': 'G major'}),
      );
      await File(p.join(songDir.path, 'overrides.json')).writeAsString('{{{');

      final songs = await service.scanSongs(customPath: tempRoot.path);
      expect(songs.length, 1);
      expect(songs.single.title, 'Fallback Chart');
      expect(songs.single.overrides, SongOverrides.empty);
    });

    test('computeBundleVersion is deterministic and tracks song, cover and audio', () async {
      final saved = await service.saveBundle(
        slug: 'Artist - Song',
        songJson: {'title': 'Song', 'bpm': 120.0, 'key': 'C major'},
        audioFilename: 'audio.opus',
        coverBytes: [1, 2, 3, 4],
        downloadAudio: (targetPath) async {
          await File(targetPath).writeAsBytes([9, 8, 7, 6, 5]);
        },
        customRootPath: tempRoot.path,
      );

      final first = await service.computeBundleVersion(saved);
      expect(first, hasLength(64));
      expect(await service.computeBundleVersion(saved), first);

      // Changing song.json changes the version.
      await File(saved.chartPath).writeAsString(
        jsonEncode({'bpm': 120.0, 'title': 'Renamed', 'key': 'C major'}),
      );
      final afterSongChange = await service.computeBundleVersion(saved);
      expect(afterSongChange, isNot(first));

      // Changing cover bytes changes the version.
      final coverFile = File(saved.coverPath!);
      await coverFile.writeAsBytes([5, 6, 7, 8]);
      final afterCoverChange = await service.computeBundleVersion(saved);
      expect(afterCoverChange, isNot(afterSongChange));

      // Changing audio length changes the version.
      await File(saved.audioPath!).writeAsBytes([1, 2, 3]);
      final afterAudioChange = await service.computeBundleVersion(saved);
      expect(afterAudioChange, isNot(afterCoverChange));
    });
  });

  group('LaptopApiService helpers', () {
    test('normalizeBaseUrl adds http scheme and strips trailing slashes', () {
      expect(
        LaptopApiService.normalizeBaseUrl('192.168.1.10:8765/'),
        'http://192.168.1.10:8765',
      );
      expect(
        LaptopApiService.normalizeBaseUrl('https://vamp.local:8443///'),
        'https://vamp.local:8443',
      );
      expect(LaptopApiService.normalizeBaseUrl('  '), '');
    });

    test('parseSseStream handles split chunks, keepalives and stops at done', () async {
      final controller = StreamController<List<int>>();
      final eventsFuture = LaptopApiService.parseSseStream(controller.stream).toList();

      controller.add(utf8.encode(': keepalive\n\n'));
      controller.add(utf8.encode('data: {"job_id":"abc","stage":"sep'));
      controller.add(utf8.encode('arate","progress":35,"message":"Separating stems"}\n\n'));
      controller.add(utf8.encode('data: invalid-json\n\n'));
      controller.add(utf8.encode('data: {"stage":"chords","pct":70,"message":"Detecting chords"}\n\n'));
      controller.add(utf8.encode('data: {"stage":"done","progress":100,"message":"Ready","slug":"Artist - Song"}\n\n'));
      controller.add(utf8.encode('data: {"stage":"after","progress":100,"message":"Ignored"}\n\n'));
      await controller.close();

      final events = await eventsFuture;
      expect(events.length, 3);
      expect(events[0].stage, 'separate');
      expect(events[0].pct, 35);
      expect(events[0].progress, 35);
      expect(events[0].jobId, 'abc');

      expect(events[1].stage, 'chords');
      expect(events[1].pct, 70);

      expect(events[2].isDone, isTrue);
      expect(events[2].slug, 'Artist - Song');
    });

    test('parseSseStream stops on error events', () async {
      final bytes = utf8.encode(
        'data: {"stage":"error","progress":40,"message":"Boom","error":"Boom"}\n\n'
        'data: {"stage":"done","progress":100,"message":"Should not appear"}\n\n',
      );
      final events = await LaptopApiService.parseSseStream(Stream.value(bytes)).toList();
      expect(events.length, 1);
      expect(events.single.isError, isTrue);
      expect(events.single.error, 'Boom');
    });

    test('parseSseStream handles Uint8List chunks from Dio ResponseBody', () async {
      final chunk = Uint8List.fromList(
        utf8.encode(
          'data: {"stage":"separating","progress":35,"message":"Separating stems"}\n\n'
          'data: {"stage":"done","progress":100,"message":"Ready","slug":"A - B"}\n\n',
        ),
      );
      final events = await LaptopApiService.parseSseStream(
        Stream<Uint8List>.value(chunk),
      ).toList();
      expect(events.length, 2);
      expect(events.first.stage, 'separating');
      expect(events.first.pct, 35);
      expect(events.last.isDone, isTrue);
    });

    test('discoverServers finds a local server without mDNS', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          '{"status":"ok","queue_size":0,"active_job":null,"songs_count":2}',
        );
        await request.response.close();
      });
      try {
        final api = LaptopApiService();
        final servers = await api.discoverServers(
          timeout: const Duration(seconds: 1),
          port: server.port,
          scanSubnet: false,
          includeMdns: false,
        );
        expect(
          servers.any(
            (s) =>
                s.host == '127.0.0.1' &&
                s.port == server.port &&
                s.name == 'Local server',
          ),
          isTrue,
        );
      } finally {
        await server.close(force: true);
      }
    });

    test('RemoteSongSummary parses album, version and updated_at', () {
      final summary = RemoteSongSummary.fromJson({
        'slug': 'Gigi Perez - Sailor Song',
        'title': 'Sailor Song',
        'artist': 'Gigi Perez',
        'album': 'Sailor Song',
        'key': 'B major',
        'bpm': 93.75,
        'capo': 4,
        'has_audio': true,
        'audio_filename': 'audio.webm',
        'has_cover': true,
        'updated_at': '2026-12-23T18:30:00.000Z',
        'version': 'a' * 64,
      });

      expect(summary.album, 'Sailor Song');
      expect(summary.version, 'a' * 64);
      expect(summary.updatedAt, DateTime.utc(2026, 12, 23, 18, 30));
      expect(summary.hasCover, isTrue);
    });
  });
}
