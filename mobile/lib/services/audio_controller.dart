import 'dart:async';
import 'dart:io';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../audio/chord_synth.dart';
import '../models/app_settings.dart';
import '../music/chord_voicings.dart';

/// Audio playback engine with 60fps interpolated position updates, A-B looping,
/// pitch-preserving tempo control and synthesized chord voicing previews.
class ChordiAudioController {
  ChordiAudioController()
      : _songPlayer = AudioPlayer(),
        _previewPlayer = AudioPlayer() {
    _bindStreams();
    unawaited(_configureSession());
  }

  final AudioPlayer _songPlayer;
  final AudioPlayer _previewPlayer;

  final ValueNotifier<double> positionSeconds = ValueNotifier<double>(0.0);
  final ValueNotifier<double> durationSeconds = ValueNotifier<double>(0.0);
  final ValueNotifier<bool> isPlaying = ValueNotifier<bool>(false);
  final ValueNotifier<double> speed = ValueNotifier<double>(1.0);
  final ValueNotifier<int> latencyMs = ValueNotifier<int>(0);
  final ValueNotifier<double?> loopStart = ValueNotifier<double?>(null);
  final ValueNotifier<double?> loopEnd = ValueNotifier<double?>(null);
  final ValueNotifier<String?> errorMessage = ValueNotifier<String?>(null);
  final ValueNotifier<double> effectivePositionSecondsNotifier =
      ValueNotifier<double>(0.0);

  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration?>? _durationSub;
  StreamSubscription<PlayerState>? _stateSub;

  Timer? _ticker;
  final Stopwatch _anchorWatch = Stopwatch();
  double _anchorPosSec = 0.0;
  bool _loopSeeking = false;
  bool _disposed = false;

  int _previewCounter = 0;
  File? _lastPreviewFile;

  double get effectivePositionSeconds {
    final maxDur = durationSeconds.value > 0
        ? durationSeconds.value
        : double.infinity;
    final shifted = positionSeconds.value + latencyMs.value / 1000.0;
    if (maxDur.isFinite) {
      return shifted.clamp(0.0, maxDur);
    }
    return shifted < 0.0 ? 0.0 : shifted;
  }

