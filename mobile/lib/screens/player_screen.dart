import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../models/app_settings.dart';
import '../models/library_song.dart';
import '../models/song_chart.dart';
import '../models/song_overrides.dart';
import '../music/chord_parser.dart';
import '../music/chord_voicings.dart';
import '../music/strumming_patterns.dart';
import '../services/audio_controller.dart';
import '../state/providers.dart';
import '../theme/app_theme.dart';
import '../widgets/chord_inspector_sheet.dart';
import '../widgets/chord_timeline_rail.dart';
import '../widgets/fretboard_painter.dart';
import '../widgets/telemetry_sheets.dart';

enum _ChordViewMode {
  split,
  allChords,
  fullscreen;

  _ChordViewMode get next => switch (this) {
        _ChordViewMode.split => _ChordViewMode.allChords,
        _ChordViewMode.allChords => _ChordViewMode.fullscreen,
        _ChordViewMode.fullscreen => _ChordViewMode.split,
      };

  IconData get icon => switch (this) {
        _ChordViewMode.split => Icons.view_carousel_outlined,
        _ChordViewMode.allChords => Icons.fullscreen_rounded,
        _ChordViewMode.fullscreen => Icons.view_agenda_outlined,
      };

  String get tooltip => switch (this) {
        _ChordViewMode.split => 'Show all chords',
        _ChordViewMode.allChords => 'Fullscreen chords',
        _ChordViewMode.fullscreen => 'Split chord dock',
      };
}

class _UniqueChordEntry {
  const _UniqueChordEntry({
    required this.displayLabel,
    required this.transposedHarte,
    required this.eventId,
  });

  final String displayLabel;
  final String transposedHarte;
  final int eventId;
}

class _TogglePlayPauseIntent extends Intent {
  const _TogglePlayPauseIntent();
}

class _WordChordAnchor {
  const _WordChordAnchor({
    required this.chordId,
    required this.start,
    required this.order,
    required this.badgeWidth,
  });

  final int chordId;
  final double start;
  final int order;
  final double badgeWidth;
}

class PlayerScreen extends ConsumerStatefulWidget {
  const PlayerScreen({
    super.key,
    required this.song,
    this.audioController,
  });

  final LibrarySong song;
  final VampAudioController? audioController;

  @override
  ConsumerState<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends ConsumerState<PlayerScreen> {
  static const List<double> _speedCycle = [0.50, 0.75, 0.85, 1.00, 1.25];

  late final VampAudioController _audio;
  late final bool _ownsAudioController;
  late final ScrollController _scrollController;

  SongChart? _chart;
  Map<int, ChordEvent> _chordById = const {};
  List<GlobalKey> _lineKeys = const [];
  int _beatsPerBar = 4;
  bool _hasNativeScript = false;
  bool _loading = true;
  String? _loadError;

  late SongOverrides _overrides;
  int? _activeChordId;
  int? _activeLineIndex;
  String? _activeWordKey;

  bool _autoScroll = true;
  bool _showStrummingBar = false;
  _ChordViewMode _chordViewMode = _ChordViewMode.split;

  // A-B loop state (mirrors _audio.loopStart / loopEnd plus pending A marker).
  double? _pendingLoopA;
  double? _loopStart;
  double? _loopEnd;

  @override
  void initState() {
    super.initState();
    _overrides = widget.song.overrides;
    _scrollController = ScrollController();

    _ownsAudioController = widget.audioController == null;
    _audio = widget.audioController ?? VampAudioController();

    final settings = ref.read(appSettingsProvider);
    final initialLatencyMs = _overrides.latencyMs != 0
        ? _overrides.latencyMs
        : settings.defaultLatencyMs;
    _audio.setLatencyMs(initialLatencyMs);

    _audio.effectivePositionSecondsNotifier.addListener(_onPositionChanged);
    _audio.loopStart.addListener(_onLoopChanged);
    _audio.loopEnd.addListener(_onLoopChanged);

    unawaited(_setWakelock(true));
    unawaited(_initializePlayer(initialLatencyMs));
  }

  @override
  void dispose() {
    _audio.effectivePositionSecondsNotifier.removeListener(_onPositionChanged);
    _audio.loopStart.removeListener(_onLoopChanged);
    _audio.loopEnd.removeListener(_onLoopChanged);
    _scrollController.dispose();
    unawaited(_setWakelock(false));
    if (_ownsAudioController) {
      unawaited(_audio.dispose());
    }
    super.dispose();
  }

  Future<void> _setWakelock(bool enable) async {
    try {
      if (enable) {
        await WakelockPlus.enable();
      } else {
        await WakelockPlus.disable();
      }
    } catch (_) {
      // Ignore wakelock errors on unsupported or headless environments.
    }
  }

  Future<void> _initializePlayer(int initialLatencyMs) async {
    await _loadChart();
    if (!mounted) return;

    if (widget.song.hasAudio) {
      await _audio.loadFile(
        widget.song.audioPath!,
        initialSpeed: _overrides.speed,
        initialLatencyMs: initialLatencyMs,
      );
    } else {
      _audio.speed.value = _overrides.speed.clamp(0.5, 1.5);
    }

    if (!mounted) return;
    _onPositionChanged();
    await _recordLastPlayed();
  }

  Future<void> _loadChart({bool showSpinner = false}) async {
    if (showSpinner && mounted) {
      setState(() {
        _loading = true;
        _loadError = null;
      });
    }
    try {
      final chart = await ref
          .read(localLibraryServiceProvider)
          .loadChart(widget.song.chartPath);
      if (!mounted) return;
      final lineKeys = List<GlobalKey>.generate(
        chart.lines.length,
        (_) => GlobalKey(),
      );
      final hasNative =
          chart.lines.any((l) => (l.textNative ?? '').trim().isNotEmpty);
      final beatsPerBar = _inferBeatsPerBar(chart.beats, chart.downbeats);

      setState(() {
        _chart = chart;
        _chordById = chart.chordById;
        _lineKeys = lineKeys;
        _beatsPerBar = beatsPerBar;
        _hasNativeScript = hasNative;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = 'Could not load chart: $e';
      });
    }
  }

  Future<void> _recordLastPlayed() async {
    try {
      final songs = ref.read(librarySongsProvider).valueOrNull;
      if (songs == null || !mounted) return;
      final exists = songs.any((s) => s.slug == widget.song.slug);
      if (!exists) return;

      final next = _overrides.copyWith(lastPlayedAt: DateTime.now().toUtc());
      _overrides = next;
      await ref
          .read(librarySongsProvider.notifier)
          .updateOverrides(widget.song.slug, next);
    } catch (_) {
      // Ignore persistence failures on ephemeral test setups.
    }
  }

  Future<void> _saveOverrides(SongOverrides next) async {
    if (mounted) {
      setState(() => _overrides = next);
    } else {
      _overrides = next;
    }
    try {
      await ref
          .read(librarySongsProvider.notifier)
          .updateOverrides(widget.song.slug, next);
    } catch (_) {
      // Keep local override active even if persistence fails.
    }
  }

  int _inferBeatsPerBar(List<double> beats, List<double> downbeats) {
    if (downbeats.length < 2 || beats.length < 2) return 4;
    final counts = <int>[];
    var bIdx = 0;
    for (var i = 0; i < downbeats.length - 1; i++) {
      final start = downbeats[i] - 0.04;
      final end = downbeats[i + 1] - 0.04;
      while (bIdx < beats.length && beats[bIdx] < start) {
        bIdx++;
      }
      var count = 0;
      var scan = bIdx;
      while (scan < beats.length && beats[scan] < end) {
        count++;
        scan++;
      }
      bIdx = scan;
      if (count >= 2 && count <= 12) {
        counts.add(count);
      }
    }
    if (counts.isEmpty) return 4;
    counts.sort();
    final median = counts[counts.length ~/ 2];
    return median.clamp(2, 12);
  }

  // ===========================================================================
  // LIGHTWEIGHT PLAYBACK SYNC (ONLY REBUILDS ON DISCRETE TRANSITIONS)
  // ===========================================================================

  void _onLoopChanged() {
    if (!mounted) return;
    final nextStart = _audio.loopStart.value;
    final nextEnd = _audio.loopEnd.value;
    if (nextStart != _loopStart || nextEnd != _loopEnd) {
      setState(() {
        _loopStart = nextStart;
        _loopEnd = nextEnd;
        if (nextStart != null && nextEnd != null && nextEnd > nextStart) {
          _pendingLoopA = null;
        }
      });
    }
  }

  void _onPositionChanged() {
    final chart = _chart;
    if (chart == null || !mounted) return;

    final t = _audio.effectivePositionSecondsNotifier.value;
    final nextChord = chart.chordAt(t);
    final nextChordId = nextChord?.id;
    final nextLineIndex = _findActiveLineIndex(chart.lines, t);
    final nextWordKey = nextLineIndex != null
        ? _findActiveWordKey(chart.lines[nextLineIndex], nextLineIndex, t)
        : null;

    if (nextChordId == _activeChordId &&
        nextLineIndex == _activeLineIndex &&
        nextWordKey == _activeWordKey) {
      return;
    }

    final lineChanged = nextLineIndex != _activeLineIndex;
    setState(() {
      _activeChordId = nextChordId;
      _activeLineIndex = nextLineIndex;
      _activeWordKey = nextWordKey;
    });

    if (lineChanged &&
        _autoScroll &&
        nextLineIndex != null &&
        _chordViewMode != _ChordViewMode.fullscreen) {
      _scrollToLine(nextLineIndex);
    }
  }

  int? _findActiveLineIndex(List<ChartLine> lines, double t) {
    if (lines.isEmpty) return null;
    var lo = 0;
    var hi = lines.length - 1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      final line = lines[mid];
      if (t < line.start) {
        hi = mid - 1;
      } else if (t >= line.end) {
        lo = mid + 1;
      } else {
        return mid;
      }
    }
    return null;
  }

