import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../models/app_settings.dart';
import '../models/song_chart.dart';
import '../music/chord_parser.dart';
import '../music/chord_voicings.dart';
import '../music/strumming_patterns.dart';
import '../theme/app_theme.dart';
import 'fretboard_painter.dart';

// ============================================================================
// INLINE STRUMMING OVERLAY BAR
// ============================================================================

/// Compact inline beat-grid strip showing the active strumming pattern and
/// live subdivision marker driven by [effectiveTimeListenable].
class StrummingOverlayBar extends StatelessWidget {
  const StrummingOverlayBar({
    super.key,
    required this.pattern,
    this.effectiveTimeListenable,
    this.beats = const [],
    this.downbeats = const [],
    this.onTap,
    this.compact = false,
  });

  final StrummingPattern pattern;
  final ValueListenable<double>? effectiveTimeListenable;
  final List<double> beats;
  final List<double> downbeats;
  final VoidCallback? onTap;
  final bool compact;

  int _beatsPerBar() {
    final parts = pattern.timeSignature.split('/');
    final top = parts.isNotEmpty ? int.tryParse(parts.first) : null;
    if (top != null && top > 0) return top;
    return 4;
  }

  int _activeStepIndex(double time) {
    final stepCount = pattern.steps.length;
    if (stepCount == 0) return -1;

    double? barStart;
    double? barEnd;

    if (downbeats.length >= 2) {
      if (time < downbeats.first) return -1;
      for (var i = 0; i < downbeats.length - 1; i++) {
        if (time >= downbeats[i] && time < downbeats[i + 1]) {
          barStart = downbeats[i];
          barEnd = downbeats[i + 1];
          break;
        }
      }
      if (barStart == null && time >= downbeats.last) {
        final avgBar =
            (downbeats.last - downbeats.first) / (downbeats.length - 1);
        if (avgBar > 0.1) {
          final offset = time - downbeats.last;
          final barIndex = (offset / avgBar).floor();
          barStart = downbeats.last + barIndex * avgBar;
          barEnd = barStart + avgBar;
        }
      }
    } else if (beats.length >= 2) {
      if (time < beats.first) return -1;
      final bpb = _beatsPerBar();
      final totalSpan = beats.last - beats.first;
      final avgBeat = totalSpan / (beats.length - 1);
      if (avgBeat > 0.05) {
        var beatPos = -1.0;
        for (var i = 0; i < beats.length - 1; i++) {
          if (time >= beats[i] && time < beats[i + 1]) {
            final frac = (time - beats[i]) / (beats[i + 1] - beats[i]);
            beatPos = i + frac;
            break;
          }
        }
        if (beatPos < 0 && time >= beats.last) {
          beatPos = (beats.length - 1) + (time - beats.last) / avgBeat;
        }
        if (beatPos >= 0) {
          final barFrac = (beatPos % bpb) / bpb;
          return (barFrac * stepCount).floor().clamp(0, stepCount - 1);
        }
      }
    }

    if (barStart == null || barEnd == null || barEnd <= barStart) return -1;
    final frac = ((time - barStart) / (barEnd - barStart)).clamp(0.0, 0.9999);
    return (frac * stepCount).floor().clamp(0, stepCount - 1);
  }

  Widget _buildStepGrid(ChordiColors colors, int activeStep) {
    final steps = pattern.steps;
    return Row(
      mainAxisSize: MainAxisSize.max,
      children: List.generate(steps.length, (i) {
        final token = steps[i];
        final isActive = i == activeStep;
        final isAccent = pattern.accents.contains(i);
        final isRest = token == '-';

        final Color bg;
        final Color border;
        final Color fg;

        if (isActive) {
          bg = colors.accent;
          border = colors.accent;
          fg = colors.onAccent;
        } else if (isAccent && !isRest) {
          bg = colors.accentSoft;
          border = colors.accent.withValues(alpha: 0.65);
          fg = colors.accent;
        } else if (isRest) {
          bg = Colors.transparent;
          border = colors.border.withValues(alpha: 0.65);
          fg = colors.muted.withValues(alpha: 0.7);
        } else {
          bg = colors.elevated;
          border = colors.border;
          fg = colors.ink;
        }

        return Expanded(
          child: Container(
            height: compact ? 22 : 26,
            margin: EdgeInsets.only(left: i == 0 ? 0 : 3),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(5),
              border: Border.all(color: border, width: 1),
            ),
            child: Text(
              token,
              style: chordiMonoStyle(
                fontSize: compact ? 10.5 : 11.5,
                fontWeight: (isActive || isAccent)
                    ? FontWeight.w700
                    : FontWeight.w500,
                color: fg,
                height: 1.0,
              ),
            ),
          ),
        );
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = ChordiColors.of(context);
    final radius = BorderRadius.circular(10);
    final listenable = effectiveTimeListenable;

    final Widget stepGrid = listenable == null
        ? _buildStepGrid(colors, -1)
        : ValueListenableBuilder<double>(
            valueListenable: listenable,
            builder: (context, time, _) {
              return _buildStepGrid(colors, _activeStepIndex(time));
            },
          );

    final content = Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 10 : 12,
        vertical: compact ? 7 : 9,
      ),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: radius,
        border: Border.all(color: colors.border, width: 1),
      ),
      child: Row(
        children: [
          Flexible(
            flex: 0,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: compact ? 102 : 126),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                    decoration: BoxDecoration(
                      color: colors.elevated,
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(color: colors.border, width: 1),
                    ),
                    child: Text(
                      pattern.timeSignature,
                      style: chordiMonoStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: colors.muted,
                        height: 1.0,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      pattern.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: compact ? 11 : 12,
                        fontWeight: FontWeight.w600,
                        color: colors.ink,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(child: stepGrid),
          if (onTap != null) ...[
            const SizedBox(width: 6),
            Icon(
              Icons.tune_rounded,
              size: 16,
              color: colors.muted,
            ),
          ],
        ],
      ),
    );

    if (onTap == null) return content;

    return Material(
      color: Colors.transparent,
      borderRadius: radius,
      child: InkWell(
        onTap: onTap,
        borderRadius: radius,
        splashColor: colors.accentSoft,
        highlightColor: colors.accentSoft,
        child: content,
      ),
    );
  }
}

