import 'dart:async';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../models/library_song.dart';
import '../services/laptop_api_service.dart';
import '../state/providers.dart';
import '../theme/app_theme.dart';

enum _AnalyzeMode { audioFile, url }

/// Upload audio/URLs for server analysis and sync completed songs to device.
class UploadScreen extends ConsumerStatefulWidget {
  const UploadScreen({
    super.key,
    required this.onOpenSong,
  });

  final ValueChanged<LibrarySong> onOpenSong;

  @override
  ConsumerState<UploadScreen> createState() => _UploadScreenState();
}

class _UploadScreenState extends ConsumerState<UploadScreen> {
  final TextEditingController _serverUrlController = TextEditingController();
  final TextEditingController _songUrlController = TextEditingController();
  final TextEditingController _titleController = TextEditingController();
  final TextEditingController _artistController = TextEditingController();

  bool _titleAutoFilled = false;
  bool _artistAutoFilled = false;
  bool _probingMetadata = false;

  bool _showInlineUrlEditor = false;
  bool _scanningLan = false;
  bool _lanScanDone = false;
  List<DiscoveredServer> _discoveredServers = const [];

  _AnalyzeMode _mode = _AnalyzeMode.audioFile;
  String? _selectedAudioPath;
  String? _selectedLyricsPath;
  String? _selectedLanguage; // null = Auto, 'en', 'hi'

  // Live job state
  bool _jobActive = false;
  String _jobStageLabel = '';
  int _jobPct = 0;
  String _jobMessage = '';
  String? _jobError;
  LibrarySong? _completedSong;
  String? _submittedLocalAudioPath;
  CancelToken? _jobCancelToken;
  StreamSubscription<AnalysisProgressEvent>? _sseSub;
  bool _sseTerminalReceived = false;

  // Remote server library state
  List<RemoteSongSummary> _remoteSongs = const [];
  bool _loadingRemoteSongs = false;
  String? _remoteSongsError;
  String? _lastLoadedBaseUrl;
  final Map<String, double?> _downloadProgress = {};
  final Map<String, String> _localVersionsBySlug = {};
  int _versionRefreshGen = 0;

  // Batch sync state
  bool _batchSyncing = false;
  int _batchTotal = 0;
  int _batchCompleted = 0;
  String _batchCurrentTitle = '';
  int _batchCurrentPct = 0;