  String? _findActiveWordKey(ChartLine line, int lineIndex, double t) {
    final words = line.words;
    for (var i = 0; i < words.length; i++) {
      final w = words[i];
      if (t >= w.start && t < w.end) {
        return '$lineIndex:$i';
      }
    }
    return null;
  }

  void _scrollToLine(int index) {
    if (index < 0 || index >= _lineKeys.length) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx = _lineKeys[index].currentContext;
      if (ctx == null) return;
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.34,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      );
    });
  }

  // ===========================================================================
  // CHORD TRANSFORMATION PIPELINE
  // ===========================================================================

  int get _effectiveCapo =>
      _overrides.capo ?? (_chart?.capo ?? widget.song.suggestedCapo);

  int get _effectiveTranspose => _overrides.transpose;

  int get _totalShift => _effectiveTranspose - _effectiveCapo;

  bool _isNoChord(String harte) {
    final trimmed = harte.trim();
    return trimmed.isEmpty ||
        trimmed == 'N' ||
        trimmed == 'X' ||
        trimmed == '-';
  }

  bool _useFlatsForChart(SongChart chart) {
    final shiftedKey = transposeKeyLabel(chart.key, _totalShift);
    if (shiftedKey != chart.key) {
      final parts = shiftedKey.split(RegExp(r'\s+'));
      final parsed = parseChordLabel(parts.first);
      if (parsed != null) {
        final isMinor = parts.length > 1 && parts[1].toLowerCase() == 'minor';
        return keyPrefersFlats(parsed.rootPc, isMinor: isMinor);
      }
    }
    return chart.useFlats;
  }

  String _effectiveHarteForEvent(ChordEvent event) {
    return _overrides.resolveChordLabel(event.id, event.chord);
  }

  String _effectiveHarteForRef(ChordRef ref) {
    final event = _chordById[ref.chordId];
    final original = event?.chord ?? ref.chord;
    return _overrides.resolveChordLabel(ref.chordId, original);
  }

  String _transposedHarte(
    String effectiveHarte, {
    required bool simplify,
    required bool useFlats,
  }) {
    if (_isNoChord(effectiveHarte)) return effectiveHarte;
    final parsed = parseChordLabel(effectiveHarte);
    if (parsed == null) return effectiveHarte;
    final shifted = parsed.transpose(_totalShift);
    final finalChord = simplify
        ? ParsedChord(
            rootPc: shifted.rootPc,
            quality: simplifyQuality(shifted.quality),
          )
        : shifted;
    return finalChord.toHarteString(useFlats: useFlats);
  }

  String _displayChord(
    String effectiveHarte, {
    required bool simplify,
    required bool useFlats,
  }) {
    if (_isNoChord(effectiveHarte)) return '-';
    return formatChord(
      effectiveHarte,
      transpose: _totalShift,
      useFlats: useFlats,
      simplify: simplify,
    );
  }

  ChordVoicing? _primaryVoicing(
    String transposedHarte,
    InstrumentType instrument,
  ) {
    if (_isNoChord(transposedHarte)) return null;
    final list = getChordVoicings(
      transposedHarte,
      instrument: instrument,
      maxVoicings: 1,
    );
    return list.isEmpty ? null : list.first;
  }

  ChordEvent? _resolveDockChordEvent(SongChart chart) {
    if (_activeChordId != null) {
      final active = _chordById[_activeChordId!];
      if (active != null) return active;
    }
    for (final c in chart.chords) {
      final harte = _effectiveHarteForEvent(c);
      if (!_isNoChord(harte)) return c;
    }
    return chart.chords.isNotEmpty ? chart.chords.first : null;
  }

  ChordEvent? _resolveNextChordEvent(SongChart chart, ChordEvent? current) {
    if (chart.chords.isEmpty) return null;
    if (current == null) return null;
    var foundCurrent = false;
    for (final c in chart.chords) {
      if (c.id == current.id) {
        foundCurrent = true;
        continue;
      }
      if (foundCurrent && !_isNoChord(_effectiveHarteForEvent(c))) {
        return c;
      }
    }
    return null;
  }

  List<_UniqueChordEntry> _collectUniqueChords(
    SongChart chart, {
    required bool simplify,
    required bool useFlats,
  }) {
    final seen = <String>{};
    final result = <_UniqueChordEntry>[];
    for (final event in chart.chords) {
      final effective = _effectiveHarteForEvent(event);
      if (_isNoChord(effective)) continue;
      final display = _displayChord(
        effective,
        simplify: simplify,
        useFlats: useFlats,
      );
      if (seen.add(display)) {
        result.add(
          _UniqueChordEntry(
            displayLabel: display,
            transposedHarte: _transposedHarte(
              effective,
              simplify: simplify,
              useFlats: useFlats,
            ),
            eventId: event.id,
          ),
        );
      }
    }
    return result;
  }

  // ===========================================================================
  // USER ACTIONS & SHEETS
  // ===========================================================================

  Future<void> _seekWithPreRoll(double seconds) async {
    final settings = ref.read(appSettingsProvider);
    final bpm = _chart?.bpm ?? widget.song.bpm;
    await _audio.seekTo(
      seconds,
      withPreRoll: settings.preRollEnabled,
      bpm: bpm,
    );
  }

  void _toggleFavorite() {
    unawaited(_saveOverrides(_overrides.copyWith(favorite: !_overrides.favorite)));
  }

  void _cycleSpeed() {
    final current = _overrides.speed;
    var next = _speedCycle.first;
    for (var i = 0; i < _speedCycle.length; i++) {
      if ((_speedCycle[i] - current).abs() < 0.02) {
        next = _speedCycle[(i + 1) % _speedCycle.length];
        break;
      }
      if (_speedCycle[i] > current + 0.02) {
        next = _speedCycle[i];
        break;
      }
    }
    _applySpeed(next);
  }

  void _applySpeed(double nextSpeed) {
    final clamped = nextSpeed.clamp(0.50, 1.50);
    if (widget.song.hasAudio) {
      unawaited(_audio.setSpeed(clamped));
    } else {
      _audio.speed.value = clamped;
    }
    unawaited(_saveOverrides(_overrides.copyWith(speed: clamped)));
  }

  void _handleLineLongPress(ChartLine line) {
    if (_loopStart != null && _loopEnd != null) {
      // Restart loop selection with new A point.
      _audio.clearLoop();
      setState(() {
        _pendingLoopA = line.start;
      });
      return;
    }
    if (_pendingLoopA == null) {
      setState(() {
        _pendingLoopA = line.start;
      });
      return;
    }
    var a = _pendingLoopA!;
    var b = line.end;
    if (b <= a) {
      a = line.start;
      b = math.max(_pendingLoopA!, line.end);
      if (b <= a) {
        b = a + 2.0;
      }
    }
    setState(() {
      _pendingLoopA = null;
    });
    _audio.setLoopRange(a, b);
  }

  void _handleTransportLoopButton() {
    if (_loopStart != null && _loopEnd != null) {
      _clearLoop();
      return;
    }
    final now = _audio.effectivePositionSeconds;
    if (_pendingLoopA == null) {
      setState(() {
        _pendingLoopA = now;
      });
      return;
    }
    var a = _pendingLoopA!;
    var b = now;
    if (b < a) {
      final tmp = a;
      a = b;
      b = tmp;
    }
    if ((b - a) < 0.5) {
      final maxDur = _effectiveDuration();
      b = maxDur > 0 ? math.min(maxDur, a + 4.0) : a + 4.0;
    }
    setState(() {
      _pendingLoopA = null;
    });
    _audio.setLoopRange(a, b);
  }

  void _clearLoop() {
    setState(() {
      _pendingLoopA = null;
    });
    _audio.clearLoop();
  }

  void _openChordInspector({
    required String displayLabel,
    required String transposedHarte,
  }) {
    if (_isNoChord(transposedHarte)) return;
    final settings = ref.read(appSettingsProvider);
    showChordInspectorSheet(
      context,
      displayLabel: displayLabel,
      harteLabel: transposedHarte,
      instrument: settings.instrument,
      leftHanded: settings.leftHanded,
      onPlayVoicing: (voicing) => _audio.playChordVoicing(
        voicing,
        instrument: settings.instrument,
      ),
    );
  }

  void _openChordFixer(int chordId, String fallbackHarte) {
    final chart = _chart;
    if (chart == null) return;
    final event = _chordById[chordId];
    final originalHarte = event?.chord ?? fallbackHarte;
    final currentHarte = _overrides.resolveChordLabel(chordId, originalHarte);
    final hasOverride = _overrides.chordOverrides.containsKey(chordId.toString());
    final useFlats = _useFlatsForChart(chart);
    final originalDisplay = formatChord(originalHarte, useFlats: useFlats);

    showChordFixerSheet(
      context,
      originalDisplay: originalDisplay,
      currentHarte: currentHarte,
      hasOverride: hasOverride,
      onSaveHarte: (newHarte) {
        final nextMap = Map<String, String>.from(_overrides.chordOverrides);
        if (newHarte == null) {
          nextMap.remove(chordId.toString());
        } else {
          nextMap[chordId.toString()] = newHarte;
        }
        unawaited(_saveOverrides(_overrides.copyWith(chordOverrides: nextMap)));
      },
    );
  }

  void _openKeySectionsSheet() {
    final chart = _chart;
    if (chart == null) return;
    showKeySectionsSheet(
      context,
      sections: chart.keySections,
      totalShift: _totalShift,
      onJumpToTime: (t) => unawaited(_seekWithPreRoll(t)),
    );
  }

  void _openCapoTransposeSheet() {
    final chart = _chart;
    final originalKey = chart?.key ?? widget.song.keyLabel;
    final suggestedCapo = chart?.capo ?? widget.song.suggestedCapo;
    showCapoTransposeSheet(
      context,
      capo: _effectiveCapo,
      suggestedCapo: suggestedCapo,
      transpose: _effectiveTranspose,
      originalKey: originalKey,
      onChanged: (capo, transpose) {
        unawaited(
          _saveOverrides(
            _overrides.copyWith(capo: capo, transpose: transpose),
          ),
        );
      },
    );
  }

  void _openSpeedSheet() {
    showSpeedSheet(
      context,
      speed: _overrides.speed,
      onChanged: _applySpeed,
    );
  }

  void _openStrummingSheet() {
    final chart = _chart;
    final suggested = suggestPatternFor(chart?.bpm ?? widget.song.bpm, _beatsPerBar);
    final selected = _overrides.strummingPattern != null
        ? findStrummingPattern(_overrides.strummingPattern)
        : suggested;
    showStrummingSheet(
      context,
      selected: selected,
      suggested: suggested,
      onSelected: (pattern) {
        unawaited(
          _saveOverrides(
            _overrides.copyWith(strummingPattern: pattern.id),
          ),
        );
      },
    );
  }

  void _openPlayerOptionsSheet() {
    final settings = ref.read(appSettingsProvider);
    final currentLatency = _overrides.latencyMs != 0
        ? _overrides.latencyMs
        : settings.defaultLatencyMs;
    showPlayerOptionsSheet(
      context,
      latencyMs: currentLatency,
      simplifiedChords: settings.simplifiedChords,
      leftHanded: settings.leftHanded,
      instrument: settings.instrument,
      preRollEnabled: settings.preRollEnabled,
      autoScroll: _autoScroll,
      showNativeScript: settings.showNativeScript,
      hasNativeScript: _hasNativeScript,
      onLatencyChanged: (ms) {
        _audio.setLatencyMs(ms);
        unawaited(_saveOverrides(_overrides.copyWith(latencyMs: ms)));
      },
      onSimplifiedChanged: (v) {
        unawaited(ref.read(appSettingsProvider.notifier).setSimplifiedChords(v));
      },
      onLeftHandedChanged: (v) {
        unawaited(ref.read(appSettingsProvider.notifier).setLeftHanded(v));
      },
      onInstrumentChanged: (inst) {
        unawaited(ref.read(appSettingsProvider.notifier).setInstrument(inst));
      },
      onPreRollChanged: (v) {
        unawaited(ref.read(appSettingsProvider.notifier).setPreRollEnabled(v));
      },
      onAutoScrollChanged: (v) {
        if (mounted) setState(() => _autoScroll = v);
      },
      onNativeScriptChanged: (v) {
        unawaited(ref.read(appSettingsProvider.notifier).setShowNativeScript(v));
      },
    );
  }

  double _effectiveDuration() {
    final audioDur = _audio.durationSeconds.value;
    if (audioDur > 0) return audioDur;
    final chartDur = _chart?.durationSeconds ?? 0.0;
    if (chartDur > 0) return chartDur;
    return widget.song.durationHint ?? 0.0;
  }

  String _formatClock(double seconds) {
    final total = seconds.isFinite && seconds > 0 ? seconds.floor() : 0;
    final mins = total ~/ 60;
    final secs = total % 60;
    return '$mins:${secs.toString().padLeft(2, '0')}';
  }

  // ===========================================================================
  // BUILD
  // ===========================================================================

  @override
  Widget build(BuildContext context) {
    final colors = VampColors.of(context);
    final settings = ref.watch(appSettingsProvider);
    final chart = _chart;

    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.space): _TogglePlayPauseIntent(),
      },
      child: Actions(
        actions: {
          _TogglePlayPauseIntent: CallbackAction<_TogglePlayPauseIntent>(
            onInvoke: (_) {
              if (widget.song.hasAudio) {
                unawaited(_audio.togglePlayPause());
              }
              return null;
            },
          ),
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            backgroundColor: colors.canvas,
            body: SafeArea(
              bottom: false,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildTopBar(colors),
                  if (_loading)
                    Expanded(
                      child: Center(
                        child: CircularProgressIndicator(
                          strokeWidth: 2.2,
                          color: colors.accent,
                        ),
                      ),
                    )
                  else if (_loadError != null || chart == null)
                    Expanded(child: _buildErrorState(colors))
                  else
                    Expanded(
                      child: _buildPlayerBody(colors, settings, chart),
                    ),
                  _buildTransportBar(colors, chart),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTopBar(VampColors colors) {
    final title = _chart?.title ?? widget.song.title;
    final artist = _chart?.artist ?? widget.song.artist;
    final bpmVal = _chart?.bpm ?? widget.song.bpm;
    final bpmLabel = bpmVal != null && bpmVal > 0
        ? '${bpmVal.round()} BPM'
        : '-- BPM';
    final meterLabel = '$_beatsPerBar/4';
    final subtitleParts = <String>[
      if (artist != null && artist.trim().isNotEmpty) artist.trim(),
      bpmLabel,
      meterLabel,
    ];
    final subtitle = subtitleParts.join(' · ');
    final isFav = _overrides.favorite;

    return Container(
      height: 54,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Back',
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(Icons.arrow_back_rounded, size: 22),
            color: colors.ink,
          ),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: colors.ink,
                    letterSpacing: -0.2,
                  ),
                ),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: vampMonoStyle(
                    fontSize: 11.5,
                    color: colors.muted,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: isFav ? 'Remove favorite' : 'Favorite',
            onPressed: _toggleFavorite,
            icon: Icon(
              isFav ? Icons.favorite_rounded : Icons.favorite_border_rounded,
              size: 21,
            ),
            color: isFav ? colors.accent : colors.muted,
          ),
          IconButton(
            tooltip: 'Player options',
            onPressed: _openPlayerOptionsSheet,
            icon: const Icon(Icons.more_vert_rounded, size: 22),
            color: colors.ink,
          ),
        ],
      ),
    );
  }

  Widget _buildErrorState(VampColors colors) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: colors.border, width: 1),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline_rounded, size: 28, color: colors.accent),
              const SizedBox(height: 10),
              Text(
                _loadError ?? 'Chart unavailable',
                textAlign: TextAlign.center,
                style: vampMonoStyle(fontSize: 12.5, color: colors.ink),
              ),
              const SizedBox(height: 14),
              OutlinedButton(
                onPressed: () => _loadChart(showSpinner: true),
                style: OutlinedButton.styleFrom(
                  foregroundColor: colors.ink,
                  side: BorderSide(color: colors.border, width: 1),
                ),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPlayerBody(
    VampColors colors,
    AppSettings settings,
    SongChart chart,
  ) {
    final useFlats = _useFlatsForChart(chart);
    final simplify = settings.simplifiedChords;
    final hasLoopBanner =
        _pendingLoopA != null || (_loopStart != null && _loopEnd != null);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildTelemetryStrip(colors, chart),
        if (_showStrummingBar) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: StrummingOverlayBar(
              pattern: _overrides.strummingPattern != null
                  ? findStrummingPattern(_overrides.strummingPattern)
                  : suggestPatternFor(chart.bpm ?? widget.song.bpm, _beatsPerBar),
              effectiveTimeListenable: _audio.effectivePositionSecondsNotifier,
              beats: chart.beats,
              downbeats: chart.downbeats,
              compact: true,
              onTap: _openStrummingSheet,
            ),
          ),
        ],
        if (_chordViewMode == _ChordViewMode.fullscreen)
          Expanded(
            child: _buildFullscreenChordView(
              colors,
              settings,
              chart,
              useFlats: useFlats,
              simplify: simplify,
            ),
          )
        else ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: _chordViewMode == _ChordViewMode.split
                ? _buildSplitChordDock(
                    colors,
                    settings,
                    chart,
                    useFlats: useFlats,
                    simplify: simplify,
                  )
                : _buildAllChordsDock(
                    colors,
                    settings,
                    chart,
                    useFlats: useFlats,
                    simplify: simplify,
                  ),
          ),
          if (hasLoopBanner) _buildLoopBanner(colors),
          Expanded(
            child: _buildSyncedLyrics(
              colors,
              settings,
              chart,
              useFlats: useFlats,
              simplify: simplify,
            ),
          ),
        ],
      ],
    );
  }

  // ===========================================================================
  // 2. KEY / CAPO / STRUM PILLS
  // ===========================================================================

  Widget _buildTelemetryStrip(VampColors colors, SongChart chart) {
    final transposedKey = transposeKeyLabel(chart.key, _totalShift);
    final compactKey = _compactKeyLabel(transposedKey);
    final capoActive = _effectiveCapo > 0 || _effectiveTranspose != 0;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: LayoutBuilder(
        builder: (context, constraints) {
          return FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: ConstrainedBox(
              constraints: BoxConstraints(minWidth: constraints.maxWidth),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _HeaderPillButton(
                        label: 'Key: $compactKey',
                        trailingIcon: Icons.keyboard_arrow_down_rounded,
                        colors: colors,
                        onTap: _openKeySectionsSheet,
                      ),
                      const SizedBox(width: 8),
                      _HeaderPillButton(
                        label: 'Capo: $_effectiveCapo',
                        trailingIcon: Icons.keyboard_arrow_down_rounded,
                        colors: colors,
                        highlighted: capoActive,
                        onTap: _openCapoTransposeSheet,
                      ),
                    ],
                  ),
                  const SizedBox(width: 8),
                  _HeaderPillButton(
                    label: 'Strum',
                    leadingIcon: Icons.swap_vert_rounded,
                    colors: colors,
                    highlighted: _showStrummingBar,
                    onTap: () {
                      setState(() => _showStrummingBar = !_showStrummingBar);
                    },
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  String _compactKeyLabel(String keyLabel) {
    final trimmed = keyLabel.trim();
    if (trimmed.isEmpty || trimmed.toLowerCase() == 'unknown') return '--';
    return trimmed
        .replaceAll(RegExp(r'\s+major$', caseSensitive: false), '')
        .replaceAll(RegExp(r'\s+minor$', caseSensitive: false), 'm');
  }

  // ===========================================================================
  // 4. CHORD DOCK (SPLIT / ALL CHORDS / FULLSCREEN)
  // ===========================================================================

  Widget _buildViewModeToggleButton(VampColors colors) {
    return Material(
      color: colors.surface,
      borderRadius: BorderRadius.circular(7),
      child: InkWell(
        key: const ValueKey('chord_view_mode_toggle'),
        onTap: () {
          setState(() => _chordViewMode = _chordViewMode.next);
        },
        borderRadius: BorderRadius.circular(7),
        child: Tooltip(
          message: _chordViewMode.tooltip,
          child: Container(
            width: 30,
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(7),
              border: Border.all(color: colors.border, width: 1),
            ),
            child: Icon(
              _chordViewMode.icon,
              size: 16,
              color: colors.ink,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSplitChordDock(
    VampColors colors,
    AppSettings settings,
    SongChart chart, {
    required bool useFlats,
    required bool simplify,
  }) {
    final dockEvent = _resolveDockChordEvent(chart);
    final dockEffective =
        dockEvent != null ? _effectiveHarteForEvent(dockEvent) : 'N';
    final dockTransposed = _transposedHarte(
      dockEffective,
      simplify: simplify,
      useFlats: useFlats,
    );
    final dockDisplay = _displayChord(
      dockEffective,
      simplify: simplify,
      useFlats: useFlats,
    );
    final dockVoicing = _primaryVoicing(dockTransposed, settings.instrument);

    const dockHeight = 128.0;

    return LayoutBuilder(
      builder: (context, constraints) {
        final leftWidth =
            (constraints.maxWidth * 0.36).clamp(116.0, 152.0);
        return SizedBox(
          height: dockHeight,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: leftWidth,
                child: FretboardDiagram(
                  voicing: dockVoicing,
                  chordLabel: dockDisplay,
                  instrument: settings.instrument,
                  leftHanded: settings.leftHanded,
                  height: dockHeight,
                  onTap: dockVoicing != null
                      ? () => _openChordInspector(
                            displayLabel: dockDisplay,
                            transposedHarte: dockTransposed,
                          )
                      : null,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: ChordTimelineRail(
                        chords: chart.chords,
                        beats: chart.beats,
                        downbeats: chart.downbeats,
                        effectiveTimeListenable:
                            _audio.effectivePositionSecondsNotifier,
                        labelBuilder: (chord) => _displayChord(
                          _effectiveHarteForEvent(chord),
                          simplify: simplify,
                          useFlats: useFlats,
                        ),
                        loopStart: _loopStart,
                        loopEnd: _loopEnd,
                        height: dockHeight,
                        onSeek: (t) => unawaited(_audio.seekTo(t)),
                        onChordTap: (chord) {
                          final eff = _effectiveHarteForEvent(chord);
                          if (_isNoChord(eff)) return;
                          _openChordInspector(
                            displayLabel: _displayChord(
                              eff,
                              simplify: simplify,
                              useFlats: useFlats,
                            ),
                            transposedHarte: _transposedHarte(
                              eff,
                              simplify: simplify,
                              useFlats: useFlats,
                            ),
                          );
                        },
                      ),
                    ),
                    Positioned(
                      top: 6,
                      right: 6,
                      child: _buildViewModeToggleButton(colors),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildAllChordsDock(
    VampColors colors,
    AppSettings settings,
    SongChart chart, {
    required bool useFlats,
    required bool simplify,
  }) {
    final uniqueChords = _collectUniqueChords(
      chart,
      simplify: simplify,
      useFlats: useFlats,
    );
    final activeEvent = _activeChordId != null ? _chordById[_activeChordId!] : null;
    final activeDisplay = activeEvent != null
        ? _displayChord(
            _effectiveHarteForEvent(activeEvent),
            simplify: simplify,
            useFlats: useFlats,
          )
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text(
              'ALL CHORDS (${uniqueChords.length})',
              style: vampMonoStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                color: colors.muted,
                letterSpacing: 0.6,
              ),
            ),
            const Spacer(),
            _buildViewModeToggleButton(colors),
          ],
        ),
        const SizedBox(height: 6),
        if (uniqueChords.isEmpty)
          Container(
            height: 92,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: colors.border, width: 1),
            ),
            child: Text(
              'No chords in chart',
              style: vampMonoStyle(fontSize: 12, color: colors.muted),
            ),
          )
        else
          SizedBox(
            height: 112,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: uniqueChords.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final entry = uniqueChords[index];
                final voicing =
                    _primaryVoicing(entry.transposedHarte, settings.instrument);
                final isActive = entry.displayLabel == activeDisplay;

                return Material(
                  color: Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
                  child: InkWell(
                    onTap: () => _openChordInspector(
                      displayLabel: entry.displayLabel,
                      transposedHarte: entry.transposedHarte,
                    ),
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      width: 82,
                      decoration: BoxDecoration(
                        color: isActive ? colors.accentSoft : colors.surface,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: isActive ? colors.accent : colors.border,
                          width: isActive ? 1.5 : 1,
                        ),
                      ),
                      child: FretboardDiagram(
                        voicing: voicing,
                        chordLabel: entry.displayLabel,
                        instrument: settings.instrument,
                        leftHanded: settings.leftHanded,
                        compact: true,
                        showCardBorder: false,
                        height: 110,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }

  Widget _buildFullscreenChordView(
    VampColors colors,
    AppSettings settings,
    SongChart chart, {
    required bool useFlats,
    required bool simplify,
  }) {
    final currentEvent = _resolveDockChordEvent(chart);
    final currentEffective =
        currentEvent != null ? _effectiveHarteForEvent(currentEvent) : 'N';
    final currentTransposed = _transposedHarte(
      currentEffective,
      simplify: simplify,
      useFlats: useFlats,
    );
    final currentDisplay = _displayChord(
      currentEffective,
      simplify: simplify,
      useFlats: useFlats,
    );
    final currentVoicing =
        _primaryVoicing(currentTransposed, settings.instrument);

    final nextEvent = _resolveNextChordEvent(chart, currentEvent);
    final nextDisplay = nextEvent != null
        ? _displayChord(
            _effectiveHarteForEvent(nextEvent),
            simplify: simplify,
            useFlats: useFlats,
          )
        : null;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                'CHORD FOCUS',
                style: vampMonoStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  color: colors.muted,
                  letterSpacing: 0.8,
                ),
              ),
              const Spacer(),
              _buildViewModeToggleButton(colors),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Flexible(
                child: Text(
                  currentDisplay,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: vampMonoStyle(
                    fontSize: 44,
                    fontWeight: FontWeight.w700,
                    color: colors.ink,
                    letterSpacing: -1.0,
                    height: 1.0,
                  ),
                ),
              ),
              if (nextDisplay != null) ...[
                const SizedBox(width: 14),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: colors.surface,
                    borderRadius: BorderRadius.circular(7),
                    border: Border.all(color: colors.border, width: 1),
                  ),
                  child: Text(
                    'NEXT $nextDisplay',
                    style: vampMonoStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: colors.muted,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final maxH = math.min(280.0, constraints.maxHeight);
                final maxW = math.min(250.0, constraints.maxWidth);
                return Center(
                  child: FretboardDiagram(
                    voicing: currentVoicing,
                    instrument: settings.instrument,
                    leftHanded: settings.leftHanded,
                    showTitle: false,
                    showCardBorder: true,
                    width: maxW,
                    height: maxH,
                    onTap: currentVoicing != null
                        ? () => _openChordInspector(
                              displayLabel: currentDisplay,
                              transposedHarte: currentTransposed,
                            )
                        : null,
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 10),
          Center(
            child: FilledButton.icon(
              onPressed: currentVoicing == null
                  ? null
                  : () => unawaited(
                        _audio.playChordVoicing(
                          currentVoicing,
                          instrument: settings.instrument,
                        ),
                      ),
              style: FilledButton.styleFrom(
                backgroundColor: colors.accent,
                foregroundColor: colors.onAccent,
                disabledBackgroundColor: colors.elevated,
                disabledForegroundColor: colors.muted,
                elevation: 0,
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 11,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(9),
                ),
              ),
              icon: const Icon(Icons.volume_up_rounded, size: 18),
              label: const Text(
                'Play',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ),
          const SizedBox(height: 12),
          ChordTimelineRail(
            chords: chart.chords,
            beats: chart.beats,
            downbeats: chart.downbeats,
            effectiveTimeListenable: _audio.effectivePositionSecondsNotifier,
            labelBuilder: (chord) => _displayChord(
              _effectiveHarteForEvent(chord),
              simplify: simplify,
              useFlats: useFlats,
            ),
            loopStart: _loopStart,
            loopEnd: _loopEnd,
            height: 92,
            onSeek: (t) => unawaited(_audio.seekTo(t)),
            onChordTap: (chord) {
              final eff = _effectiveHarteForEvent(chord);
              if (_isNoChord(eff)) return;
              _openChordInspector(
                displayLabel: _displayChord(
                  eff,
                  simplify: simplify,
                  useFlats: useFlats,
                ),
                transposedHarte: _transposedHarte(
                  eff,
                  simplify: simplify,
                  useFlats: useFlats,
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  // ===========================================================================
  // 5. ACTIVE A-B LOOP BANNER
  // ===========================================================================

  Widget _buildLoopBanner(VampColors colors) {
    final isComplete = _loopStart != null && _loopEnd != null;
    final text = isComplete
        ? 'Looping ${_formatClock(_loopStart!)} - ${_formatClock(_loopEnd!)}'
        : 'Loop A: ${_formatClock(_pendingLoopA ?? 0)}';
    final hint = isComplete ? null : 'Long-press line for B';

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: colors.accentSoft,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: colors.accent.withValues(alpha: 0.55),
          width: 1,
        ),
      ),
      child: Row(
        children: [
          Icon(Icons.repeat_rounded, size: 15, color: colors.accent),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              hint != null ? '$text | $hint' : text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: vampMonoStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: colors.ink,
              ),
            ),
          ),
          const SizedBox(width: 8),
          InkWell(
            onTap: _clearLoop,
            borderRadius: BorderRadius.circular(5),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: Text(
                'Clear',
                style: vampMonoStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: colors.accent,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ===========================================================================
  // 6. SYNCED LYRICS & INLINE CHORDS
  // ===========================================================================

  Widget _buildSyncedLyrics(
    VampColors colors,
    AppSettings settings,
    SongChart chart, {
    required bool useFlats,
    required bool simplify,
  }) {
    if (chart.lines.isEmpty) {
      return Center(
        child: Text(
          'No synced lyrics in chart',
          style: vampMonoStyle(fontSize: 12.5, color: colors.muted),
        ),
      );
    }

    // Precompute key-change banners before each line index.
    final keyChangesByLine = <int, KeySection>{};
    if (chart.keySections.length > 1) {
      for (var k = 1; k < chart.keySections.length; k++) {
        final sec = chart.keySections[k];
        var targetIdx = chart.lines.indexWhere((l) => l.start >= sec.start - 0.15);
        if (targetIdx < 0) targetIdx = chart.lines.length - 1;
        keyChangesByLine.putIfAbsent(targetIdx, () => sec);
      }
    }

    return ShaderMask(
      shaderCallback: (bounds) {
        return const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.transparent,
            Colors.white,
            Colors.white,
            Colors.transparent,
          ],
          stops: [0.0, 0.04, 0.95, 1.0],
        ).createShader(bounds);
      },
      blendMode: BlendMode.dstIn,
      child: ListView.builder(
        controller: _scrollController,
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 32),
        itemCount: chart.lines.length,
        itemBuilder: (context, index) {
          final line = chart.lines[index];
          final prevSection = index > 0 ? chart.lines[index - 1].section : null;
          final showSectionHeader =
              line.section != null &&
              line.section!.trim().isNotEmpty &&
              line.section != prevSection;
          final keyBanner = keyChangesByLine[index];
          final isActiveLine = index == _activeLineIndex;
          final inLoop = _loopStart != null &&
              _loopEnd != null &&
              line.end > _loopStart! &&
              line.start < _loopEnd!;

          return Column(
            key: index < _lineKeys.length ? _lineKeys[index] : null,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (keyBanner != null)
                _buildKeyChangeBanner(colors, keyBanner),
              if (showSectionHeader)
                _buildSectionHeader(colors, line.section!),
              if (line.isInstrumental)
                _buildInstrumentalLine(
                  colors,
                  line,
                  isActiveLine: isActiveLine,
                  inLoop: inLoop,
                  useFlats: useFlats,
                  simplify: simplify,
                )
              else
                _buildLyricLine(
                  colors,
                  line,
                  lineIndex: index,
                  isActiveLine: isActiveLine,
                  inLoop: inLoop,
                  showNativeScript: settings.showNativeScript,
                  useFlats: useFlats,
                  simplify: simplify,
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildSectionHeader(VampColors colors, String section) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 14, 4, 6),
      child: Row(
        children: [
          Text(
            section.toUpperCase(),
            style: vampMonoStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              color: colors.muted,
              letterSpacing: 1.0,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(child: Container(height: 1, color: colors.border)),
        ],
      ),
    );
  }

  Widget _buildKeyChangeBanner(VampColors colors, KeySection section) {
    final shiftedKey = transposeKeyLabel(section.key, _totalShift);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 10, 4, 4),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          onTap: () => unawaited(_seekWithPreRoll(section.start)),
          borderRadius: BorderRadius.circular(8),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: colors.accent.withValues(alpha: 0.45),
                width: 1,
              ),
            ),
            child: Row(
              children: [
                Icon(Icons.swap_horiz_rounded, size: 14, color: colors.accent),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'KEY CHANGE: $shiftedKey',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: vampMonoStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: colors.accent,
                      letterSpacing: 0.4,
                    ),
                  ),
                ),
                Text(
                  _formatClock(section.start),
                  style: vampMonoStyle(fontSize: 10.5, color: colors.muted),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildInstrumentalLine(
    VampColors colors,
    ChartLine line, {
    required bool isActiveLine,
    required bool inLoop,
    required bool useFlats,
    required bool simplify,
  }) {
    final refs = line.chords.isNotEmpty
        ? line.chords
        : [...line.leadingChords, ...line.trailingChords];

    final borderLeftColor = isActiveLine
        ? colors.accent
        : (inLoop ? colors.accent.withValues(alpha: 0.35) : Colors.transparent);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPress: () => _handleLineLongPress(line),
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.fromLTRB(10, 7, 6, 7),
        decoration: BoxDecoration(
          border: Border(left: BorderSide(color: borderLeftColor, width: 3)),
        ),
        child: Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              decoration: BoxDecoration(
                color: colors.elevated,
                borderRadius: BorderRadius.circular(5),
                border: Border.all(color: colors.border, width: 1),
              ),
              child: Text(
                'INST',
                style: vampMonoStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: colors.muted,
                  letterSpacing: 0.6,
                ),
              ),
            ),
            for (final ref in refs)
              _buildInstrumentalChordChip(
                colors,
                ref,
                useFlats: useFlats,
                simplify: simplify,
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildInstrumentalChordChip(
    VampColors colors,
    ChordRef ref, {
    required bool useFlats,
    required bool simplify,
  }) {
    final effective = _effectiveHarteForRef(ref);
    final display = _displayChord(
      effective,
      simplify: simplify,
      useFlats: useFlats,
    );
    final isActive = ref.chordId == _activeChordId && !_isNoChord(effective);

    return GestureDetector(
      onTap: () => unawaited(_seekWithPreRoll(ref.start)),
      onLongPress: () => _openChordFixer(ref.chordId, effective),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: isActive ? colors.accent : colors.surface,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: isActive ? colors.accent : colors.border,
            width: 1,
          ),
        ),
        child: Text(
          display,
          style: vampMonoStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
            color: isActive
                ? colors.onAccent
                : colors.accent.withValues(alpha: 0.8),
            height: 1.0,
          ),
        ),
      ),
    );
  }

  Widget _buildLyricLine(
    VampColors colors,
    ChartLine line, {
    required int lineIndex,
    required bool isActiveLine,
    required bool inLoop,
    required bool showNativeScript,
    required bool useFlats,
    required bool simplify,
  }) {
    final hasAnyChord = line.leadingChords.isNotEmpty ||
        line.trailingChords.isNotEmpty ||
        line.chords.isNotEmpty ||
        line.words.any((w) => w.chordIds.isNotEmpty);

    final borderLeftColor = isActiveLine
        ? colors.accent
        : (inLoop ? colors.accent.withValues(alpha: 0.35) : Colors.transparent);

    final textColor = isActiveLine ? colors.ink : colors.inactiveLyrics;
    final hasNative =
        showNativeScript && (line.textNative ?? '').trim().isNotEmpty;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPress: () => _handleLineLongPress(line),
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
        decoration: BoxDecoration(
          border: Border(left: BorderSide(color: borderLeftColor, width: 3)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (line.words.isEmpty)
              _buildFallbackTextLine(
                colors,
                line,
                textColor: textColor,
                isActiveLine: isActiveLine,
                useFlats: useFlats,
                simplify: simplify,
              )
            else
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.end,
                children: [
                  for (final lead in line.leadingChords)
                    _buildStandaloneChordToken(
                      colors,
                      lead,
                      useFlats: useFlats,
                      simplify: simplify,
                    ),
                  for (var wIdx = 0; wIdx < line.words.length; wIdx++)
                    _buildWordToken(
                      colors,
                      line.words[wIdx],
                      wordKey: '$lineIndex:$wIdx',
                      reserveChordRow: hasAnyChord,
                      textColor: textColor,
                      isActiveLine: isActiveLine,
                      useFlats: useFlats,
                      simplify: simplify,
                    ),
                  for (final trail in line.trailingChords)
                    _buildStandaloneChordToken(
                      colors,
                      trail,
                      useFlats: useFlats,
                      simplify: simplify,
                    ),
                ],
              ),
            if (hasNative) ...[
              const SizedBox(height: 3),
              Text(
                line.textNative!,
                style: TextStyle(
                  fontSize: 13,
                  color: isActiveLine
                      ? colors.muted
                      : colors.muted.withValues(alpha: 0.65),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildFallbackTextLine(
    VampColors colors,
    ChartLine line, {
    required Color textColor,
    required bool isActiveLine,
    required bool useFlats,
    required bool simplify,
  }) {
    return GestureDetector(
      onTap: () => unawaited(_seekWithPreRoll(line.start)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (line.chords.isNotEmpty) ...[
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final ref in line.chords)
                  _buildChordBadge(
                    colors,
                    chordId: ref.chordId,
                    fallbackHarte: ref.chord,
                    seekTime: ref.start,
                    useFlats: useFlats,
                    simplify: simplify,
                  ),
              ],
            ),
            const SizedBox(height: 2),
          ],
          Text(
            line.text,
            style: TextStyle(
              fontSize: 17,
              height: 1.35,
              fontWeight: isActiveLine ? FontWeight.w600 : FontWeight.w500,
              color: textColor,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStandaloneChordToken(
    VampColors colors,
    ChordRef ref, {
    required bool useFlats,
    required bool simplify,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildChordBadge(
          colors,
          chordId: ref.chordId,
          fallbackHarte: ref.chord,
          seekTime: ref.start,
          useFlats: useFlats,
          simplify: simplify,
        ),
        const SizedBox(height: 22),
      ],
    );
  }

  Widget _buildWordToken(
    VampColors colors,
    WordToken word, {
    required String wordKey,
    required bool reserveChordRow,
    required Color textColor,
    required bool isActiveLine,
    required bool useFlats,
    required bool simplify,
  }) {
    final isActiveWord = wordKey == _activeWordKey;
    final hasChords = word.chordIds.isNotEmpty;

    final textStyle = TextStyle(
      fontSize: 17,
      height: 1.25,
      fontWeight: isActiveLine
          ? (isActiveWord ? FontWeight.w700 : FontWeight.w600)
          : FontWeight.w500,
      color: isActiveWord ? colors.ink : textColor,
    );

    Widget? chordRow;
    if (hasChords) {
      final anchors = <_WordChordAnchor>[];
      for (var i = 0; i < word.chordIds.length; i++) {
        final chordId = word.chordIds[i];
        final chord = _chordById[chordId];
        final start = chord?.start ?? word.start;
        // Ignore stale chord attachments that belong to distant instrumental
        // gaps from older analyses, so they never pile up over a word.
        if (start < word.start - 0.6 || start > word.end + 0.6) {
          continue;
        }
        final original = chord?.chord ?? 'N';
        final effective = _overrides.resolveChordLabel(chordId, original);
        if (_isNoChord(effective)) continue;
        final display = _displayChord(
          effective,
          simplify: simplify,
          useFlats: useFlats,
        );
        final labelPainter = TextPainter(
          text: TextSpan(
            text: display,
            style: vampMonoStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              height: 1.0,
            ),
          ),
          textDirection: TextDirection.ltr,
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1,
        )..layout();
        final badgeWidth = labelPainter.width + 13.0;
        labelPainter.dispose();
        anchors.add(
          _WordChordAnchor(
            chordId: chordId,
            start: start,
            order: i,
            badgeWidth: badgeWidth,
          ),
        );
      }
      anchors.sort((a, b) {
        final byStart = a.start.compareTo(b.start);
        return byStart != 0 ? byStart : a.order.compareTo(b.order);
      });

      if (anchors.isNotEmpty) {
        final effectiveTextStyle =
            DefaultTextStyle.of(context).style.merge(textStyle);
        final painter = TextPainter(
          text: TextSpan(text: word.word, style: effectiveTextStyle),
          textDirection: TextDirection.ltr,
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1,
        )..layout();
        final wordWidth = painter.width;
        final wordDuration = word.end - word.start;
        final wordLength = word.word.length;

        double xForFraction(double fraction) {
          if (wordLength == 0 || fraction <= 0) return 0;
          if (fraction >= 1) return wordWidth;
          final charPos = fraction * wordLength;
          final lo = charPos.floor();
          final hi = charPos.ceil();
          final loX =
              painter.getOffsetForCaret(TextPosition(offset: lo), Rect.zero).dx;
          if (hi == lo) return loX;
          final hiX =
              painter.getOffsetForCaret(TextPosition(offset: hi), Rect.zero).dx;
          return loX + (hiX - loX) * (charPos - lo);
        }

        final positioned = <({int chordId, double left, double width})>[];
        double minLeft = double.negativeInfinity;
        for (final anchor in anchors) {
          final fraction = wordDuration > 0.001
              ? ((anchor.start - word.start) / wordDuration).clamp(0.0, 1.0)
              : 0.0;
          var left = xForFraction(fraction);
          if (left < minLeft) {
            // Prevent overlapping badges when several chord changes land in
            // the same narrow slice of a word.
            left = minLeft;
          }
          positioned.add(
            (chordId: anchor.chordId, left: left, width: anchor.badgeWidth),
          );
          minLeft = left + anchor.badgeWidth;
        }
        painter.dispose();

        chordRow = Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: SizedBox(
            width: wordWidth,
            height: 20,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                for (final entry in positioned)
                  Positioned(
                    left: entry.left,
                    bottom: 0,
                    child: _buildChordBadge(
                      colors,
                      chordId: entry.chordId,
                      fallbackHarte: _chordById[entry.chordId]?.chord ?? 'N',
                      seekTime:
                          _chordById[entry.chordId]?.start ?? word.start,
                      useFlats: useFlats,
                      simplify: simplify,
                    ),
                  ),
              ],
            ),
          ),
        );
      }
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (chordRow != null)
          chordRow
        else if (reserveChordRow)
          const SizedBox(height: 20),
        GestureDetector(
          onTap: () => unawaited(_seekWithPreRoll(word.start)),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
            decoration: isActiveWord
                ? BoxDecoration(
                    color: colors.accentSoft,
                    borderRadius: BorderRadius.circular(4),
                  )
                : null,
            child: Text(
              word.word,
              style: textStyle,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildChordBadge(
    VampColors colors, {
    required int chordId,
    required String fallbackHarte,
    required double seekTime,
    required bool useFlats,
    required bool simplify,
  }) {
    final original = _chordById[chordId]?.chord ?? fallbackHarte;
    final effective = _overrides.resolveChordLabel(chordId, original);
    if (_isNoChord(effective)) return const SizedBox.shrink();

    final display = _displayChord(
      effective,
      simplify: simplify,
      useFlats: useFlats,
    );
    final isActive = chordId == _activeChordId;

    return GestureDetector(
      onTap: () => unawaited(_seekWithPreRoll(seekTime)),
      onLongPress: () => _openChordFixer(chordId, effective),
      child: isActive
          ? Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
              decoration: BoxDecoration(
                color: colors.accent,
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                display,
                style: vampMonoStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: colors.onAccent,
                  height: 1.0,
                ),
              ),
            )
          : Padding(
              padding: const EdgeInsets.symmetric(horizontal: 1, vertical: 2),
              child: Text(
                display,
                style: vampMonoStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: colors.accent.withValues(alpha: 0.58),
                  height: 1.0,
                ),
              ),
            ),
    );
  }

  // ===========================================================================
  // 7. FULL-WIDTH BOTTOM TRANSPORT BAR
  // ===========================================================================

  Widget _buildTransportBar(VampColors colors, SongChart? chart) {
    final hasAudio = widget.song.hasAudio;
    final duration = _effectiveDuration();
    final hasLoop =
        _pendingLoopA != null || (_loopStart != null && _loopEnd != null);

    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(top: BorderSide(color: colors.border, width: 1)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!hasAudio)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                decoration: BoxDecoration(
                  color: colors.elevated,
                  border: Border(
                    bottom: BorderSide(color: colors.border, width: 1),
                  ),
                ),
                child: Text(
                  'No audio file - chart view only',
                  textAlign: TextAlign.center,
                  style: vampMonoStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w500,
                    color: colors.muted,
                  ),
                ),
              ),
            _buildProgressRow(
              colors,
              chart: chart,
              duration: duration,
              enabled: hasAudio && duration > 0,
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final compact = constraints.maxWidth < 310;
                  final seekSize = compact ? 36.0 : 40.0;
                  final playSize = compact ? 48.0 : 52.0;
                  final innerGap = compact ? 6.0 : 12.0;
                  final centerWidth = seekSize * 2 + playSize + innerGap * 2;
                  final maxSideWidth = math.max(
                    44.0,
                    (constraints.maxWidth - centerWidth) / 2 - 6.0,
                  );

                  return Stack(
                    alignment: Alignment.center,
                    children: [
                      Align(
                        alignment: Alignment.centerLeft,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: maxSideWidth),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: _TransportPillButton(
                              key: const ValueKey('transport_speed_button'),
                              label: '${_overrides.speed.toStringAsFixed(2)}x',
                              colors: colors,
                              highlighted: (_overrides.speed - 1.0).abs() > 0.01,
                              onTap: _cycleSpeed,
                              onLongPress: _openSpeedSheet,
                            ),
                          ),
                        ),
                      ),
                      Row(
                        key: const ValueKey('transport_controls_center'),
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          IconButton(
                            key: const ValueKey('transport_seek_back'),
                            tooltip: 'Back 5 seconds',
                            onPressed: hasAudio
                                ? () => unawaited(_audio.skipBy(-5))
                                : null,
                            style: IconButton.styleFrom(
                              minimumSize: Size(seekSize, seekSize),
                              maximumSize: Size(seekSize, seekSize),
                              padding: EdgeInsets.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              shape: const CircleBorder(),
                              foregroundColor: colors.ink,
                              disabledForegroundColor:
                                  colors.muted.withValues(alpha: 0.45),
                            ),
                            icon: const Icon(Icons.replay_5_rounded, size: 24),
                          ),
                          SizedBox(width: innerGap),
                          ValueListenableBuilder<bool>(
                            valueListenable: _audio.isPlaying,
                            builder: (context, playing, _) {
                              return Material(
                                key: const ValueKey('transport_play_button'),
                                color:
                                    hasAudio ? colors.accent : colors.elevated,
                                shape: const CircleBorder(),
                                child: InkWell(
                                  onTap: hasAudio
                                      ? () =>
                                          unawaited(_audio.togglePlayPause())
                                      : null,
                                  customBorder: const CircleBorder(),
                                  child: SizedBox(
                                    width: playSize,
                                    height: playSize,
                                    child: Icon(
                                      playing
                                          ? Icons.pause_rounded
                                          : Icons.play_arrow_rounded,
                                      size: compact ? 26 : 28,
                                      color: hasAudio
                                          ? colors.onAccent
                                          : colors.muted,
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                          SizedBox(width: innerGap),
                          IconButton(
                            key: const ValueKey('transport_seek_forward'),
                            tooltip: 'Forward 5 seconds',
                            onPressed: hasAudio
                                ? () => unawaited(_audio.skipBy(5))
                                : null,
                            style: IconButton.styleFrom(
                              minimumSize: Size(seekSize, seekSize),
                              maximumSize: Size(seekSize, seekSize),
                              padding: EdgeInsets.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              shape: const CircleBorder(),
                              foregroundColor: colors.ink,
                              disabledForegroundColor:
                                  colors.muted.withValues(alpha: 0.45),
                            ),
                            icon: const Icon(Icons.forward_5_rounded, size: 24),
                          ),
                        ],
                      ),
                      Align(
                        alignment: Alignment.centerRight,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: maxSideWidth),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerRight,
                            child: _TransportPillButton(
                              key: const ValueKey('transport_loop_button'),
                              label: 'A-B',
                              colors: colors,
                              highlighted: hasLoop,
                              onTap: _handleTransportLoopButton,
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildProgressRow(
    VampColors colors, {
    required SongChart? chart,
    required double duration,
    required bool enabled,
  }) {
    final labelStyle = vampMonoStyle(
      fontSize: 11,
      fontWeight: FontWeight.w500,
      color: colors.muted,
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
      child: Row(
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 34, maxWidth: 48),
            child: ValueListenableBuilder<double>(
              valueListenable: _audio.positionSeconds,
              builder: (context, pos, _) {
                return FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _formatClock(pos),
                    key: const ValueKey('position_label'),
                    style: labelStyle,
                  ),
                );
              },
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _buildProgressScrubber(
              colors,
              chart: chart,
              duration: duration,
              enabled: enabled,
            ),
          ),
          const SizedBox(width: 10),
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 34, maxWidth: 48),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Text(
                _formatClock(duration),
                key: const ValueKey('duration_label'),
                style: labelStyle,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildProgressScrubber(
    VampColors colors, {
    required SongChart? chart,
    required double duration,
    required bool enabled,
  }) {
    void seekAt(double dx, double width) {
      if (!enabled || width <= 0) return;
      final frac = (dx / width).clamp(0.0, 1.0);
      unawaited(_audio.seekTo(frac * duration));
    }

    return SizedBox(
      key: const ValueKey('progress_scrubber'),
      height: 22,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: enabled
                ? (details) => seekAt(details.localPosition.dx, width)
                : null,
            onHorizontalDragStart: enabled
                ? (details) => seekAt(details.localPosition.dx, width)
                : null,
            onHorizontalDragUpdate: enabled
                ? (details) => seekAt(details.localPosition.dx, width)
                : null,
            child: ValueListenableBuilder<double>(
              valueListenable: _audio.positionSeconds,
              builder: (context, pos, _) {
                return CustomPaint(
                  size: Size(width, 22),
                  painter: _ScrubberPainter(
                    position: pos,
                    duration: duration,
                    beats: chart?.beats ?? const [],
                    loopStart: _loopStart,
                    loopEnd: _loopEnd,
                    colors: colors,
                    enabled: enabled,
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }
}

class _HeaderPillButton extends StatelessWidget {
  const _HeaderPillButton({
    required this.label,
    required this.colors,
    required this.onTap,
    this.leadingIcon,
    this.trailingIcon,
    this.highlighted = false,
  });

  final String label;
  final VampColors colors;
  final VoidCallback onTap;
  final IconData? leadingIcon;
  final IconData? trailingIcon;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final fgColor = highlighted ? colors.accent : colors.ink;
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        splashColor: colors.accentSoft,
        highlightColor: colors.accentSoft,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
          decoration: BoxDecoration(
            color: highlighted ? colors.accentSoft : colors.surface,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: highlighted ? colors.accent : colors.border,
              width: 1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (leadingIcon != null) ...[
                Icon(leadingIcon, size: 15, color: fgColor),
                const SizedBox(width: 4),
              ],
              Text(
                label,
                maxLines: 1,
                style: vampMonoStyle(
                  fontSize: 11.5,
                  fontWeight: highlighted ? FontWeight.w700 : FontWeight.w600,
                  color: fgColor,
                  height: 1.0,
                ),
              ),
              if (trailingIcon != null) ...[
                const SizedBox(width: 2),
                Icon(trailingIcon, size: 16, color: fgColor),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _TransportPillButton extends StatelessWidget {
  const _TransportPillButton({
    super.key,
    required this.label,
    required this.colors,
    required this.onTap,
    this.onLongPress,
    this.highlighted = false,
  });

  final String label;
  final VampColors colors;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        borderRadius: BorderRadius.circular(999),
        splashColor: colors.accentSoft,
        highlightColor: colors.accentSoft,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: highlighted ? colors.accentSoft : colors.surface,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: highlighted ? colors.accent : colors.border,
              width: 1,
            ),
          ),
          child: Text(
            label,
            style: vampMonoStyle(
              fontSize: 11.5,
              fontWeight: highlighted ? FontWeight.w700 : FontWeight.w600,
              color: highlighted ? colors.accent : colors.ink,
              height: 1.0,
            ),
          ),
        ),
      ),
    );
  }
}

class _ScrubberPainter extends CustomPainter {
  const _ScrubberPainter({
    required this.position,
    required this.duration,
    required this.beats,
    required this.loopStart,
    required this.loopEnd,
    required this.colors,
    required this.enabled,
  });

  final double position;
  final double duration;
  final List<double> beats;
  final double? loopStart;
  final double? loopEnd;
  final VampColors colors;
  final bool enabled;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0) return;
    final cy = size.height * 0.5;
    const trackH = 4.0;
    final trackRect = Rect.fromLTWH(0, cy - trackH * 0.5, size.width, trackH);

    // Track base.
    canvas.drawRect(trackRect, Paint()..color = colors.border);

    if (duration > 0) {
      // Subtle beat ticks (skip if ultra-dense).
      if (beats.isNotEmpty) {
        final step = math.max(1, (beats.length / 80).ceil());
        final tickPaint = Paint()
          ..color = colors.muted.withValues(alpha: 0.35)
          ..strokeWidth = 1.0;
        for (var i = 0; i < beats.length; i += step) {
          final bx = (beats[i] / duration).clamp(0.0, 1.0) * size.width;
          canvas.drawLine(
            Offset(bx, cy - 4.0),
            Offset(bx, cy + 4.0),
            tickPaint,
          );
        }
      }

      // Loop range highlight.
      if (loopStart != null && loopEnd != null && loopEnd! > loopStart!) {
        final lx = (loopStart! / duration).clamp(0.0, 1.0) * size.width;
        final rx = (loopEnd! / duration).clamp(0.0, 1.0) * size.width;
        if (rx > lx) {
          canvas.drawRect(
            Rect.fromLTRB(lx, cy - trackH * 0.75, rx, cy + trackH * 0.75),
            Paint()..color = colors.accent.withValues(alpha: 0.45),
          );
        }
      }

      // Elapsed progress.
      final frac = (position / duration).clamp(0.0, 1.0);
      final px = frac * size.width;
      if (px > 0) {
        canvas.drawRect(
          Rect.fromLTWH(0, cy - trackH * 0.5, px, trackH),
          Paint()
            ..color =
                enabled ? colors.accent : colors.muted.withValues(alpha: 0.5),
        );
      }

      // Playhead thumb.
      if (enabled) {
        canvas.drawCircle(
          Offset(px.clamp(5.0, math.max(5.0, size.width - 5.0)), cy),
          5.0,
          Paint()..color = colors.accent,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _ScrubberPainter oldDelegate) {
    return oldDelegate.position != position ||
        oldDelegate.duration != duration ||
        oldDelegate.loopStart != loopStart ||
        oldDelegate.loopEnd != loopEnd ||
        oldDelegate.colors != colors ||
        oldDelegate.enabled != enabled ||
        oldDelegate.beats != beats;
  }
}
