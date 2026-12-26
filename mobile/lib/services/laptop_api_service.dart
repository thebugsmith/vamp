import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:bonsoir/bonsoir.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

@immutable
class ServerHealth {
  const ServerHealth({
    required this.reachable,
    this.status = 'offline',
    this.queueSize = 0,
    this.activeJob,
    this.songsCount = 0,
    this.error,
  });

  static const ServerHealth unreachable = ServerHealth(reachable: false);

  final bool reachable;
  final String status;
  final int queueSize;
  final String? activeJob;
  final int songsCount;
  final String? error;

  factory ServerHealth.fromJson(Map<String, dynamic> json) {
    final rawStatus = json['status']?.toString().trim();
    return ServerHealth(
      reachable: rawStatus == 'ok',
      status: rawStatus ?? 'unknown',
      queueSize: _asInt(json['queue_size']),
      activeJob: _asNullableString(json['active_job']),
      songsCount: _asInt(json['songs_count']),
    );
  }
}

@immutable
class RemoteSongSummary {
  const RemoteSongSummary({
    required this.slug,
    required this.title,
    this.artist,
    this.album,
    this.key,
    this.bpm,
    this.capo,
    this.hasAudio = false,
    this.audioFilename,
    this.hasCover = false,
    this.updatedAt,
    this.version,
  });

  final String slug;
  final String title;
  final String? artist;
  final String? album;
  final String? key;
  final double? bpm;
  final int? capo;
  final bool hasAudio;
  final String? audioFilename;
  final bool hasCover;
  final DateTime? updatedAt;
  final String? version;

  factory RemoteSongSummary.fromJson(Map<String, dynamic> json) {
    final slug = _asNullableString(json['slug']) ?? '';
    final rawUpdatedAt = _asNullableString(json['updated_at']);
    return RemoteSongSummary(
      slug: slug,
      title: _asNullableString(json['title']) ?? slug,
      artist: _asNullableString(json['artist']),
      album: _asNullableString(json['album']),
      key: _asNullableString(json['key']),
      bpm: _asNullableDouble(json['bpm']),
      capo: _asNullableInt(json['capo']),
      hasAudio: json['has_audio'] == true,
      audioFilename: _asNullableString(json['audio_filename']),
      hasCover: json['has_cover'] == true,
      updatedAt:
          rawUpdatedAt != null ? DateTime.tryParse(rawUpdatedAt) : null,
      version: _asNullableString(json['version']),
    );
  }
}

@immutable
class ProbedMetadata {
  const ProbedMetadata({
    this.title,
    this.artist,
    this.album,
  });

  final String? title;
  final String? artist;
  final String? album;

  factory ProbedMetadata.fromJson(Map<String, dynamic> json) {
    return ProbedMetadata(
      title: _asNullableString(json['title']),
      artist: _asNullableString(json['artist']),
      album: _asNullableString(json['album']),
    );
  }
}

@immutable
class AnalysisProgressEvent {
  const AnalysisProgressEvent({
    required this.stage,
    required this.pct,
    required this.message,
    this.jobId,
    this.slug,
    this.error,
  });

  final String? jobId;
  final String stage;
  final int pct;
  final String message;
  final String? slug;
  final String? error;

  int get progress => pct;
  bool get isDone => stage == 'done';
  bool get isError => stage == 'error';
  bool get isTerminal => isDone || isError;

  factory AnalysisProgressEvent.fromJson(Map<String, dynamic> json) {
    return AnalysisProgressEvent(
      jobId: _asNullableString(json['job_id']),
      stage: _asNullableString(json['stage']) ?? 'unknown',
      // server.py emits "progress"; accept "pct" as a compatible alias.
      pct: _asInt(json['progress'] ?? json['pct']).clamp(0, 100),
      message: _asNullableString(json['message']) ?? '',
      slug: _asNullableString(json['slug']),
      error: _asNullableString(json['error']),
    );
  }
}

@immutable
class AnalysisBundle {
  const AnalysisBundle({
    required this.jobId,
    required this.slug,
    required this.song,
    this.hasCover = false,
    this.hasAudio = false,
    this.audioFilename,
    this.uploadedByClient = false,
  });

  final String jobId;
  final String slug;
  final Map<String, dynamic> song;
  final bool hasCover;
  final bool hasAudio;
  final String? audioFilename;
  final bool uploadedByClient;

