import 'package:flutter/material.dart';

import '../models/app_settings.dart';
import '../music/chord_voicings.dart';
import '../theme/app_theme.dart';
import 'fretboard_painter.dart';

/// Opens a modal bottom sheet allowing the player to inspect alternate
/// chord voicings on Guitar or Ukulele and preview each voicing aloud.
Future<void> showChordInspectorSheet(
  BuildContext context, {
  required String displayLabel,
  required String harteLabel,
  required InstrumentType instrument,
  required bool leftHanded,
  required Future<void> Function(ChordVoicing voicing) onPlayVoicing,
}) {
  final colors = ChordiColors.of(context);
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: colors.surface,
    barrierColor: Colors.black.withValues(alpha: 0.55),
    shape: RoundedRectangleBorder(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
      side: BorderSide(color: colors.border, width: 1),
    ),
    builder: (sheetContext) {
      return _ChordInspectorSheet(
        displayLabel: displayLabel,
        harteLabel: harteLabel,
        instrument: instrument,
        leftHanded: leftHanded,
        onPlayVoicing: onPlayVoicing,
      );
    },
  );
}

class _ChordInspectorSheet extends StatefulWidget {
  const _ChordInspectorSheet({
    required this.displayLabel,
    required this.harteLabel,
    required this.instrument,
    required this.leftHanded,
    required this.onPlayVoicing,
  });

  final String displayLabel;
  final String harteLabel;
  final InstrumentType instrument;
  final bool leftHanded;
  final Future<void> Function(ChordVoicing voicing) onPlayVoicing;

  @override
  State<_ChordInspectorSheet> createState() => _ChordInspectorSheetState();
}

class _ChordInspectorSheetState extends State<_ChordInspectorSheet> {
  late final List<ChordVoicing> _voicings;
  late final PageController _pageController;
  int _pageIndex = 0;
  bool _isPlaying = false;