  Future<void> _configureSession() async {
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.music());
    } catch (_) {
      // Ignore audio session configuration errors on unsupported platforms.
    }
  }

  void _bindStreams() {
    _positionSub = _songPlayer.positionStream.listen((pos) {
      if (_disposed) return;
      final sec = pos.inMicroseconds / 1e6;
      _anchorPosSec = sec;
      _anchorWatch.reset();
      if (isPlaying.value && !_anchorWatch.isRunning) {
        _anchorWatch.start();
      }
      _setPosition(sec);
    });

    _durationSub = _songPlayer.durationStream.listen((dur) {
      if (_disposed) return;
      durationSeconds.value = dur != null ? dur.inMicroseconds / 1e6 : 0.0;
      _syncEffectivePosition();
    });

    _stateSub = _songPlayer.playerStateStream.listen((state) {
      if (_disposed) return;
      final completed = state.processingState == ProcessingState.completed;
      if (completed) {
        final start = loopStart.value;
        final end = loopEnd.value;
        if (start != null && end != null && end > start) {
          unawaited(seekTo(start));
          return;
        }
        isPlaying.value = false;
        _stopTicker();
        return;
      }

      final playing = state.playing;
      if (isPlaying.value != playing) {
        isPlaying.value = playing;
      }
      if (playing) {
        _startTicker();
      } else {
        _stopTicker();
      }
    });
  }

  void _startTicker() {
    _anchorWatch.reset();
    _anchorWatch.start();
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(milliseconds: 16), (_) {
      if (_disposed || !isPlaying.value) return;
      final elapsedSec = _anchorWatch.elapsedMicroseconds / 1e6;
      var interpolated = _anchorPosSec + elapsedSec * speed.value;
      final maxDur = durationSeconds.value;
      if (maxDur > 0 && interpolated > maxDur) {
        interpolated = maxDur;
      }
      if (interpolated < 0) interpolated = 0;

      final start = loopStart.value;
      final end = loopEnd.value;
      if (!_loopSeeking &&
          start != null &&
          end != null &&
          end > start &&
          interpolated >= end) {
        _loopSeeking = true;
        unawaited(
          seekTo(start).whenComplete(() {
            _loopSeeking = false;
          }),
        );
        return;
      }

      _setPosition(interpolated);
    });
  }

  void _stopTicker() {
    _ticker?.cancel();
    _ticker = null;
    _anchorWatch.stop();
  }

  void _setPosition(double sec) {
    positionSeconds.value = sec < 0 ? 0.0 : sec;
    _syncEffectivePosition();
  }

  void _syncEffectivePosition() {
    effectivePositionSecondsNotifier.value = effectivePositionSeconds;
  }

  Future<void> loadFile(
    String audioPath, {
    double? initialSpeed,
    int? initialLatencyMs,
  }) async {
    errorMessage.value = null;
    _stopTicker();
    clearLoop();
    try {
      await _songPlayer.stop();
      final duration = await _songPlayer.setFilePath(audioPath);
      durationSeconds.value =
          duration != null ? duration.inMicroseconds / 1e6 : 0.0;
      _anchorPosSec = 0.0;
      _anchorWatch.reset();
      _setPosition(0.0);

      if (initialSpeed != null) {
        await setSpeed(initialSpeed);
      } else {
        await setSpeed(speed.value);
      }
      if (initialLatencyMs != null) {
        setLatencyMs(initialLatencyMs);
      }
    } catch (e) {
      errorMessage.value = 'Could not load audio file: $e';
    }
  }

  Future<void> play() async {
    errorMessage.value = null;
    try {
      await _songPlayer.play();
    } catch (e) {
      errorMessage.value = 'Playback failed: $e';
    }
  }

  Future<void> pause() async {
    try {
      await _songPlayer.pause();
    } catch (e) {
      errorMessage.value = 'Could not pause playback: $e';
    }
  }

  Future<void> togglePlayPause() async {
    if (isPlaying.value) {
      await pause();
    } else {
      await play();
    }
  }

  Future<void> seekTo(
    double seconds, {
    bool withPreRoll = false,
    double? bpm,
  }) async {
    var target = seconds;
    if (withPreRoll) {
      final safeBpm = (bpm != null && bpm > 0) ? bpm : 100.0;
      final oneBar = 4.0 * 60.0 / safeBpm;
      target -= oneBar;
    }
    final maxDur = durationSeconds.value;
    if (target < 0.0) target = 0.0;
    if (maxDur > 0 && target > maxDur) target = maxDur;

    _anchorPosSec = target;
    _anchorWatch.reset();
    if (isPlaying.value) {
      _anchorWatch.start();
    }
    _setPosition(target);

    try {
      await _songPlayer.seek(Duration(microseconds: (target * 1e6).round()));
    } catch (e) {
      errorMessage.value = 'Seek failed: $e';
    }
  }

  Future<void> skipBy(double deltaSeconds) async {
    await seekTo(positionSeconds.value + deltaSeconds);
  }

  Future<void> setSpeed(double newSpeed) async {
    final clamped = newSpeed.clamp(0.5, 1.5);
    speed.value = clamped;
    try {
      await _songPlayer.setSpeed(clamped);
    } catch (e) {
      errorMessage.value = 'Could not change speed: $e';
    }
    try {
      await _songPlayer.setPitch(1.0);
    } catch (_) {
      // Some platforms do not support explicit pitch override.
    }
  }

  void setLatencyMs(int ms) {
    latencyMs.value = ms.clamp(-500, 500);
    _syncEffectivePosition();
  }

  void setLoopRange(double? start, double? end) {
    if (start != null && end != null && end > start) {
      loopStart.value = start < 0 ? 0.0 : start;
      loopEnd.value = end;
    } else {
      clearLoop();
    }
  }

  void clearLoop() {
    loopStart.value = null;
    loopEnd.value = null;
  }

  Future<void> playChordVoicing(
    ChordVoicing voicing, {
    InstrumentType instrument = InstrumentType.guitar,
  }) async {
    try {
      final wavBytes = synthesizeChordWav(voicing, instrument: instrument);
      final tempDir = await getTemporaryDirectory();
      _previewCounter += 1;
      final file = File(
        p.join(tempDir.path, 'chordi_preview_$_previewCounter.wav'),
      );
      await file.writeAsBytes(wavBytes, flush: true);

      final previous = _lastPreviewFile;
      _lastPreviewFile = file;
      if (previous != null && previous.path != file.path) {
        unawaited(
          previous.delete().catchError((_) => previous),
        );
      }

      await _previewPlayer.stop();
      await _previewPlayer.setFilePath(file.path);
      await _previewPlayer.play();
    } catch (e) {
      errorMessage.value = 'Could not preview chord: $e';
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _stopTicker();
    await _positionSub?.cancel();
    await _durationSub?.cancel();
    await _stateSub?.cancel();

    final last = _lastPreviewFile;
    _lastPreviewFile = null;
    if (last != null) {
      try {
        if (await last.exists()) {
          await last.delete();
        }
      } catch (_) {}
    }

    await _songPlayer.dispose();
    await _previewPlayer.dispose();

    positionSeconds.dispose();
    durationSeconds.dispose();
    isPlaying.dispose();
    speed.dispose();
    latencyMs.dispose();
    loopStart.dispose();
    loopEnd.dispose();
    errorMessage.dispose();
    effectivePositionSecondsNotifier.dispose();
  }
}