  factory AnalysisBundle.fromJson(Map<String, dynamic> json) {
    final rawSong = json['song'];
    final songMap = rawSong is Map<String, dynamic>
        ? rawSong
        : (rawSong is Map
            ? rawSong.map((k, v) => MapEntry(k.toString(), v))
            : <String, dynamic>{});
    return AnalysisBundle(
      jobId: _asNullableString(json['job_id']) ?? '',
      slug: _asNullableString(json['slug']) ?? '',
      song: songMap,
      hasCover: json['has_cover'] == true,
      hasAudio: json['has_audio'] == true,
      audioFilename: _asNullableString(json['audio_filename']),
      uploadedByClient: json['uploaded_by_client'] == true,
    );
  }
}

@immutable
class DiscoveredServer {
  const DiscoveredServer({
    required this.name,
    required this.host,
    required this.port,
  });

  final String name;
  final String host;
  final int port;

  String get baseUrl => 'http://$host:$port';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DiscoveredServer && host == other.host && port == other.port;

  @override
  int get hashCode => Object.hash(host, port);
}

/// HTTP and mDNS client for the vamp laptop API server.
class LaptopApiService {
  LaptopApiService({Dio? dio}) : _dio = dio ?? Dio();

  final Dio _dio;

  static const String mdnsServiceType = '_chordapi._tcp';
  static const int defaultServerPort = 8765;

  /// Normalizes a server URL by prepending `http://` when missing and trimming
  /// trailing slashes.
  static String normalizeBaseUrl(String raw) {
    var trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (!trimmed.contains('://')) {
      trimmed = 'http://$trimmed';
    }
    while (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed;
  }

  /// Parses an SSE byte stream into typed [AnalysisProgressEvent] updates.
  ///
  /// Ignores comment lines (`: keepalive`), empty lines and malformed payloads.
  /// Stops automatically after a terminal `done` or `error` event.
  static Stream<AnalysisProgressEvent> parseSseStream(
    Stream<List<int>> byteStream,
  ) async* {
    // Cast to Stream<List<int>> so runtime covariance never rejects utf8.decoder
    // when the underlying stream emits Uint8List chunks (e.g. Dio ResponseBody).
    final lineStream = byteStream
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter());
    await for (final line in lineStream) {
      final event = parseSseLine(line);
      if (event == null) continue;
      yield event;
      if (event.isTerminal) {
        return;
      }
    }
  }