// ============================================================================
// SHARED SHEET FRAME
// ============================================================================

Future<T?> _showHardwareSheet<T>(
  BuildContext context, {
  required Widget Function(BuildContext sheetContext) builder,
}) {
  final colors = ChordiColors.of(context);
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    backgroundColor: colors.surface,
    barrierColor: Colors.black.withValues(alpha: 0.55),
    shape: RoundedRectangleBorder(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
      side: BorderSide(color: colors.border, width: 1),
    ),
    builder: builder,
  );
}

class _SheetScaffold extends StatelessWidget {
  const _SheetScaffold({
    required this.title,
    this.subtitle,
    this.trailing,
    required this.child,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = ChordiColors.of(context);
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 10, 16, 16 + bottomInset),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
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
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: colors.ink,
                          letterSpacing: -0.2,
                        ),
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          subtitle!,
                          style: TextStyle(fontSize: 12, color: colors.muted),
                        ),
                      ],
                    ],
                  ),
                ),
                ?trailing,
              ],
            ),
            const SizedBox(height: 14),
            child,
          ],
        ),
      ),
    );
  }
}

class _StepperTile extends StatelessWidget {
  const _StepperTile({
    required this.label,
    required this.valueText,
    required this.onDecrement,
    required this.onIncrement,
    this.helper,
  });

  final String label;
  final String valueText;
  final VoidCallback? onDecrement;
  final VoidCallback? onIncrement;
  final Widget? helper;

  @override
  Widget build(BuildContext context) {
    final colors = ChordiColors.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: colors.canvas,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.border, width: 1),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: colors.ink,
                  ),
                ),
                if (helper != null) ...[
                  const SizedBox(height: 4),
                  helper!,
                ],
              ],
            ),
          ),
          _HardwareStepButton(
            icon: Icons.remove_rounded,
            onPressed: onDecrement,
            colors: colors,
          ),
          SizedBox(
            width: 72,
            child: Text(
              valueText,
              maxLines: 1,
              textAlign: TextAlign.center,
              style: chordiMonoStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: colors.ink,
              ),
            ),
          ),
          _HardwareStepButton(
            icon: Icons.add_rounded,
            onPressed: onIncrement,
            colors: colors,
          ),
        ],
      ),
    );
  }
}

class _HardwareStepButton extends StatelessWidget {
  const _HardwareStepButton({
    required this.icon,
    required this.onPressed,
    required this.colors,
  });

  final IconData icon;
  final VoidCallback? onPressed;
  final ChordiColors colors;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    return SizedBox(
      width: 36,
      height: 36,
      child: OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          padding: EdgeInsets.zero,
          foregroundColor: colors.ink,
          disabledForegroundColor: colors.muted.withValues(alpha: 0.4),
          backgroundColor: colors.surface,
          side: BorderSide(color: colors.border, width: 1),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
        child: Icon(icon, size: 18, color: enabled ? colors.ink : null),
      ),
    );
  }
}

// ============================================================================
// CAPO & TRANSPOSE SHEET
// ============================================================================

Future<void> showCapoTransposeSheet(
  BuildContext context, {
  required int capo,
  required int suggestedCapo,
  required int transpose,
  required String originalKey,
  required void Function(int capo, int transpose) onChanged,
}) {
  return _showHardwareSheet<void>(
    context,
    builder: (_) => _CapoTransposeSheet(
      initialCapo: capo,
      suggestedCapo: suggestedCapo,
      initialTranspose: transpose,
      originalKey: originalKey,
      onChanged: onChanged,
    ),
  );
}