  @override
  void initState() {
    super.initState();
    final baseUrl = ref.read(appSettingsProvider).laptopBaseUrl;
    _serverUrlController.text = baseUrl ?? '';
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final localSongs = ref.read(librarySongsProvider).valueOrNull;
      if (localSongs != null && localSongs.isNotEmpty) {
        unawaited(_refreshLocalVersions(localSongs));
      }
      final health = ref.read(serverHealthProvider).valueOrNull;
      if (health?.reachable == true && baseUrl != null && baseUrl.isNotEmpty) {
        _loadRemoteSongs(baseUrl);
      } else if (baseUrl == null || baseUrl.trim().isEmpty) {
        unawaited(_scanLan());
      }
    });
  }

  @override
  void dispose() {
    _cancelActiveJob(silent: true);
    _serverUrlController.dispose();
    _songUrlController.dispose();
    _titleController.dispose();
    _artistController.dispose();
    super.dispose();
  }

  Future<void> _scanLan() async {
    if (_scanningLan) return;
    setState(() {
      _scanningLan = true;
      _lanScanDone = false;
      _discoveredServers = const [];
    });
    final results = await ref.read(laptopApiServiceProvider).discoverServers();
    if (!mounted) return;
    setState(() {
      _scanningLan = false;
      _lanScanDone = true;
      _discoveredServers = results;
    });
    if (results.isEmpty) return;
    final currentUrl = ref.read(appSettingsProvider).laptopBaseUrl;
    final currentHealth = ref.read(serverHealthProvider).valueOrNull;
    final shouldApply = currentUrl == null ||
        currentUrl.trim().isEmpty ||
        currentHealth?.reachable != true;
    if (shouldApply) {
      await _applyServerUrl(results.first.baseUrl);
    }
  }

  Future<void> _applyServerUrl(String raw) async {
    final normalized = LaptopApiService.normalizeBaseUrl(raw);
    _serverUrlController.text = normalized;
    await ref
        .read(appSettingsProvider.notifier)
        .setLaptopBaseUrl(normalized.isEmpty ? null : normalized);
    await ref.read(serverHealthProvider.notifier).refresh();
    if (!mounted) return;
    setState(() {
      _showInlineUrlEditor = false;
    });
    final health = ref.read(serverHealthProvider).valueOrNull;
    if (health?.reachable == true && normalized.isNotEmpty) {
      await _loadRemoteSongs(normalized);
    }
  }

  Future<void> _refreshConnection() async {
    await ref.read(serverHealthProvider.notifier).refresh();
    if (!mounted) return;
    final baseUrl = ref.read(appSettingsProvider).laptopBaseUrl;
    final health = ref.read(serverHealthProvider).valueOrNull;
    if (health?.reachable == true && baseUrl != null && baseUrl.isNotEmpty) {
      await _loadRemoteSongs(baseUrl);
    }
  }

  Future<void> _loadRemoteSongs(String baseUrl) async {
    if (_loadingRemoteSongs) return;
    setState(() {
      _loadingRemoteSongs = true;
      _remoteSongsError = null;
      _lastLoadedBaseUrl = baseUrl;
    });
    try {
      final api = ref.read(laptopApiServiceProvider);
      final songs = await api.listSongs(baseUrl);
      if (!mounted) return;
      setState(() {
        _remoteSongs = songs;
        _loadingRemoteSongs = false;
      });
      final localSongs =
          ref.read(librarySongsProvider).valueOrNull ?? const <LibrarySong>[];
      await _refreshLocalVersions(localSongs);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _remoteSongsError = '$e';
        _loadingRemoteSongs = false;
      });
    }
  }

  static final RegExp _bracketTagPattern = RegExp(r'\[[^\]]*\]');
  static final RegExp _parenNoisePattern = RegExp(
    r'\(\s*(?:official\s*(?:music\s*)?(?:video|audio|lyric\s*video|visualizer)|lyrics?|lyric\s*video|visualizer|audio|video|hd|4k|hq|remastered(?:\s+\d{4})?|explicit|clean|mv)\s*\)',
    caseSensitive: false,
  );
  static final RegExp _multiWhitespace = RegExp(r'\s+');
  static final RegExp _edgeTrimPattern = RegExp(r'^[\s_-]+|[\s_-]+$');

  (String?, String) _parseFilenameMetadata(String filePath) {
    var cleaned = p.basenameWithoutExtension(filePath);
    cleaned = cleaned.replaceAll(_bracketTagPattern, ' ');
    cleaned = cleaned.replaceAll(_parenNoisePattern, ' ');
    cleaned = cleaned.replaceAll(_multiWhitespace, ' ').trim();
    cleaned = cleaned.replaceAll(_edgeTrimPattern, '');
    if (cleaned.isEmpty) return (null, '');

    final sepIndex = cleaned.indexOf(' - ');
    if (sepIndex > 0) {
      final artist = cleaned
          .substring(0, sepIndex)
          .replaceAll(_edgeTrimPattern, '')
          .trim();
      final title = cleaned
          .substring(sepIndex + 3)
          .replaceAll(_edgeTrimPattern, '')
          .trim();
      if (artist.isNotEmpty && title.isNotEmpty) {
        return (artist, title);
      }
      if (title.isNotEmpty) return (null, title);
    }
    return (null, cleaned);
  }

  void _applyDetectedMetadata({String? title, String? artist}) {
    final cleanTitle = title?.trim() ?? '';
    final cleanArtist = artist?.trim() ?? '';
    if (cleanTitle.isNotEmpty &&
        (_titleController.text.trim().isEmpty || _titleAutoFilled)) {
      _titleController.text = cleanTitle;
      _titleAutoFilled = true;
    }
    if (cleanArtist.isNotEmpty &&
        (_artistController.text.trim().isEmpty || _artistAutoFilled)) {
      _artistController.text = cleanArtist;
      _artistAutoFilled = true;
    }
  }

  Future<void> _probeUrlMetadata() async {
    final baseUrl = ref.read(appSettingsProvider).laptopBaseUrl;
    final url = _songUrlController.text.trim();
    if (baseUrl == null ||
        baseUrl.trim().isEmpty ||
        url.isEmpty ||
        _jobActive ||
        _probingMetadata) {
      return;
    }
    setState(() {
      _probingMetadata = true;
    });
    try {
      final api = ref.read(laptopApiServiceProvider);
      final meta = await api.probeMetadataUrl(baseUrl, url);
      if (!mounted) return;
      final detectedTitle = meta.title?.trim() ?? '';
      final detectedArtist = meta.artist?.trim() ?? '';
      _applyDetectedMetadata(title: detectedTitle, artist: detectedArtist);
      final String message;
      if (detectedTitle.isNotEmpty && detectedArtist.isNotEmpty) {
        message = 'Detected: $detectedTitle - $detectedArtist';
      } else if (detectedTitle.isNotEmpty) {
        message = 'Detected: $detectedTitle';
      } else if (detectedArtist.isNotEmpty) {
        message = 'Detected: $detectedArtist';
      } else {
        message = 'Could not detect song info';
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not detect song info')),
      );
    } finally {
      if (mounted) {
        setState(() {
          _probingMetadata = false;
        });
      }
    }
  }

  Future<void> _pickAudioFile() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const [
          'mp3',
          'm4a',
          'flac',
          'wav',
          'ogg',
          'webm',
          'opus',
        ],
      );
      final path = result?.files.single.path;
      if (path == null || path.isEmpty || !mounted) return;
      final (artist, title) = _parseFilenameMetadata(path);
      setState(() {
        _selectedAudioPath = path;
        _applyDetectedMetadata(title: title, artist: artist);
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Audio picker failed: $e')),
      );
    }
  }

  Future<void> _pickLyricsFile() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['txt'],
      );
      final path = result?.files.single.path;
      if (path == null || path.isEmpty || !mounted) return;
      setState(() {
        _selectedLyricsPath = path;
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Lyrics picker failed: $e')),
      );
    }
  }

  String _stageBadgeLabel(String stage) {
    final s = stage.toLowerCase();
    if (s.contains('upload')) return 'Uploading';
    if (s.contains('download')) return 'Downloading';
    if (s.contains('separat') || s.contains('stem') || s.contains('demucs')) {
      return 'Separating stems';
    }
    if (s.contains('beat')) return 'Beats';
    if (s.contains('chord')) return 'Chords';
    if (s.contains('lyric')) return 'Lyrics';
    if (s.contains('meta') || s.contains('enrich') || s.contains('art')) {
      return 'Album art';
    }
    if (s.contains('merg')) return 'Merging';
    if (s.contains('sav')) return 'Saving bundle';
    if (s == 'done') return 'Done';
    if (s == 'error') return 'Error';
    return stage.isEmpty ? 'Working' : stage;
  }

  Future<void> _startAnalyze() async {
    final baseUrl = ref.read(appSettingsProvider).laptopBaseUrl;
    if (baseUrl == null || baseUrl.trim().isEmpty) {
      setState(() {
        _showInlineUrlEditor = true;
        _jobError = 'Configure a server URL first.';
      });
      return;
    }

    final title = _titleController.text.trim();
    final artist = _artistController.text.trim();
    final isFile = _mode == _AnalyzeMode.audioFile;
    if (isFile && (_selectedAudioPath == null || _selectedAudioPath!.isEmpty)) {
      return;
    }
    if (!isFile && _songUrlController.text.trim().isEmpty) {
      return;
    }

    final cancelToken = CancelToken();
    setState(() {
      _jobActive = true;
      _jobCancelToken = cancelToken;
      _sseTerminalReceived = false;
      _jobStageLabel = isFile ? 'Uploading' : 'Downloading';
      _jobPct = 0;
      _jobMessage = isFile
          ? 'Sending audio to server...'
          : 'Submitting link to server...';
      _jobError = null;
      _completedSong = null;
      _submittedLocalAudioPath = isFile ? _selectedAudioPath : null;
    });

    final api = ref.read(laptopApiServiceProvider);
    try {
      final String jobId;
      if (isFile) {
        jobId = await api.submitAudioFile(
          baseUrl,
          audioPath: _selectedAudioPath!,
          lyricsPath: _selectedLyricsPath,
          title: title.isEmpty ? null : title,
          artist: artist.isEmpty ? null : artist,
          language: _selectedLanguage,
          cancelToken: cancelToken,
          onUploadProgress: (sent, total) {
            if (!mounted || total <= 0) return;
            final pct = ((sent / total) * 100).round().clamp(0, 100);
            setState(() {
              _jobStageLabel = 'Uploading';
              _jobPct = pct;
              _jobMessage = 'Uploading audio ($pct%)';
            });
          },
        );
      } else {
        jobId = await api.submitUrl(
          baseUrl,
          url: _songUrlController.text.trim(),
          title: title.isEmpty ? null : title,
          artist: artist.isEmpty ? null : artist,
          language: _selectedLanguage,
        );
      }

      if (!mounted || cancelToken.isCancelled) return;
      setState(() {
        _jobStageLabel = 'Queued on server';
        _jobPct = 0;
        _jobMessage = 'Analysis started on server. Waiting for progress...';
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Analysis started on server')),
      );

      final stream = api.watchJobEvents(
        baseUrl,
        jobId,
        cancelToken: cancelToken,
      );
      _sseSub = stream.listen(
        (event) async {
          if (!mounted) return;
          if (event.isError) {
            _sseTerminalReceived = true;
            setState(() {
              _jobActive = false;
              _jobStageLabel = 'Error';
              _jobError =
                  event.error ?? (event.message.isNotEmpty ? event.message : 'Analysis failed.');
              _jobMessage = event.message;
            });
            return;
          }

          setState(() {
            _jobStageLabel = _stageBadgeLabel(event.stage);
            _jobPct = event.pct;
            _jobMessage = event.message.isNotEmpty
                ? event.message
                : _stageBadgeLabel(event.stage);
          });

          if (event.isDone) {
            _sseTerminalReceived = true;
            await _finalizeCompletedJob(baseUrl, jobId, cancelToken);
          }
        },
        onError: (Object error) {
          if (!mounted || cancelToken.isCancelled) return;
          unawaited(_fallbackPollJob(baseUrl, jobId, cancelToken));
        },
        onDone: () {
          if (!mounted || cancelToken.isCancelled) return;
          if (_jobActive && !_sseTerminalReceived) {
            unawaited(_fallbackPollJob(baseUrl, jobId, cancelToken));
          }
        },
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e) || !mounted) return;
      setState(() {
        _jobActive = false;
        _jobStageLabel = 'Error';
        _jobError = e.message ?? 'Could not start analysis.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _jobActive = false;
        _jobStageLabel = 'Error';
        _jobError = '$e';
      });
    }
  }

  Future<void> _fallbackPollJob(
    String baseUrl,
    String jobId,
    CancelToken cancelToken,
  ) async {
    if (!mounted || cancelToken.isCancelled || !_jobActive) return;
    final api = ref.read(laptopApiServiceProvider);
    setState(() {
      _jobStageLabel = 'Waiting for server';
      _jobMessage = 'Progress stream interrupted. Checking job status...';
    });

    for (var attempt = 0; attempt < 120; attempt++) {
      if (!mounted || cancelToken.isCancelled || !_jobActive) return;
      try {
        await api.fetchJobBundle(baseUrl, jobId);
        if (!mounted || cancelToken.isCancelled) return;
        await _finalizeCompletedJob(baseUrl, jobId, cancelToken);
        return;
      } on DioException catch (e) {
        if (CancelToken.isCancel(e) || cancelToken.isCancelled || !mounted) return;
        final status = e.response?.statusCode;
        if (status == 404) {
          setState(() {
            _jobActive = false;
            _jobStageLabel = 'Error';
            _jobError = 'Job was not found on the server.';
          });
          return;
        }
        // 409 means the job is still running; keep polling.
      } catch (_) {
        // Transient network errors: keep polling until the job completes.
      }
      await Future<void>.delayed(const Duration(seconds: 3));
      if (!mounted || cancelToken.isCancelled || !_jobActive) return;
      setState(() {
        _jobMessage = 'Job still running on server. Checking status...';
      });
    }

    if (!mounted || cancelToken.isCancelled || !_jobActive) return;
    setState(() {
      _jobActive = false;
      _jobStageLabel = 'Error';
      _jobError =
          'Lost connection to server job. It may still be running on the server.';
    });
  }

  Future<void> _finalizeCompletedJob(
    String baseUrl,
    String jobId,
    CancelToken cancelToken,
  ) async {
    final api = ref.read(laptopApiServiceProvider);
    final libraryService = ref.read(localLibraryServiceProvider);
    final customRoot = ref.read(appSettingsProvider).customFolderPath;

    setState(() {
      _jobStageLabel = 'Saving bundle';
      _jobMessage = 'Fetching chart and saving locally...';
    });

    try {
      final bundle = await api.fetchJobBundle(baseUrl, jobId);
      List<int>? coverBytes;
      if (bundle.hasCover) {
        try {
          coverBytes = await api.fetchJobCover(baseUrl, jobId);
        } catch (_) {
          // Cover is optional.
        }
      }

      final localAudio = _submittedLocalAudioPath;
      final savedSong = await libraryService.saveBundle(
        slug: bundle.slug.isNotEmpty ? bundle.slug : jobId,
        songJson: bundle.song,
        sourceAudioPath: localAudio,
        audioFilename: bundle.audioFilename,
        coverBytes: coverBytes,
        customRootPath: customRoot,
        downloadAudio: (localAudio == null && bundle.hasAudio)
            ? (targetPath) => api.downloadJobAudio(
                  baseUrl,
                  jobId,
                  targetPath,
                  cancelToken: cancelToken,
                  onProgress: (received, total) {
                    if (!mounted || total <= 0) return;
                    final pct = ((received / total) * 100).round().clamp(0, 100);
                    setState(() {
                      _jobStageLabel = 'Saving bundle';
                      _jobPct = pct;
                      _jobMessage = 'Downloading audio ($pct%)';
                    });
                  },
                )
            : null,
      );

      await ref.read(librarySongsProvider.notifier).refresh();
      final savedVersion =
          await libraryService.computeBundleVersion(savedSong);
      if (!mounted) return;
      setState(() {
        if (savedVersion.isNotEmpty) {
          _localVersionsBySlug[savedSong.slug] = savedVersion;
        }
        _jobActive = false;
        _jobStageLabel = 'Done';
        _jobPct = 100;
        _jobMessage = 'Saved to ChordBook.';
        _completedSong = savedSong;
        _jobCancelToken = null;
        _sseSub = null;
      });
      await _loadRemoteSongs(baseUrl);
    } on DioException catch (e) {
      if (CancelToken.isCancel(e) || !mounted) return;
      setState(() {
        _jobActive = false;
        _jobStageLabel = 'Error';
        _jobError = 'Could not save bundle: ${e.message ?? e}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _jobActive = false;
        _jobStageLabel = 'Error';
        _jobError = 'Could not save bundle: $e';
      });
    }
  }

  void _cancelActiveJob({bool silent = false}) {
    _jobCancelToken?.cancel('Cancelled by user');
    _sseSub?.cancel();
    _jobCancelToken = null;
    _sseSub = null;
    _sseTerminalReceived = false;
    if (!silent && mounted) {
      setState(() {
        _jobActive = false;
        _jobStageLabel = '';
        _jobPct = 0;
        _jobMessage = '';
      });
    }
  }

  LibrarySong? _findLocalSong(
    List<LibrarySong> localSongs,
    String remoteSlug,
  ) {
    final sanitized =
        ref.read(localLibraryServiceProvider).sanitizeSlug(remoteSlug);
    for (final song in localSongs) {
      if (song.slug == remoteSlug || song.slug == sanitized) {
        return song;
      }
    }
    return null;
  }

  Future<void> _refreshLocalVersions(List<LibrarySong> localSongs) async {
    final gen = ++_versionRefreshGen;
    final libraryService = ref.read(localLibraryServiceProvider);
    final updated = <String, String>{};
    final neededSlugs = <String>{};
    for (final remote in _remoteSongs) {
      neededSlugs.add(remote.slug);
      neededSlugs.add(libraryService.sanitizeSlug(remote.slug));
    }

    for (final song in localSongs) {
      if (neededSlugs.isNotEmpty && !neededSlugs.contains(song.slug)) {
        continue;
      }
      final version = await libraryService.computeBundleVersion(song);
      if (!mounted || gen != _versionRefreshGen) return;
      if (version.isNotEmpty) {
        updated[song.slug] = version;
      }
    }

    if (!mounted || gen != _versionRefreshGen) return;
    var changed = false;
    for (final entry in updated.entries) {
      if (_localVersionsBySlug[entry.key] != entry.value) {
        changed = true;
        break;
      }
    }
    if (changed) {
      setState(() {
        _localVersionsBySlug.addAll(updated);
      });
    }
  }

  bool _isLocalOutdated(RemoteSongSummary remote, LibrarySong local) {
    final remoteVersion = remote.version?.trim() ?? '';
    final localVersion = _localVersionsBySlug[local.slug]?.trim() ?? '';
    if (remoteVersion.isNotEmpty && localVersion.isNotEmpty) {
      return remoteVersion != localVersion;
    }
    if (remote.updatedAt != null) {
      return remote.updatedAt!
          .isAfter(local.modifiedAt.add(const Duration(seconds: 1)));
    }
    return false;
  }

  Future<bool> _downloadRemoteSong(
    RemoteSongSummary summary, {
    bool isUpdate = false,
    bool silent = false,
  }) async {
    final baseUrl = ref.read(appSettingsProvider).laptopBaseUrl;
    if (baseUrl == null || baseUrl.trim().isEmpty) return false;

    setState(() {
      _downloadProgress[summary.slug] = 0.0;
      if (_batchSyncing) {
        _batchCurrentPct = 0;
      }
    });

    final api = ref.read(laptopApiServiceProvider);
    final libraryService = ref.read(localLibraryServiceProvider);
    final customRoot = ref.read(appSettingsProvider).customFolderPath;

    try {
      final songJson = await api.fetchSongJson(baseUrl, summary.slug);
      List<int>? coverBytes;
      if (summary.hasCover) {
        try {
          coverBytes = await api.fetchSongCover(baseUrl, summary.slug);
        } catch (_) {
          // Optional cover.
        }
      }

      final saved = await libraryService.saveBundle(
        slug: summary.slug,
        songJson: songJson,
        audioFilename: summary.audioFilename,
        coverBytes: coverBytes,
        customRootPath: customRoot,
        downloadAudio: summary.hasAudio
            ? (targetPath) => api.downloadSongAudio(
                  baseUrl,
                  summary.slug,
                  targetPath,
                  onProgress: (received, total) {
                    if (!mounted || total <= 0) return;
                    final frac = (received / total).clamp(0.0, 1.0);
                    setState(() {
                      _downloadProgress[summary.slug] = frac;
                      if (_batchSyncing) {
                        _batchCurrentPct = (frac * 100).round().clamp(0, 100);
                      }
                    });
                  },
                )
            : null,
      );

      final savedVersion = await libraryService.computeBundleVersion(saved);
      if (!silent) {
        await ref.read(librarySongsProvider.notifier).refresh();
      }
      if (!mounted) return true;
      setState(() {
        if (savedVersion.isNotEmpty) {
          _localVersionsBySlug[saved.slug] = savedVersion;
        }
        _downloadProgress.remove(summary.slug);
      });
      if (!silent) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              isUpdate
                  ? 'Updated "${saved.title}"'
                  : 'Downloaded "${saved.title}"',
            ),
            action: SnackBarAction(
              label: 'Open',
              onPressed: () => widget.onOpenSong(saved),
            ),
          ),
        );
      }
      return true;
    } catch (e) {
      if (!mounted) return false;
      setState(() {
        _downloadProgress.remove(summary.slug);
      });
      if (!silent) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Download failed: $e')),
        );
      }
      return false;
    }
  }

  Future<void> _downloadAllRemoteSongs(List<LibrarySong> localSongs) async {
    if (_batchSyncing) return;
    final baseUrl = ref.read(appSettingsProvider).laptopBaseUrl;
    if (baseUrl == null || baseUrl.trim().isEmpty) return;

    final targets = <(RemoteSongSummary, LibrarySong?)>[];
    for (final summary in _remoteSongs) {
      final localMatch = _findLocalSong(localSongs, summary.slug);
      if (localMatch == null || _isLocalOutdated(summary, localMatch)) {
        targets.add((summary, localMatch));
      }
    }

    if (targets.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('All songs are already up to date.')),
      );
      return;
    }

    setState(() {
      _batchSyncing = true;
      _batchTotal = targets.length;
      _batchCompleted = 0;
      _batchCurrentTitle = targets.first.$1.title;
      _batchCurrentPct = 0;
    });

    var newAdded = 0;
    var updated = 0;
    var failed = 0;

    for (final (summary, localMatch) in targets) {
      if (!mounted) break;
      setState(() {
        _batchCurrentTitle = summary.title;
        _batchCurrentPct = 0;
      });
      final ok = await _downloadRemoteSong(
        summary,
        isUpdate: localMatch != null,
        silent: true,
      );
      if (ok) {
        if (localMatch != null) {
          updated++;
        } else {
          newAdded++;
        }
      } else {
        failed++;
      }
      if (!mounted) break;
      setState(() {
        _batchCompleted++;
      });
    }

    await ref.read(librarySongsProvider.notifier).refresh();
    if (!mounted) return;
    setState(() {
      _batchSyncing = false;
      _batchTotal = 0;
      _batchCompleted = 0;
      _batchCurrentTitle = '';
      _batchCurrentPct = 0;
    });

    await _loadRemoteSongs(baseUrl);
    if (!mounted) return;

    final String message;
    if (newAdded == 0 && updated == 0 && failed == 0) {
      message = 'Everything is up to date';
    } else {
      final failSuffix = failed > 0 ? ', $failed failed' : '';
      message = 'Synced: $newAdded new, $updated updated$failSuffix';
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = VampColors.of(context);
    final baseUrl =
        ref.watch(appSettingsProvider.select((s) => s.laptopBaseUrl));
    final healthAsync = ref.watch(serverHealthProvider);
    final localSongs = ref.watch(librarySongsProvider).valueOrNull ?? const [];

    ref.listen<AsyncValue<ServerHealth>>(serverHealthProvider, (prev, next) {
      final url = ref.read(appSettingsProvider).laptopBaseUrl;
      final isReachable = next.valueOrNull?.reachable == true;
      final wasReachable = prev?.valueOrNull?.reachable == true;
      if (isReachable &&
          url != null &&
          url.isNotEmpty &&
          (!wasReachable || _lastLoadedBaseUrl != url)) {
        _loadRemoteSongs(url);
      }
    });

    ref.listen<AsyncValue<List<LibrarySong>>>(librarySongsProvider,
        (prev, next) {
      final songs = next.valueOrNull;
      if (songs != null && _remoteSongs.isNotEmpty) {
        unawaited(_refreshLocalVersions(songs));
      }
    });

    final hasUrl = baseUrl != null && baseUrl.trim().isNotEmpty;
    final reachable = healthAsync.valueOrNull?.reachable == true;
    final health = healthAsync.valueOrNull;

    final canAnalyze = !_jobActive &&
        hasUrl &&
        (_mode == _AnalyzeMode.audioFile
            ? (_selectedAudioPath != null && _selectedAudioPath!.isNotEmpty)
            : _songUrlController.text.trim().isNotEmpty);

    return Scaffold(
      backgroundColor: colors.canvas,
      body: SafeArea(
        child: RefreshIndicator(
          color: colors.accent,
          backgroundColor: colors.surface,
          onRefresh: _refreshConnection,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
            children: [
              Text(
                'Upload & Sync',
                style: TextStyle(
                  fontSize: 26,
                  fontWeight: FontWeight.w800,
                  color: colors.ink,
                  letterSpacing: -0.6,
                ),
              ),
              const SizedBox(height: 14),
              _buildConnectionCard(
                colors: colors,
                baseUrl: baseUrl,
                hasUrl: hasUrl,
                reachable: reachable,
                healthAsync: healthAsync,
                health: health,
              ),
              const SizedBox(height: 14),
              _buildAnalyzeCard(
                colors: colors,
                hasUrl: hasUrl,
                canAnalyze: canAnalyze,
              ),
              const SizedBox(height: 14),
              _buildSyncCard(
                colors: colors,
                hasUrl: hasUrl,
                reachable: reachable,
                localSongs: localSongs,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildConnectionCard({
    required VampColors colors,
    required String? baseUrl,
    required bool hasUrl,
    required bool reachable,
    required AsyncValue<ServerHealth> healthAsync,
    required ServerHealth? health,
  }) {
    final Color dotColor;
    final String statusLabel;
    if (healthAsync.isLoading) {
      dotColor = const Color(0xFFF59E0B);
      statusLabel = 'Checking...';
    } else if (reachable) {
      dotColor = const Color(0xFF22C55E);
      statusLabel = 'Online';
    } else if (hasUrl) {
      dotColor = const Color(0xFFF59E0B);
      statusLabel = 'Offline';
    } else {
      dotColor = const Color(0xFF64748B);
      statusLabel = 'Not configured';
    }

    return _CardShell(
      colors: colors,
      title: '1. Analysis Server',
      trailing: IconButton(
        tooltip: 'Refresh server status',
        onPressed: _refreshConnection,
        visualDensity: VisualDensity.compact,
        icon: Icon(Icons.refresh_rounded, size: 19, color: colors.muted),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  color: dotColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                statusLabel,
                style: vampMonoStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: colors.ink,
                ),
              ),
              if (reachable && health != null) ...[
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    '· ${health.songsCount} songs · ${health.queueSize} queued',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: vampMonoStyle(
                      fontSize: 11.5,
                      color: colors.muted,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 6),
          Text(
            hasUrl ? baseUrl! : 'No server URL set',
            style: vampMonoStyle(
              fontSize: 12,
              color: hasUrl ? colors.muted : colors.inactiveLyrics,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: _scanningLan ? null : _scanLan,
                icon: _scanningLan
                    ? SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: colors.accent,
                        ),
                      )
                    : const Icon(Icons.radar_rounded, size: 16),
                label: Text(_scanningLan ? 'Scanning...' : 'Scan LAN'),
                style: _outlinedButtonStyle(colors),
              ),
              OutlinedButton.icon(
                onPressed: () {
                  setState(() {
                    _showInlineUrlEditor = !_showInlineUrlEditor;
                    if (_showInlineUrlEditor) {
                      _serverUrlController.text = baseUrl ?? '';
                    }
                  });
                },
                icon: const Icon(Icons.edit_outlined, size: 16),
                label: const Text('Configure'),
                style: _outlinedButtonStyle(colors),
              ),
            ],
          ),
          if (_showInlineUrlEditor) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _serverUrlController,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    style: vampMonoStyle(fontSize: 12.5, color: colors.ink),
                    decoration: InputDecoration(
                      hintText: 'http://192.168.1.10:8765',
                      fillColor: colors.canvas,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                    onSubmitted: _applyServerUrl,
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () => _applyServerUrl(_serverUrlController.text),
                  style: _primaryButtonStyle(colors),
                  child: const Text('Apply'),
                ),
              ],
            ),
          ],
          if (_discoveredServers.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _discoveredServers.map((server) {
                final selected = baseUrl == server.baseUrl;
                return ActionChip(
                  avatar: Icon(
                    Icons.computer_rounded,
                    size: 14,
                    color: selected ? colors.accent : colors.muted,
                  ),
                  label: Text(
                    '${server.name} · ${server.host}:${server.port}',
                    style: vampMonoStyle(
                      fontSize: 11.5,
                      color: selected ? colors.accent : colors.ink,
                    ),
                  ),
                  backgroundColor:
                      selected ? colors.accentSoft : colors.canvas,
                  side: BorderSide(
                    color: selected ? colors.accent : colors.border,
                    width: 1,
                  ),
                  onPressed: () => _applyServerUrl(server.baseUrl),
                );
              }).toList(),
            ),
          ] else if (_lanScanDone && !_scanningLan) ...[
            const SizedBox(height: 8),
            Text(
              'No servers found on this network.',
              style: TextStyle(fontSize: 12, color: colors.muted),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildAnalyzeCard({
    required VampColors colors,
    required bool hasUrl,
    required bool canAnalyze,
  }) {
    final canDetectInfo = hasUrl &&
        !_jobActive &&
        !_probingMetadata &&
        _songUrlController.text.trim().isNotEmpty;
    return _CardShell(
      colors: colors,
      title: '2. Analyze New Song',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              color: colors.canvas,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: colors.border, width: 1),
            ),
            child: Row(
              children: [
                Expanded(
                  child: _SegmentButton(
                    colors: colors,
                    label: 'Audio File',
                    selected: _mode == _AnalyzeMode.audioFile,
                    onTap: () => setState(() => _mode = _AnalyzeMode.audioFile),
                  ),
                ),
                Expanded(
                  child: _SegmentButton(
                    colors: colors,
                    label: 'URL (YouTube / Spotify)',
                    selected: _mode == _AnalyzeMode.url,
                    onTap: () => setState(() => _mode = _AnalyzeMode.url),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          if (_mode == _AnalyzeMode.audioFile) ...[
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _jobActive ? null : _pickAudioFile,
                    icon: const Icon(Icons.audio_file_outlined, size: 17),
                    label: const Text('Choose audio'),
                    style: _outlinedButtonStyle(colors),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  onPressed: _jobActive ? null : _pickLyricsFile,
                  icon: const Icon(Icons.subtitles_outlined, size: 17),
                  label: const Text('Lyrics .txt'),
                  style: _outlinedButtonStyle(colors),
                ),
              ],
            ),
            if (_selectedAudioPath != null) ...[
              const SizedBox(height: 8),
              _SelectedFilePill(
                colors: colors,
                icon: Icons.music_note_rounded,
                label: p.basename(_selectedAudioPath!),
                onClear: _jobActive
                    ? null
                    : () => setState(() => _selectedAudioPath = null),
              ),
            ],
            if (_selectedLyricsPath != null) ...[
              const SizedBox(height: 6),
              _SelectedFilePill(
                colors: colors,
                icon: Icons.description_outlined,
                label: p.basename(_selectedLyricsPath!),
                onClear: _jobActive
                    ? null
                    : () => setState(() => _selectedLyricsPath = null),
              ),
            ],
          ] else ...[
            TextField(
              controller: _songUrlController,
              enabled: !_jobActive,
              keyboardType: TextInputType.url,
              autocorrect: false,
              style: vampMonoStyle(fontSize: 12.5, color: colors.ink),
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: 'Track URL',
                hintText: 'https://youtu.be/... or Spotify link',
                labelStyle: TextStyle(fontSize: 13, color: colors.muted),
                fillColor: colors.canvas,
              ),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: canDetectInfo ? _probeUrlMetadata : null,
                icon: _probingMetadata
                    ? SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: colors.accent,
                        ),
                      )
                    : const Icon(Icons.auto_fix_high_rounded, size: 16),
                label: Text(
                  _probingMetadata ? 'Detecting...' : 'Detect title & artist',
                ),
                style: _outlinedButtonStyle(colors),
              ),
            ),
          ],
          const SizedBox(height: 12),
          TextField(
            controller: _titleController,
            enabled: !_jobActive,
            style: TextStyle(fontSize: 13.5, color: colors.ink),
            onChanged: (_) => _titleAutoFilled = false,
            decoration: InputDecoration(
              labelText: 'Title (optional)',
              hintText: 'Override detected song title',
              labelStyle: TextStyle(fontSize: 13, color: colors.muted),
              fillColor: colors.canvas,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _artistController,
            enabled: !_jobActive,
            style: TextStyle(fontSize: 13.5, color: colors.ink),
            onChanged: (_) => _artistAutoFilled = false,
            decoration: InputDecoration(
              labelText: 'Artist (optional)',
              hintText: 'Override detected artist name',
              labelStyle: TextStyle(fontSize: 13, color: colors.muted),
              fillColor: colors.canvas,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Text(
                'Language',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: colors.muted,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _LanguageChip(
                      colors: colors,
                      label: 'Auto',
                      selected: _selectedLanguage == null,
                      onSelected: _jobActive
                          ? null
                          : () => setState(() => _selectedLanguage = null),
                    ),
                    _LanguageChip(
                      colors: colors,
                      label: 'English',
                      selected: _selectedLanguage == 'en',
                      onSelected: _jobActive
                          ? null
                          : () => setState(() => _selectedLanguage = 'en'),
                    ),
                    _LanguageChip(
                      colors: colors,
                      label: 'Hindi',
                      selected: _selectedLanguage == 'hi',
                      onSelected: _jobActive
                          ? null
                          : () => setState(() => _selectedLanguage = 'hi'),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: canAnalyze ? _startAnalyze : null,
              icon: Icon(
                _mode == _AnalyzeMode.audioFile
                    ? Icons.upload_rounded
                    : Icons.link_rounded,
                size: 18,
              ),
              label: Text(
                _mode == _AnalyzeMode.audioFile
                    ? 'Analyze on Server'
                    : 'Analyze URL',
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
              style: _primaryButtonStyle(colors),
            ),
          ),
          if (_jobActive || _jobError != null || _completedSong != null) ...[
            const SizedBox(height: 14),
            _buildProgressPanel(colors),
          ],
        ],
      ),
    );
  }

  Widget _buildProgressPanel(VampColors colors) {
    if (_jobError != null && !_jobActive) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xFFEF4444).withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: const Color(0xFFEF4444).withValues(alpha: 0.45),
            width: 1,
          ),
        ),
        child: Row(
          children: [
            const Icon(
              Icons.error_outline_rounded,
              size: 18,
              color: Color(0xFFEF4444),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _jobError!,
                style: TextStyle(fontSize: 12.5, color: colors.ink),
              ),
            ),
            TextButton(
              onPressed: () => setState(() => _jobError = null),
              child: Text(
                'Dismiss',
                style: TextStyle(color: colors.muted, fontSize: 12),
              ),
            ),
          ],
        ),
      );
    }

    if (_completedSong != null && !_jobActive) {
      final song = _completedSong!;
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xFF22C55E).withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: const Color(0xFF22C55E).withValues(alpha: 0.45),
            width: 1,
          ),
        ),
        child: Row(
          children: [
            const Icon(
              Icons.check_circle_outline_rounded,
              size: 19,
              color: Color(0xFF22C55E),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Ready in ChordBook',
                    style: vampMonoStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: const Color(0xFF22C55E),
                    ),
                  ),
                  Text(
                    song.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: colors.ink,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: () => widget.onOpenSong(song),
              style: _primaryButtonStyle(colors),
              child: const Text('Play now'),
            ),
          ],
        ),
      );
    }

    final pct = _jobPct.clamp(0, 100);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.canvas,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.border, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: colors.accentSoft,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: colors.accent.withValues(alpha: 0.45),
                    width: 1,
                  ),
                ),
                child: Text(
                  _jobStageLabel.isEmpty ? 'Working' : _jobStageLabel,
                  style: vampMonoStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: colors.accent,
                  ),
                ),
              ),
              const Spacer(),
              Text(
                '$pct%',
                style: vampMonoStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: colors.ink,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: pct > 0 ? pct / 100.0 : null,
              minHeight: 6,
              backgroundColor: colors.elevated,
              color: colors.accent,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  _jobMessage,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: colors.muted),
                ),
              ),
              const SizedBox(width: 8),
              TextButton(
                onPressed: _cancelActiveJob,
                style: TextButton.styleFrom(
                  foregroundColor: colors.muted,
                  minimumSize: const Size(0, 32),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                child: const Text('Cancel'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSyncCard({
    required VampColors colors,
    required bool hasUrl,
    required bool reachable,
    required List<LibrarySong> localSongs,
  }) {
    final baseUrl = ref.read(appSettingsProvider).laptopBaseUrl;

    return _CardShell(
      colors: colors,
      title: '3. Sync from Server Library',
      trailing: IconButton(
        tooltip: 'Reload server songs',
        onPressed: (hasUrl && reachable && !_loadingRemoteSongs)
            ? () => _loadRemoteSongs(baseUrl!)
            : null,
        visualDensity: VisualDensity.compact,
        icon: Icon(Icons.refresh_rounded, size: 19, color: colors.muted),
      ),
      child: _buildSyncContent(
        colors: colors,
        hasUrl: hasUrl,
        reachable: reachable,
        localSongs: localSongs,
      ),
    );
  }

  Widget _buildSyncContent({
    required VampColors colors,
    required bool hasUrl,
    required bool reachable,
    required List<LibrarySong> localSongs,
  }) {
    if (!hasUrl || !reachable) {
      return Text(
        'Connect to your server to browse and download songs.',
        style: TextStyle(fontSize: 13, color: colors.muted),
      );
    }

    if (_loadingRemoteSongs && _remoteSongs.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Center(
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: colors.accent,
          ),
        ),
      );
    }

    if (_remoteSongsError != null && _remoteSongs.isEmpty) {
      return Text(
        'Could not load server songs: $_remoteSongsError',
        style: TextStyle(fontSize: 12.5, color: colors.muted),
      );
    }

    if (_remoteSongs.isEmpty) {
      return Text(
        'No analyzed songs on server yet.',
        style: TextStyle(fontSize: 13, color: colors.muted),
      );
    }

    var newCount = 0;
    var updateCount = 0;
    for (final summary in _remoteSongs) {
      final localMatch = _findLocalSong(localSongs, summary.slug);
      if (localMatch == null) {
        newCount++;
      } else if (_isLocalOutdated(summary, localMatch)) {
        updateCount++;
      }
    }
    final pendingParts = <String>[
      if (newCount > 0) '$newCount new',
      if (updateCount > 0)
        '$updateCount ${updateCount == 1 ? 'update' : 'updates'}',
    ];
    final pendingSubtitle = pendingParts.isNotEmpty
        ? pendingParts.join(' · ')
        : 'All songs up to date';

    final batchOverallProgress = _batchTotal > 0
        ? ((_batchCompleted + _batchCurrentPct / 100.0) / _batchTotal)
            .clamp(0.0, 1.0)
        : 0.0;
    final currentIndex =
        _batchTotal > 0 ? (_batchCompleted + 1).clamp(1, _batchTotal) : 0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: colors.canvas,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: colors.border, width: 1),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${_remoteSongs.length} on server',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: colors.ink,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          pendingSubtitle,
                          style: vampMonoStyle(
                            fontSize: 11,
                            color: pendingParts.isNotEmpty
                                ? colors.accent
                                : colors.muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  FilledButton.icon(
                    onPressed: (reachable &&
                            _remoteSongs.isNotEmpty &&
                            !_batchSyncing)
                        ? () => _downloadAllRemoteSongs(localSongs)
                        : null,
                    icon: const Icon(
                      Icons.download_for_offline_rounded,
                      size: 16,
                    ),
                    label: Text(
                      _batchSyncing
                          ? 'Syncing $_batchCompleted/$_batchTotal...'
                          : 'Download all',
                    ),
                    style: _primaryButtonStyle(colors),
                  ),
                ],
              ),
              if (_batchSyncing) ...[
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: batchOverallProgress > 0
                        ? batchOverallProgress
                        : null,
                    minHeight: 5,
                    backgroundColor: colors.elevated,
                    color: colors.accent,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Syncing $currentIndex of $_batchTotal · $_batchCurrentTitle · $_batchCurrentPct%',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: vampMonoStyle(
                    fontSize: 11,
                    color: colors.muted,
                  ),
                ),
              ],
            ],
          ),
        ),
        ...List.generate(_remoteSongs.length, (i) {
          final summary = _remoteSongs[i];
          final localMatch = _findLocalSong(localSongs, summary.slug);
          final outdated =
              localMatch != null && _isLocalOutdated(summary, localMatch);
          final downloading = _downloadProgress.containsKey(summary.slug);
          final progress = _downloadProgress[summary.slug];

          final metaParts = <String>[
            if (summary.key != null && summary.key!.isNotEmpty) summary.key!,
            if (summary.bpm != null && summary.bpm! > 0)
              '${summary.bpm!.round()} BPM',
            if (summary.capo != null && summary.capo! > 0)
              'Capo ${summary.capo}',
          ];

          const amberColor = Color(0xFFF59E0B);

          return Column(
            children: [
              if (i > 0) Divider(height: 1, color: colors.border),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            summary.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: colors.ink,
                            ),
                          ),
                          if (summary.artist != null &&
                              summary.artist!.isNotEmpty) ...[
                            const SizedBox(height: 1),
                            Text(
                              summary.artist!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: colors.muted,
                              ),
                            ),
                          ],
                          if (metaParts.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              metaParts.join(' · '),
                              style: vampMonoStyle(
                                fontSize: 11,
                                color: colors.muted,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    if (downloading)
                      SizedBox(
                        width: 92,
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                value: (progress != null && progress > 0)
                                    ? progress
                                    : null,
                                color: colors.accent,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              progress != null
                                  ? '${(progress * 100).round()}%'
                                  : '...',
                              style: vampMonoStyle(
                                fontSize: 11.5,
                                color: colors.muted,
                              ),
                            ),
                          ],
                        ),
                      )
                    else if (localMatch == null)
                      OutlinedButton.icon(
                        onPressed: _batchSyncing
                            ? null
                            : () => _downloadRemoteSong(summary),
                        icon: const Icon(Icons.download_rounded, size: 15),
                        label: const Text('Download'),
                        style: _outlinedButtonStyle(colors),
                      )
                    else if (outdated)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          OutlinedButton.icon(
                            onPressed: _batchSyncing
                                ? null
                                : () => _downloadRemoteSong(
                                      summary,
                                      isUpdate: true,
                                    ),
                            icon: const Icon(
                              Icons.system_update_alt_rounded,
                              size: 14,
                            ),
                            label: const Text('Update'),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: amberColor,
                              backgroundColor:
                                  amberColor.withValues(alpha: 0.12),
                              disabledForegroundColor: colors.muted,
                              elevation: 0,
                              side: BorderSide(
                                color: amberColor.withValues(alpha: 0.55),
                                width: 1,
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 7,
                              ),
                              minimumSize: const Size(0, 32),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          TextButton(
                            onPressed: _batchSyncing
                                ? null
                                : () => widget.onOpenSong(localMatch),
                            style: TextButton.styleFrom(
                              foregroundColor: colors.accent,
                              minimumSize: const Size(0, 32),
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 6),
                            ),
                            child: const Text('Open'),
                          ),
                        ],
                      )
                    else
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFF22C55E)
                                  .withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: const Color(0xFF22C55E)
                                    .withValues(alpha: 0.45),
                                width: 1,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.check_rounded,
                                  size: 13,
                                  color: Color(0xFF22C55E),
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  'On device',
                                  style: vampMonoStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w700,
                                    color: const Color(0xFF22C55E),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 6),
                          TextButton(
                            onPressed: _batchSyncing
                                ? null
                                : () => widget.onOpenSong(localMatch),
                            style: TextButton.styleFrom(
                              foregroundColor: colors.accent,
                              minimumSize: const Size(0, 32),
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 8),
                            ),
                            child: const Text('Open'),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ],
          );
        }),
      ],
    );
  }

  ButtonStyle _primaryButtonStyle(VampColors colors) {
    return FilledButton.styleFrom(
      backgroundColor: colors.accent,
      foregroundColor: colors.onAccent,
      disabledBackgroundColor: colors.elevated,
      disabledForegroundColor: colors.muted,
      elevation: 0,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
    );
  }

  ButtonStyle _outlinedButtonStyle(VampColors colors) {
    return OutlinedButton.styleFrom(
      foregroundColor: colors.ink,
      backgroundColor: colors.canvas,
      disabledForegroundColor: colors.muted,
      elevation: 0,
      side: BorderSide(color: colors.border, width: 1),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      minimumSize: const Size(0, 36),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    );
  }
}