  /// Parses a single SSE line, returning null for comments, blanks or invalid JSON.
  static AnalysisProgressEvent? parseSseLine(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty || trimmed.startsWith(':')) {
      return null;
    }
    if (!trimmed.startsWith('data:')) {
      return null;
    }
    final payload = trimmed.substring(5).trim();
    if (payload.isEmpty) return null;
    try {
      final decoded = jsonDecode(payload);
      if (decoded is Map<String, dynamic>) {
        return AnalysisProgressEvent.fromJson(decoded);
      }
      if (decoded is Map) {
        return AnalysisProgressEvent.fromJson(
          decoded.map((k, v) => MapEntry(k.toString(), v)),
        );
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  Future<ServerHealth> checkHealth(String baseUrl) async {
    final normalized = normalizeBaseUrl(baseUrl);
    if (normalized.isEmpty) {
      return const ServerHealth(reachable: false, error: 'Server URL is empty.');
    }
    try {
      final response = await _dio.get<dynamic>(
        '$normalized/health',
        options: Options(
          sendTimeout: const Duration(seconds: 3),
          receiveTimeout: const Duration(seconds: 3),
        ),
      );
      final data = _asMap(response.data);
      if (data.isEmpty) {
        return const ServerHealth(
          reachable: false,
          error: 'Invalid health response.',
        );
      }
      return ServerHealth.fromJson(data);
    } catch (e) {
      return ServerHealth(reachable: false, error: e.toString());
    }
  }

  Future<List<RemoteSongSummary>> listSongs(String baseUrl) async {
    final normalized = _requireBaseUrl(baseUrl);
    final response = await _dio.get<dynamic>('$normalized/songs');
    final data = _asMap(response.data);
    final rawSongs = data['songs'];
    if (rawSongs is! List) return const [];
    return rawSongs
        .whereType<Map>()
        .map((e) => RemoteSongSummary.fromJson(
              e.map((k, v) => MapEntry(k.toString(), v)),
            ))
        .toList(growable: false);
  }

  Future<Map<String, dynamic>> fetchSongJson(
    String baseUrl,
    String slug,
  ) async {
    final normalized = _requireBaseUrl(baseUrl);
    final encodedSlug = Uri.encodeComponent(slug);
    final response =
        await _dio.get<dynamic>('$normalized/songs/$encodedSlug/song.json');
    return _asMap(response.data);
  }

  Future<void> downloadSongAudio(
    String baseUrl,
    String slug,
    String savePath, {
    void Function(int received, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final normalized = _requireBaseUrl(baseUrl);
    final encodedSlug = Uri.encodeComponent(slug);
    await _downloadAtomic(
      '$normalized/songs/$encodedSlug/audio',
      savePath,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
  }

  Future<List<int>?> fetchSongCover(String baseUrl, String slug) async {
    final normalized = _requireBaseUrl(baseUrl);
    final encodedSlug = Uri.encodeComponent(slug);
    return _fetchOptionalBytes('$normalized/songs/$encodedSlug/cover');
  }

  Future<String> submitAudioFile(
    String baseUrl, {
    required String audioPath,
    String? lyricsPath,
    String? title,
    String? artist,
    String? language,
    bool force = false,
    void Function(int sent, int total)? onUploadProgress,
    CancelToken? cancelToken,
  }) async {
    final normalized = _requireBaseUrl(baseUrl);
    final formMap = <String, dynamic>{
      'audio': await MultipartFile.fromFile(
        audioPath,
        filename: p.basename(audioPath),
      ),
      if (lyricsPath != null && lyricsPath.trim().isNotEmpty)
        'lyrics': await MultipartFile.fromFile(
          lyricsPath,
          filename: p.basename(lyricsPath),
        ),
      if (title != null && title.trim().isNotEmpty) 'title': title.trim(),
      if (artist != null && artist.trim().isNotEmpty) 'artist': artist.trim(),
      if (language != null && language.trim().isNotEmpty)
        'language': language.trim(),
      if (force) 'force': 'true',
    };

    final response = await _dio.post<dynamic>(
      '$normalized/analyze',
      data: FormData.fromMap(formMap),
      onSendProgress: onUploadProgress,
      cancelToken: cancelToken,
    );
    final data = _asMap(response.data);
    final jobId = _asNullableString(data['job_id']);
    if (jobId == null) {
      throw const FormatException('Server response did not include a job_id.');
    }
    return jobId;
  }

  Future<String> submitUrl(
    String baseUrl, {
    required String url,
    String? title,
    String? artist,
    String? language,
    bool force = false,
  }) async {
    final normalized = _requireBaseUrl(baseUrl);
    final payload = <String, dynamic>{
      'url': url.trim(),
      if (title != null && title.trim().isNotEmpty) 'title': title.trim(),
      if (artist != null && artist.trim().isNotEmpty) 'artist': artist.trim(),
      if (language != null && language.trim().isNotEmpty)
        'language': language.trim(),
      if (force) 'force': true,
    };

    final response = await _dio.post<dynamic>(
      '$normalized/analyze',
      data: payload,
      options: Options(contentType: Headers.jsonContentType),
    );
    final data = _asMap(response.data);
    final jobId = _asNullableString(data['job_id']);
    if (jobId == null) {
      throw const FormatException('Server response did not include a job_id.');
    }
    return jobId;
  }

  Future<ProbedMetadata> probeMetadataUrl(String baseUrl, String url) async {
    final normalized = _requireBaseUrl(baseUrl);
    final response = await _dio.post<dynamic>(
      '$normalized/metadata/probe',
      data: {'url': url.trim()},
      options: Options(
        contentType: Headers.jsonContentType,
        sendTimeout: const Duration(seconds: 5),
        receiveTimeout: const Duration(seconds: 25),
      ),
    );
    return ProbedMetadata.fromJson(_asMap(response.data));
  }

  Stream<AnalysisProgressEvent> watchJobEvents(
    String baseUrl,
    String jobId, {
    CancelToken? cancelToken,
  }) async* {
    final normalized = _requireBaseUrl(baseUrl);
    final encodedId = Uri.encodeComponent(jobId);
    final response = await _dio.get<ResponseBody>(
      '$normalized/jobs/$encodedId/events',
      cancelToken: cancelToken,
      options: Options(
        responseType: ResponseType.stream,
        headers: const {'Accept': 'text/event-stream'},
        receiveTimeout: Duration.zero,
      ),
    );
    final body = response.data;
    if (body == null) return;
    yield* parseSseStream(body.stream);
  }

  Future<AnalysisBundle> fetchJobBundle(String baseUrl, String jobId) async {
    final normalized = _requireBaseUrl(baseUrl);
    final encodedId = Uri.encodeComponent(jobId);
    final response =
        await _dio.get<dynamic>('$normalized/jobs/$encodedId/bundle');
    return AnalysisBundle.fromJson(_asMap(response.data));
  }

  Future<void> downloadJobAudio(
    String baseUrl,
    String jobId,
    String savePath, {
    void Function(int received, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final normalized = _requireBaseUrl(baseUrl);
    final encodedId = Uri.encodeComponent(jobId);
    await _downloadAtomic(
      '$normalized/jobs/$encodedId/audio',
      savePath,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
  }

  Future<List<int>?> fetchJobCover(String baseUrl, String jobId) async {
    final normalized = _requireBaseUrl(baseUrl);
    final encodedId = Uri.encodeComponent(jobId);
    return _fetchOptionalBytes('$normalized/jobs/$encodedId/cover');
  }

  /// Discovers Vamp servers on the local network.
  ///
  /// Uses mDNS (`_chordapi._tcp`) when the platform supports it, then probes
  /// loopback, local interface addresses and private /24 subnets over HTTP as
  /// a fallback. The direct fallback keeps discovery working when Avahi is not
  /// running on Linux, when multicast is blocked on a hotspot, or when the app
  /// and server are on the same machine. Returns early as soon as a server is
  /// found so the same-device case connects immediately.
  Future<List<DiscoveredServer>> discoverServers({
    Duration timeout = const Duration(seconds: 4),
    int port = defaultServerPort,
    bool scanSubnet = true,
    bool includeMdns = true,
  }) async {
    final found = <String, DiscoveredServer>{};
    final done = Completer<void>();
    var stopped = false;
    BonsoirDiscovery? discovery;
    StreamSubscription<BonsoirDiscoveryEvent>? subscription;

    void addServer(DiscoveredServer server) {
      if (stopped) return;
      found.putIfAbsent('${server.host}:${server.port}', () => server);
      if (!done.isCompleted) done.complete();
    }

    Future<void> runMdns() async {
      if (!includeMdns) return;
      try {
        discovery = BonsoirDiscovery(type: mdnsServiceType);
        await discovery!.ready;
        if (stopped) {
          try {
            await discovery?.stop();
          } catch (_) {}
          return;
        }
        subscription = discovery!.eventStream?.listen((event) {
          final service = event.service;
          if (service == null) return;
          if (event.type == BonsoirDiscoveryEventType.discoveryServiceFound) {
            discovery?.serviceResolver.resolveService(service).catchError((_) {});
          } else if (event.type ==
                  BonsoirDiscoveryEventType.discoveryServiceResolved &&
              service is ResolvedBonsoirService) {
            final host = service.host?.trim();
            if (host == null || host.isEmpty) return;
            addServer(
              DiscoveredServer(
                name: service.name,
                host: host,
                port: service.port,
              ),
            );
          }
        });
        await discovery!.start();
      } catch (_) {
        // Missing mDNS permissions, Avahi not running, or unsupported platform.
      }
    }

    Future<void> runDirect() async {
      try {
        await _discoverDirect(
          port: port,
          timeout: timeout,
          scanSubnet: scanSubnet,
          isStopped: () => stopped,
          onFound: addServer,
        );
      } catch (_) {}
    }

    final mdnsFuture = runMdns();
    final directFuture = runDirect();
    await Future.any<void>([
      done.future,
      Future<void>.delayed(timeout),
    ]);
    stopped = true;
    try {
      await subscription?.cancel();
    } catch (_) {}
    try {
      await discovery?.stop();
    } catch (_) {}
    unawaited(mdnsFuture);
    unawaited(directFuture);
    final servers = found.values.toList(growable: false)
      ..sort((a, b) {
        final aLocal = a.host == '127.0.0.1' ? 0 : 1;
        final bLocal = b.host == '127.0.0.1' ? 0 : 1;
        if (aLocal != bLocal) return aLocal - bLocal;
        return a.name.compareTo(b.name);
      });
    return servers;
  }

  Future<void> _discoverDirect({
    required int port,
    required Duration timeout,
    required bool scanSubnet,
    required bool Function() isStopped,
    required void Function(DiscoveredServer) onFound,
  }) async {
    final interfaceHosts = <String>{};
    final subnets = <String>{};
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final interface in interfaces) {
        for (final address in interface.addresses) {
          final ip = address.address;
          if (!_isPrivateIpv4(ip)) continue;
          interfaceHosts.add(ip);
          final prefix = _subnetPrefix24(ip);
          if (prefix != null) subnets.add(prefix);
        }
      }
    } catch (_) {}

    final immediate = <String>{'127.0.0.1', ...interfaceHosts};
    final immediateTimeout = timeout < const Duration(milliseconds: 600)
        ? timeout
        : const Duration(milliseconds: 600);
    await _probeHosts(
      immediate,
      port: port,
      connectTimeout: immediateTimeout,
      isStopped: isStopped,
      onFound: onFound,
    );
    if (!scanSubnet || isStopped()) return;

    for (final prefix in subnets.take(2)) {
      if (isStopped()) return;
      final hosts = <String>[];
      for (var i = 1; i <= 254; i++) {
        final ip = '$prefix.$i';
        if (!immediate.contains(ip)) hosts.add(ip);
      }
      await _probeHosts(
        hosts,
        port: port,
        connectTimeout: const Duration(milliseconds: 350),
        isStopped: isStopped,
        onFound: onFound,
        concurrency: 64,
      );
    }
  }

  Future<void> _probeHosts(
    Iterable<String> hosts, {
    required int port,
    required Duration connectTimeout,
    required bool Function() isStopped,
    required void Function(DiscoveredServer) onFound,
    int concurrency = 32,
  }) async {
    final queue = hosts.toList(growable: false);
    if (queue.isEmpty) return;
    var next = 0;
    Future<void> worker() async {
      while (!isStopped()) {
        if (next >= queue.length) return;
        final host = queue[next++];
        if (await _isVampServer(host, port, connectTimeout)) {
          final name = host == '127.0.0.1' ? 'Local server' : 'Vamp server';
          onFound(DiscoveredServer(name: name, host: host, port: port));
          return;
        }
      }
    }

    final workerCount = math.min(concurrency, queue.length);
    await Future.wait(List.generate(workerCount, (_) => worker()));
  }

  Future<bool> _isVampServer(
    String host,
    int port,
    Duration timeout,
  ) async {
    Socket? socket;
    try {
      socket = await Socket.connect(host, port, timeout: timeout);
    } catch (_) {
      return false;
    } finally {
      socket?.destroy();
    }
    try {
      final response = await _dio.get<dynamic>(
        'http://$host:$port/health',
        options: Options(
          sendTimeout: timeout,
          receiveTimeout: timeout,
        ),
      );
      final data = _asMap(response.data);
      return data['status'] == 'ok' &&
          (data.containsKey('songs_count') || data.containsKey('queue_size'));
    } catch (_) {
      return false;
    }
  }

  static bool _isPrivateIpv4(String ip) {
    final parts = ip.split('.');
    if (parts.length != 4) return false;
    final octets = parts.map(int.tryParse).toList(growable: false);
    if (octets.any((o) => o == null || o < 0 || o > 255)) return false;
    final a = octets[0]!;
    final b = octets[1]!;
    if (a == 10) return true;
    if (a == 172 && b >= 16 && b <= 31) return true;
    if (a == 192 && b == 168) return true;
    return false;
  }

  static String? _subnetPrefix24(String ip) {
    final parts = ip.split('.');
    if (parts.length != 4) return null;
    return '${parts[0]}.${parts[1]}.${parts[2]}';
  }

  Future<void> _downloadAtomic(
    String url,
    String savePath, {
    void Function(int received, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final targetFile = File(savePath);
    if (!await targetFile.parent.exists()) {
      await targetFile.parent.create(recursive: true);
    }
    final tmpPath = '$savePath.part';
    final tmpFile = File(tmpPath);
    try {
      await _dio.download(
        url,
        tmpPath,
        onReceiveProgress: onProgress,
        cancelToken: cancelToken,
      );
      if (await targetFile.exists()) {
        await targetFile.delete();
      }
      await tmpFile.rename(savePath);
    } catch (_) {
      if (await tmpFile.exists()) {
        try {
          await tmpFile.delete();
        } catch (_) {}
      }
      rethrow;
    }
  }

  Future<List<int>?> _fetchOptionalBytes(String url) async {
    try {
      final response = await _dio.get<List<int>>(
        url,
        options: Options(responseType: ResponseType.bytes),
      );
      final bytes = response.data;
      if (bytes == null || bytes.isEmpty) return null;
      return bytes;
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) {
        return null;
      }
      rethrow;
    }
  }

  String _requireBaseUrl(String raw) {
    final normalized = normalizeBaseUrl(raw);
    if (normalized.isEmpty) {
      throw ArgumentError('Server base URL must not be empty.');
    }
    return normalized;
  }
}

Map<String, dynamic> _asMap(dynamic value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) {
    return value.map((k, v) => MapEntry(k.toString(), v));
  }
  return const {};
}

String? _asNullableString(dynamic value) {
  if (value == null) return null;
  final str = value.toString().trim();
  return str.isEmpty ? null : str;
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

double? _asNullableDouble(dynamic value) {
  if (value == null) return null;
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value);
  return null;
}