class _CapoTransposeSheet extends StatefulWidget {
  const _CapoTransposeSheet({
    required this.initialCapo,
    required this.suggestedCapo,
    required this.initialTranspose,
    required this.originalKey,
    required this.onChanged,
  });

  final int initialCapo;
  final int suggestedCapo;
  final int initialTranspose;
  final String originalKey;
  final void Function(int capo, int transpose) onChanged;

  @override
  State<_CapoTransposeSheet> createState() => _CapoTransposeSheetState();
}

class _CapoTransposeSheetState extends State<_CapoTransposeSheet> {
  late int _capo;
  late int _transpose;

  @override
  void initState() {
    super.initState();
    _capo = widget.initialCapo.clamp(0, 9);
    _transpose = widget.initialTranspose.clamp(-6, 6);
  }

  void _update({int? capo, int? transpose}) {
    setState(() {
      if (capo != null) _capo = capo.clamp(0, 9);
      if (transpose != null) _transpose = transpose.clamp(-6, 6);
    });
    widget.onChanged(_capo, _transpose);
  }

  @override
  Widget build(BuildContext context) {
    final colors = ChordiColors.of(context);
    final soundingKey = transposeKeyLabel(widget.originalKey, _transpose);
    final shapesKey = transposeKeyLabel(widget.originalKey, _transpose - _capo);
    final isModified = _capo != 0 || _transpose != 0;

    return _SheetScaffold(
      title: 'Capo & Transpose',
      subtitle: 'Original key: ${widget.originalKey}',
      trailing: TextButton(
        onPressed: isModified ? () => _update(capo: 0, transpose: 0) : null,
        style: TextButton.styleFrom(
          foregroundColor: colors.accent,
          disabledForegroundColor: colors.muted.withValues(alpha: 0.4),
        ),
        child: const Text('Reset'),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _StepperTile(
            label: 'Capo fret',
            valueText: _capo == 0 ? 'Off' : 'Fret $_capo',
            onDecrement: _capo > 0 ? () => _update(capo: _capo - 1) : null,
            onIncrement: _capo < 9 ? () => _update(capo: _capo + 1) : null,
            helper: widget.suggestedCapo > 0
                ? GestureDetector(
                    onTap: () => _update(capo: widget.suggestedCapo),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: _capo == widget.suggestedCapo
                            ? colors.accentSoft
                            : colors.elevated,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: _capo == widget.suggestedCapo
                              ? colors.accent
                              : colors.border,
                          width: 1,
                        ),
                      ),
                      child: Text(
                        'Suggested: Fret ${widget.suggestedCapo}',
                        style: chordiMonoStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: _capo == widget.suggestedCapo
                              ? colors.accent
                              : colors.muted,
                        ),
                      ),
                    ),
                  )
                : null,
          ),
          const SizedBox(height: 10),
          _StepperTile(
            label: 'Semitone transpose',
            valueText: _transpose > 0 ? '+$_transpose' : '$_transpose',
            onDecrement:
                _transpose > -6 ? () => _update(transpose: _transpose - 1) : null,
            onIncrement:
                _transpose < 6 ? () => _update(transpose: _transpose + 1) : null,
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: colors.elevated,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: colors.border, width: 1),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Resulting key',
                      style: TextStyle(fontSize: 11, color: colors.muted),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      soundingKey,
                      style: chordiMonoStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: colors.ink,
                      ),
                    ),
                  ],
                ),
                if (_capo > 0)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        'Played shapes',
                        style: TextStyle(fontSize: 11, color: colors.muted),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        shapesKey,
                        style: chordiMonoStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: colors.accent,
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            style: FilledButton.styleFrom(
              backgroundColor: colors.accent,
              foregroundColor: colors.onAccent,
              elevation: 0,
              padding: const EdgeInsets.symmetric(vertical: 13),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            child: const Text(
              'Done',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// SPEED SHEET
// ============================================================================

Future<void> showSpeedSheet(
  BuildContext context, {
  required double speed,
  required ValueChanged<double> onChanged,
}) {
  return _showHardwareSheet<void>(
    context,
    builder: (_) => _SpeedSheet(initialSpeed: speed, onChanged: onChanged),
  );
}

class _SpeedSheet extends StatefulWidget {
  const _SpeedSheet({
    required this.initialSpeed,
    required this.onChanged,
  });

  final double initialSpeed;
  final ValueChanged<double> onChanged;

  @override
  State<_SpeedSheet> createState() => _SpeedSheetState();
}

class _SpeedSheetState extends State<_SpeedSheet> {
  static const List<double> _presets = [0.50, 0.75, 0.85, 1.00, 1.25];
  late double _speed;

  @override
  void initState() {
    super.initState();
    _speed = widget.initialSpeed.clamp(0.50, 1.50);
  }

  void _setSpeed(double next) {
    final snapped = ((next * 20).round() / 20).clamp(0.50, 1.50);
    setState(() => _speed = snapped);
    widget.onChanged(snapped);
  }

  @override
  Widget build(BuildContext context) {
    final colors = ChordiColors.of(context);
    return _SheetScaffold(
      title: 'Playback Speed',
      subtitle: 'Pitch locked',
      trailing: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: colors.elevated,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: colors.border, width: 1),
        ),
        child: Text(
          '${_speed.toStringAsFixed(2)}x',
          style: chordiMonoStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: colors.accent,
          ),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: List.generate(_presets.length, (i) {
              final preset = _presets[i];
              final selected = (_speed - preset).abs() < 0.005;
              return Expanded(
                child: Padding(
                  padding: EdgeInsets.only(left: i == 0 ? 0 : 6),
                  child: OutlinedButton(
                    onPressed: () => _setSpeed(preset),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      backgroundColor:
                          selected ? colors.accentSoft : colors.canvas,
                      foregroundColor: selected ? colors.accent : colors.ink,
                      side: BorderSide(
                        color: selected ? colors.accent : colors.border,
                        width: 1,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    child: Text(
                      '${preset.toStringAsFixed(2)}x',
                      style: chordiMonoStyle(
                        fontSize: 11.5,
                        fontWeight:
                            selected ? FontWeight.w700 : FontWeight.w500,
                        color: selected ? colors.accent : colors.ink,
                      ),
                    ),
                  ),
                ),
              );
            }),
          ),
          const SizedBox(height: 16),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              activeTrackColor: colors.accent,
              inactiveTrackColor: colors.border,
              thumbColor: colors.accent,
              overlayColor: colors.accentSoft,
              trackHeight: 3,
            ),
            child: Slider(
              value: _speed,
              min: 0.50,
              max: 1.50,
              divisions: 20,
              onChanged: _setSpeed,
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  '0.50x',
                  style: chordiMonoStyle(fontSize: 11, color: colors.muted),
                ),
                Row(
                  children: [
                    Icon(
                      Icons.graphic_eq_rounded,
                      size: 14,
                      color: colors.muted,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      'Pitch locked',
                      style: TextStyle(fontSize: 11.5, color: colors.muted),
                    ),
                  ],
                ),
                Text(
                  '1.50x',
                  style: chordiMonoStyle(fontSize: 11, color: colors.muted),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            style: FilledButton.styleFrom(
              backgroundColor: colors.accent,
              foregroundColor: colors.onAccent,
              elevation: 0,
              padding: const EdgeInsets.symmetric(vertical: 13),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            child: const Text(
              'Done',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// STRUMMING PATTERNS SHEET
// ============================================================================

Future<void> showStrummingSheet(
  BuildContext context, {
  required StrummingPattern selected,
  required StrummingPattern suggested,
  required ValueChanged<StrummingPattern> onSelected,
}) {
  return _showHardwareSheet<void>(
    context,
    builder: (sheetContext) {
      final colors = ChordiColors.of(sheetContext);
      final maxListHeight = MediaQuery.sizeOf(sheetContext).height * 0.62;
      return _SheetScaffold(
        title: 'Strumming Patterns',
        subtitle: 'Select a rhythm guide for the beat bar',
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxListHeight),
          child: ListView.separated(
            shrinkWrap: true,
            itemCount: strummingPatterns.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (context, index) {
              final pattern = strummingPatterns[index];
              final isSelected = pattern.id == selected.id;
              final isSuggested = pattern.id == suggested.id;
              return Material(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(10),
                child: InkWell(
                  onTap: () {
                    onSelected(pattern);
                    Navigator.of(sheetContext).pop();
                  },
                  borderRadius: BorderRadius.circular(10),
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: isSelected ? colors.accentSoft : colors.canvas,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: isSelected ? colors.accent : colors.border,
                        width: isSelected ? 1.4 : 1,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Wrap(
                                crossAxisAlignment: WrapCrossAlignment.center,
                                spacing: 6,
                                runSpacing: 4,
                                children: [
                                  Text(
                                    pattern.name,
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                      color: colors.ink,
                                    ),
                                  ),
                                  _MicroTag(
                                    label: pattern.timeSignature,
                                    colors: colors,
                                  ),
                                  if (isSuggested)
                                    _MicroTag(
                                      label: 'Suggested',
                                      colors: colors,
                                      accent: true,
                                    ),
                                ],
                              ),
                            ),
                            Text(
                              '${pattern.bpmMin.round()}-${pattern.bpmMax.round()} BPM',
                              style: chordiMonoStyle(
                                fontSize: 10.5,
                                color: colors.muted,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          pattern.description,
                          style: TextStyle(fontSize: 11.5, color: colors.muted),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: List.generate(pattern.steps.length, (i) {
                            final step = pattern.steps[i];
                            final isAccent = pattern.accents.contains(i);
                            final isRest = step == '-';
                            return Expanded(
                              child: Container(
                                height: 24,
                                margin: EdgeInsets.only(left: i == 0 ? 0 : 3),
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: (isAccent && !isRest)
                                      ? colors.accentSoft
                                      : (isRest
                                          ? Colors.transparent
                                          : colors.surface),
                                  borderRadius: BorderRadius.circular(5),
                                  border: Border.all(
                                    color: (isAccent && !isRest)
                                        ? colors.accent
                                        : colors.border,
                                    width: 1,
                                  ),
                                ),
                                child: Text(
                                  step,
                                  style: chordiMonoStyle(
                                    fontSize: 11,
                                    fontWeight: isAccent
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                    color: (isAccent && !isRest)
                                        ? colors.accent
                                        : (isRest ? colors.muted : colors.ink),
                                  ),
                                ),
                              ),
                            );
                          }),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      );
    },
  );
}

// ============================================================================
// KEY SECTIONS / MODULATIONS SHEET
// ============================================================================

String _formatTimestamp(double seconds) {
  final total = seconds.isFinite && seconds > 0 ? seconds.round() : 0;
  final mins = total ~/ 60;
  final secs = total % 60;
  return '${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
}

Future<void> showKeySectionsSheet(
  BuildContext context, {
  required List<KeySection> sections,
  required int totalShift,
  required ValueChanged<double> onJumpToTime,
}) {
  return _showHardwareSheet<void>(
    context,
    builder: (sheetContext) {
      final colors = ChordiColors.of(sheetContext);
      final maxListHeight = MediaQuery.sizeOf(sheetContext).height * 0.55;
      return _SheetScaffold(
        title: 'Key Sections',
        subtitle: sections.isEmpty
            ? 'No modulations detected'
            : 'Tap a section to jump',
        child: sections.isEmpty
            ? Container(
                padding: const EdgeInsets.symmetric(vertical: 28),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: colors.canvas,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: colors.border, width: 1),
                ),
                child: Text(
                  'Single key chart',
                  style: chordiMonoStyle(fontSize: 13, color: colors.muted),
                ),
              )
            : ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxListHeight),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: sections.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    final section = sections[index];
                    final shiftedKey = transposeKeyLabel(section.key, totalShift);
                    final timeRange =
                        '${_formatTimestamp(section.start)} - ${_formatTimestamp(section.end)}';
                    return Material(
                      color: Colors.transparent,
                      borderRadius: BorderRadius.circular(10),
                      child: InkWell(
                        onTap: () {
                          onJumpToTime(section.start);
                          Navigator.of(sheetContext).pop();
                        },
                        borderRadius: BorderRadius.circular(10),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 12,
                          ),
                          decoration: BoxDecoration(
                            color: colors.canvas,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: colors.border, width: 1),
                          ),
                          child: Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: colors.elevated,
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                    color: colors.border,
                                    width: 1,
                                  ),
                                ),
                                child: Text(
                                  '${index + 1}',
                                  style: chordiMonoStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: colors.muted,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      shiftedKey,
                                      style: chordiMonoStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w700,
                                        color: colors.ink,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      totalShift != 0
                                          ? '$timeRange | orig ${section.key}'
                                          : timeRange,
                                      style: chordiMonoStyle(
                                        fontSize: 11,
                                        color: colors.muted,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Icon(
                                Icons.play_circle_outline_rounded,
                                size: 20,
                                color: colors.accent,
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
      );
    },
  );
}

// ============================================================================
// CHORD FIXER SHEET
// ============================================================================

Future<void> showChordFixerSheet(
  BuildContext context, {
  required String originalDisplay,
  required String currentHarte,
  required bool hasOverride,
  required ValueChanged<String?> onSaveHarte,
}) {
  return _showHardwareSheet<void>(
    context,
    builder: (_) => _ChordFixerSheet(
      originalDisplay: originalDisplay,
      currentHarte: currentHarte,
      hasOverride: hasOverride,
      onSaveHarte: onSaveHarte,
    ),
  );
}

class _ChordFixerSheet extends StatefulWidget {
  const _ChordFixerSheet({
    required this.originalDisplay,
    required this.currentHarte,
    required this.hasOverride,
    required this.onSaveHarte,
  });

  final String originalDisplay;
  final String currentHarte;
  final bool hasOverride;
  final ValueChanged<String?> onSaveHarte;

  @override
  State<_ChordFixerSheet> createState() => _ChordFixerSheetState();
}

class _ChordFixerSheetState extends State<_ChordFixerSheet> {
  static const List<String> _roots = [
    'C',
    'C#',
    'D',
    'Eb',
    'E',
    'F',
    'F#',
    'G',
    'Ab',
    'A',
    'Bb',
    'B',
  ];

  static const List<String> _qualities = [
    'maj',
    'min',
    '7',
    'maj7',
    'min7',
    'sus2',
    'sus4',
    'dim',
    'aug',
    '5',
  ];

  late String _root;
  late String _quality;

  @override
  void initState() {
    super.initState();
    final parsed = parseChordLabel(widget.currentHarte);
    if (parsed != null) {
      _root = _roots[parsed.rootPc % 12];
      final normalizedQ = parsed.quality == 'hdim7' ? 'dim' : parsed.quality;
      _quality = _qualities.contains(normalizedQ) ? normalizedQ : 'maj';
    } else {
      _root = 'C';
      _quality = 'maj';
    }
  }

  String get _selectedHarte => '$_root:$_quality';

  @override
  Widget build(BuildContext context) {
    final colors = ChordiColors.of(context);
    final previewDisplay = formatChord(
      _selectedHarte,
      useFlats: _root.contains('b'),
    );
    final voicings = getChordVoicings(
      _selectedHarte,
      instrument: InstrumentType.guitar,
      maxVoicings: 1,
    );
    final previewVoicing = voicings.isNotEmpty ? voicings.first : null;

    return _SheetScaffold(
      title: 'Fix Chord',
      subtitle: 'Original: ${widget.originalDisplay}',
      trailing: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: colors.accentSoft,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: colors.accent, width: 1),
        ),
        child: Text(
          previewDisplay,
          style: chordiMonoStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: colors.accent,
          ),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FretboardDiagram(
                voicing: previewVoicing,
                chordLabel: previewDisplay,
                instrument: InstrumentType.guitar,
                width: 96,
                height: 120,
                compact: true,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Root',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: colors.muted,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: _roots.map((r) {
                        final selected = r == _root;
                        return _ChoiceChipBox(
                          label: r,
                          selected: selected,
                          colors: colors,
                          minWidth: 38,
                          onTap: () => setState(() => _root = r),
                        );
                      }).toList(),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            'Quality',
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: colors.muted,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: _qualities.map((q) {
              final selected = q == _quality;
              return _ChoiceChipBox(
                label: q,
                selected: selected,
                colors: colors,
                minWidth: 50,
                onTap: () => setState(() => _quality = q),
              );
            }).toList(),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: widget.hasOverride
                      ? () {
                          widget.onSaveHarte(null);
                          Navigator.of(context).pop();
                        }
                      : () => Navigator.of(context).pop(),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: colors.ink,
                    side: BorderSide(color: colors.border, width: 1),
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  child: Text(
                    widget.hasOverride ? 'Reset to original' : 'Cancel',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton(
                  onPressed: () {
                    widget.onSaveHarte(_selectedHarte);
                    Navigator.of(context).pop();
                  },
                  style: FilledButton.styleFrom(
                    backgroundColor: colors.accent,
                    foregroundColor: colors.onAccent,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  child: const Text(
                    'Save fix',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ChoiceChipBox extends StatelessWidget {
  const _ChoiceChipBox({
    required this.label,
    required this.selected,
    required this.colors,
    required this.minWidth,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final ChordiColors colors;
  final double minWidth;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(7),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(7),
        child: Container(
          constraints: BoxConstraints(minWidth: minWidth),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: selected ? colors.accentSoft : colors.canvas,
            borderRadius: BorderRadius.circular(7),
            border: Border.all(
              color: selected ? colors.accent : colors.border,
              width: 1,
            ),
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: chordiMonoStyle(
              fontSize: 12,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? colors.accent : colors.ink,
              height: 1.0,
            ),
          ),
        ),
      ),
    );
  }
}

// ============================================================================
// PLAYER OPTIONS SHEET
// ============================================================================

Future<void> showPlayerOptionsSheet(
  BuildContext context, {
  required int latencyMs,
  required bool simplifiedChords,
  required bool leftHanded,
  required InstrumentType instrument,
  required bool preRollEnabled,
  required bool autoScroll,
  required bool showNativeScript,
  required bool hasNativeScript,
  required ValueChanged<int> onLatencyChanged,
  required ValueChanged<bool> onSimplifiedChanged,
  required ValueChanged<bool> onLeftHandedChanged,
  required ValueChanged<InstrumentType> onInstrumentChanged,
  required ValueChanged<bool> onPreRollChanged,
  required ValueChanged<bool> onAutoScrollChanged,
  required ValueChanged<bool> onNativeScriptChanged,
}) {
  return _showHardwareSheet<void>(
    context,
    builder: (_) => _PlayerOptionsSheet(
      latencyMs: latencyMs,
      simplifiedChords: simplifiedChords,
      leftHanded: leftHanded,
      instrument: instrument,
      preRollEnabled: preRollEnabled,
      autoScroll: autoScroll,
      showNativeScript: showNativeScript,
      hasNativeScript: hasNativeScript,
      onLatencyChanged: onLatencyChanged,
      onSimplifiedChanged: onSimplifiedChanged,
      onLeftHandedChanged: onLeftHandedChanged,
      onInstrumentChanged: onInstrumentChanged,
      onPreRollChanged: onPreRollChanged,
      onAutoScrollChanged: onAutoScrollChanged,
      onNativeScriptChanged: onNativeScriptChanged,
    ),
  );
}

class _PlayerOptionsSheet extends StatefulWidget {
  const _PlayerOptionsSheet({
    required this.latencyMs,
    required this.simplifiedChords,
    required this.leftHanded,
    required this.instrument,
    required this.preRollEnabled,
    required this.autoScroll,
    required this.showNativeScript,
    required this.hasNativeScript,
    required this.onLatencyChanged,
    required this.onSimplifiedChanged,
    required this.onLeftHandedChanged,
    required this.onInstrumentChanged,
    required this.onPreRollChanged,
    required this.onAutoScrollChanged,
    required this.onNativeScriptChanged,
  });

  final int latencyMs;
  final bool simplifiedChords;
  final bool leftHanded;
  final InstrumentType instrument;
  final bool preRollEnabled;
  final bool autoScroll;
  final bool showNativeScript;
  final bool hasNativeScript;
  final ValueChanged<int> onLatencyChanged;
  final ValueChanged<bool> onSimplifiedChanged;
  final ValueChanged<bool> onLeftHandedChanged;
  final ValueChanged<InstrumentType> onInstrumentChanged;
  final ValueChanged<bool> onPreRollChanged;
  final ValueChanged<bool> onAutoScrollChanged;
  final ValueChanged<bool> onNativeScriptChanged;

  @override
  State<_PlayerOptionsSheet> createState() => _PlayerOptionsSheetState();
}

class _PlayerOptionsSheetState extends State<_PlayerOptionsSheet> {
  late int _latencyMs;
  late bool _simplifiedChords;
  late bool _leftHanded;
  late InstrumentType _instrument;
  late bool _preRollEnabled;
  late bool _autoScroll;
  late bool _showNativeScript;

  @override
  void initState() {
    super.initState();
    _latencyMs = widget.latencyMs;
    _simplifiedChords = widget.simplifiedChords;
    _leftHanded = widget.leftHanded;
    _instrument = widget.instrument;
    _preRollEnabled = widget.preRollEnabled;
    _autoScroll = widget.autoScroll;
    _showNativeScript = widget.showNativeScript;
  }

  void _setLatency(int next) {
    final clamped = next.clamp(-500, 500);
    setState(() => _latencyMs = clamped);
    widget.onLatencyChanged(clamped);
  }

  @override
  Widget build(BuildContext context) {
    final colors = ChordiColors.of(context);
    final maxHeight = MediaQuery.sizeOf(context).height * 0.62;
    final latencyLabel = _latencyMs > 0 ? '+${_latencyMs}ms' : '${_latencyMs}ms';

    return _SheetScaffold(
      title: 'Player Options',
      subtitle: 'Instrument | Sync | Display',
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
              // Bluetooth latency nudge control.
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: colors.canvas,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: colors.border, width: 1),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Bluetooth latency',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: colors.ink,
                          ),
                        ),
                        Text(
                          latencyLabel,
                          style: chordiMonoStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color:
                                _latencyMs == 0 ? colors.muted : colors.accent,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: _LatencyButton(
                            label: '-50ms',
                            colors: colors,
                            onTap: () => _setLatency(_latencyMs - 50),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: _LatencyButton(
                            label: '-10ms',
                            colors: colors,
                            onTap: () => _setLatency(_latencyMs - 10),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: _LatencyButton(
                            label: '0ms',
                            colors: colors,
                            highlighted: _latencyMs == 0,
                            onTap: () => _setLatency(0),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: _LatencyButton(
                            label: '+10ms',
                            colors: colors,
                            onTap: () => _setLatency(_latencyMs + 10),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: _LatencyButton(
                            label: '+50ms',
                            colors: colors,
                            onTap: () => _setLatency(_latencyMs + 50),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),

              // Guitar / Ukulele segmented toggle.
              Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: colors.canvas,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: colors.border, width: 1),
                ),
                child: Row(
                  children: InstrumentType.values.map((inst) {
                    final active = inst == _instrument;
                    return Expanded(
                      child: GestureDetector(
                        onTap: () {
                          setState(() => _instrument = inst);
                          widget.onInstrumentChanged(inst);
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 9),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: active ? colors.accentSoft : Colors.transparent,
                            borderRadius: BorderRadius.circular(7),
                            border: active
                                ? Border.all(color: colors.accent, width: 1)
                                : Border.all(color: Colors.transparent, width: 1),
                          ),
                          child: Text(
                            inst.label,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight:
                                  active ? FontWeight.w700 : FontWeight.w500,
                              color: active ? colors.accent : colors.muted,
                            ),
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ),
              const SizedBox(height: 10),

              // Switch rows.
              Container(
                decoration: BoxDecoration(
                  color: colors.canvas,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: colors.border, width: 1),
                ),
                child: Column(
                  children: [
                    _OptionSwitchRow(
                      title: 'Simplified chords',
                      subtitle: 'Show open beginner triads',
                      value: _simplifiedChords,
                      colors: colors,
                      onChanged: (v) {
                        setState(() => _simplifiedChords = v);
                        widget.onSimplifiedChanged(v);
                      },
                    ),
                    Divider(height: 1, color: colors.border),
                    _OptionSwitchRow(
                      title: 'Left-handed mode',
                      subtitle: 'Mirror fretboard diagrams horizontally',
                      value: _leftHanded,
                      colors: colors,
                      onChanged: (v) {
                        setState(() => _leftHanded = v);
                        widget.onLeftHandedChanged(v);
                      },
                    ),
                    Divider(height: 1, color: colors.border),
                    _OptionSwitchRow(
                      title: '1-bar pre-roll',
                      subtitle: 'Count in before playback starts',
                      value: _preRollEnabled,
                      colors: colors,
                      onChanged: (v) {
                        setState(() => _preRollEnabled = v);
                        widget.onPreRollChanged(v);
                      },
                    ),
                    Divider(height: 1, color: colors.border),
                    _OptionSwitchRow(
                      title: 'Auto-scroll lyrics',
                      subtitle: 'Follow the active song line',
                      value: _autoScroll,
                      colors: colors,
                      onChanged: (v) {
                        setState(() => _autoScroll = v);
                        widget.onAutoScrollChanged(v);
                      },
                    ),
                    if (widget.hasNativeScript) ...[
                      Divider(height: 1, color: colors.border),
                      _OptionSwitchRow(
                        title: 'Native script',
                        subtitle: 'Display original script lyrics',
                        value: _showNativeScript,
                        colors: colors,
                        onChanged: (v) {
                          setState(() => _showNativeScript = v);
                          widget.onNativeScriptChanged(v);
                        },
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            style: FilledButton.styleFrom(
              backgroundColor: colors.accent,
              foregroundColor: colors.onAccent,
              elevation: 0,
              padding: const EdgeInsets.symmetric(vertical: 13),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            child: const Text(
              'Done',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}

class _LatencyButton extends StatelessWidget {
  const _LatencyButton({
    required this.label,
    required this.colors,
    required this.onTap,
    this.highlighted = false,
  });

  final String label;
  final ChordiColors colors;
  final VoidCallback onTap;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton(
      onPressed: onTap,
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
        backgroundColor: highlighted ? colors.accentSoft : colors.surface,
        foregroundColor: highlighted ? colors.accent : colors.ink,
        side: BorderSide(
          color: highlighted ? colors.accent : colors.border,
          width: 1,
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
      ),
      child: Text(
        label,
        style: chordiMonoStyle(
          fontSize: 10.5,
          fontWeight: highlighted ? FontWeight.w700 : FontWeight.w500,
          color: highlighted ? colors.accent : colors.ink,
        ),
      ),
    );
  }
}

class _OptionSwitchRow extends StatelessWidget {
  const _OptionSwitchRow({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.colors,
    required this.onChanged,
  });

  final String title;
  final String subtitle;
  final bool value;
  final ChordiColors colors;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: colors.ink,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  subtitle,
                  style: TextStyle(fontSize: 11, color: colors.muted),
                ),
              ],
            ),
          ),
          Switch(
            value: value,
            activeThumbColor: colors.onAccent,
            activeTrackColor: colors.accent,
            inactiveThumbColor: colors.muted,
            inactiveTrackColor: colors.elevated,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}

class _MicroTag extends StatelessWidget {
  const _MicroTag({
    required this.label,
    required this.colors,
    this.accent = false,
  });

  final String label;
  final ChordiColors colors;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: accent ? colors.accentSoft : colors.elevated,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(
          color: accent ? colors.accent : colors.border,
          width: 1,
        ),
      ),
      child: Text(
        label,
        style: chordiMonoStyle(
          fontSize: 10,
          fontWeight: FontWeight.w600,
          color: accent ? colors.accent : colors.muted,
          height: 1.0,
        ),
      ),
    );
  }
}