class _CardShell extends StatelessWidget {
  const _CardShell({
    required this.colors,
    required this.title,
    required this.child,
    this.trailing,
  });

  final VampColors colors;
  final String title;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.border, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: colors.ink,
                    letterSpacing: -0.2,
                  ),
                ),
              ),
              ?trailing,
            ],
          ),
          const SizedBox(height: 10),
          child,
        ],
      ),
    );
  }
}

class _SegmentButton extends StatelessWidget {
  const _SegmentButton({
    required this.colors,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final VampColors colors;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? colors.accent : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: selected ? colors.onAccent : colors.muted,
          ),
        ),
      ),
    );
  }
}

class _SelectedFilePill extends StatelessWidget {
  const _SelectedFilePill({
    required this.colors,
    required this.icon,
    required this.label,
    required this.onClear,
  });

  final VampColors colors;
  final IconData icon;
  final String label;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
      decoration: BoxDecoration(
        color: colors.canvas,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.border, width: 1),
      ),
      child: Row(
        children: [
          Icon(icon, size: 15, color: colors.accent),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: vampMonoStyle(fontSize: 12, color: colors.ink),
            ),
          ),
          IconButton(
            tooltip: 'Remove file',
            visualDensity: VisualDensity.compact,
            onPressed: onClear,
            icon: Icon(Icons.close_rounded, size: 16, color: colors.muted),
          ),
        ],
      ),
    );
  }
}

class _LanguageChip extends StatelessWidget {
  const _LanguageChip({
    required this.colors,
    required this.label,
    required this.selected,
    required this.onSelected,
  });

  final VampColors colors;
  final String label;
  final bool selected;
  final VoidCallback? onSelected;

  @override
  Widget build(BuildContext context) {
    return ChoiceChip(
      label: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          color: selected ? colors.accent : colors.ink,
        ),
      ),
      selected: selected,
      showCheckmark: false,
      backgroundColor: colors.canvas,
      selectedColor: colors.accentSoft,
      side: BorderSide(
        color: selected ? colors.accent : colors.border,
        width: 1,
      ),
      onSelected: onSelected == null ? null : (_) => onSelected!(),
    );
  }
}