  @override
  void initState() {
    super.initState();
    _voicings = getChordVoicings(
      widget.harteLabel,
      instrument: widget.instrument,
      maxVoicings: 6,
    );
    _pageController = PageController();
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  String _formatFretStrip(ChordVoicing voicing) {
    return voicing.frets.map((f) => f < 0 ? 'x' : '$f').join(' ');
  }

  void _goToPage(int index) {
    if (index < 0 || index >= _voicings.length) return;
    _pageController.animateToPage(
      index,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
  }

  Future<void> _playCurrent() async {
    if (_voicings.isEmpty || _isPlaying) return;
    final current = _voicings[_pageIndex];
    setState(() => _isPlaying = true);
    try {
      await widget.onPlayVoicing(current);
    } finally {
      if (mounted) {
        setState(() => _isPlaying = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = ChordiColors.of(context);
    final hasVoicings = _voicings.isNotEmpty;

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Drag handle.
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: colors.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 14),

            // Header row: chord title, instrument/hand badges, voicing counter.
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      Text(
                        widget.displayLabel,
                        style: chordiMonoStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.w700,
                          color: colors.ink,
                          letterSpacing: -0.5,
                        ),
                      ),
                      _InspectorBadge(
                        label: widget.instrument.label,
                        colors: colors,
                      ),
                      if (widget.leftHanded)
                        _InspectorBadge(
                          label: 'Left-handed',
                          colors: colors,
                          highlighted: true,
                        ),
                    ],
                  ),
                ),
                if (hasVoicings)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: colors.elevated,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: colors.border, width: 1),
                    ),
                    child: Text(
                      '${_pageIndex + 1} / ${_voicings.length}',
                      style: chordiMonoStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: colors.muted,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 14),

            // Voicing carousel with chevrons.
            if (!hasVoicings)
              Container(
                height: 180,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: colors.canvas,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: colors.border, width: 1),
                ),
                child: Text(
                  'No diagram available for ${widget.displayLabel}',
                  style: chordiMonoStyle(
                    fontSize: 13,
                    color: colors.muted,
                  ),
                ),
              )
            else ...[
              Container(
                height: 274,
                decoration: BoxDecoration(
                  color: colors.canvas,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: colors.border, width: 1),
                ),
                child: Row(
                  children: [
                    IconButton(
                      tooltip: 'Previous voicing',
                      onPressed:
                          _pageIndex > 0 ? () => _goToPage(_pageIndex - 1) : null,
                      icon: const Icon(Icons.chevron_left_rounded, size: 28),
                      color: colors.ink,
                      disabledColor: colors.muted.withValues(alpha: 0.35),
                    ),
                    Expanded(
                      child: PageView.builder(
                        controller: _pageController,
                        itemCount: _voicings.length,
                        onPageChanged: (index) {
                          setState(() => _pageIndex = index);
                        },
                        itemBuilder: (context, index) {
                          final voicing = _voicings[index];
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            child: Column(
                              children: [
                                Expanded(
                                  child: Center(
                                    child: ConstrainedBox(
                                      constraints: const BoxConstraints(
                                        maxWidth: 210,
                                      ),
                                      child: FretboardDiagram(
                                        voicing: voicing,
                                        instrument: widget.instrument,
                                        leftHanded: widget.leftHanded,
                                        showTitle: false,
                                        compact: true,
                                        showCardBorder: false,
                                        height: 200,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  voicing.label,
                                  style: chordiMonoStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: colors.ink,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: colors.surface,
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(
                                      color: colors.border,
                                      width: 1,
                                    ),
                                  ),
                                  child: Text(
                                    _formatFretStrip(voicing),
                                    style: chordiMonoStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w500,
                                      color: colors.muted,
                                      letterSpacing: 1.4,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                    IconButton(
                      tooltip: 'Next voicing',
                      onPressed: _pageIndex < _voicings.length - 1
                          ? () => _goToPage(_pageIndex + 1)
                          : null,
                      icon: const Icon(Icons.chevron_right_rounded, size: 28),
                      color: colors.ink,
                      disabledColor: colors.muted.withValues(alpha: 0.35),
                    ),
                  ],
                ),
              ),
              if (_voicings.length > 1) ...[
                const SizedBox(height: 10),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: List.generate(_voicings.length, (i) {
                    final active = i == _pageIndex;
                    return AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      width: active ? 18 : 6,
                      height: 6,
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      decoration: BoxDecoration(
                        color: active ? colors.accent : colors.border,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    );
                  }),
                ),
              ],
            ],

            const SizedBox(height: 16),

            // Footer actions: Close and Play.
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.of(context).pop(),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: colors.ink,
                      side: BorderSide(color: colors.border, width: 1),
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    child: const Text(
                      'Close',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: (hasVoicings && !_isPlaying) ? _playCurrent : null,
                    style: FilledButton.styleFrom(
                      backgroundColor: colors.accent,
                      foregroundColor: colors.onAccent,
                      disabledBackgroundColor:
                          colors.accent.withValues(alpha: 0.45),
                      disabledForegroundColor:
                          colors.onAccent.withValues(alpha: 0.7),
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    icon: _isPlaying
                        ? SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: colors.onAccent,
                            ),
                          )
                        : const Icon(Icons.play_arrow_rounded, size: 20),
                    label: Text(
                      _isPlaying ? 'Playing' : 'Play',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _InspectorBadge extends StatelessWidget {
  const _InspectorBadge({
    required this.label,
    required this.colors,
    this.highlighted = false,
  });

  final String label;
  final ChordiColors colors;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: highlighted ? colors.accentSoft : colors.elevated,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: highlighted ? colors.accent : colors.border,
          width: 1,
        ),
      ),
      child: Text(
        label,
        style: chordiMonoStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: highlighted ? colors.accent : colors.muted,
        ),
      ),
    );
  }
}
