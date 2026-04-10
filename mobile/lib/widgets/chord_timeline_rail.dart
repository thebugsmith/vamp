import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../models/song_chart.dart';
import '../theme/app_theme.dart';

/// DAW-style horizontal scrolling chord timeline rail driven by a fixed
/// playhead at 26% of viewport width.
///
/// Only the [CustomPaint] layer listens to [effectiveTimeListenable] so 60fps
/// audio ticks do not trigger parent widget rebuilds.
class ChordTimelineRail extends StatefulWidget {
  const ChordTimelineRail({
    super.key,
    required this.chords,
    required this.beats,
    required this.downbeats,
    required this.effectiveTimeListenable,
    required this.labelBuilder,
    this.loopStart,
    this.loopEnd,
    this.onSeek,
    this.onChordTap,
    this.pixelsPerSecond = 68.0,
    this.height = 112,
  });

  final List<ChordEvent> chords;
  final List<double> beats;
  final List<double> downbeats;
  final ValueListenable<double> effectiveTimeListenable;
  final String Function(ChordEvent chord) labelBuilder;
  final double? loopStart;
  final double? loopEnd;
  final ValueChanged<double>? onSeek;
  final ValueChanged<ChordEvent>? onChordTap;
  final double pixelsPerSecond;
  final double height;

  @override
  State<ChordTimelineRail> createState() => _ChordTimelineRailState();
}

class _ChordTimelineRailState extends State<ChordTimelineRail> {
  static const double _playheadFraction = 0.26;

  double _dragStartDx = 0.0;
  double _dragStartTime = 0.0;

  double get _maxDuration {
    var maxEnd = 0.0;
    if (widget.chords.isNotEmpty && widget.chords.last.end > maxEnd) {
      maxEnd = widget.chords.last.end;
    }
    if (widget.beats.isNotEmpty && widget.beats.last > maxEnd) {
      maxEnd = widget.beats.last;
    }
    if (widget.downbeats.isNotEmpty && widget.downbeats.last > maxEnd) {
      maxEnd = widget.downbeats.last;
    }
    return maxEnd;
  }

  ChordEvent? _chordAtTime(double t) {
    final chords = widget.chords;
    if (chords.isEmpty) return null;
    var lo = 0;
    var hi = chords.length - 1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      final c = chords[mid];
      if (t < c.start) {
        hi = mid - 1;
      } else if (t >= c.end) {
        lo = mid + 1;
      } else {
        return c;
      }
    }
    return null;
  }

  void _handleTapUp(TapUpDetails details, double width) {
    final callback = widget.onChordTap;
    if (callback == null || widget.pixelsPerSecond <= 0) return;
    final playheadX = width * _playheadFraction;
    final currentTime = widget.effectiveTimeListenable.value;
    final tappedTime =
        currentTime + (details.localPosition.dx - playheadX) / widget.pixelsPerSecond;
    final chord = _chordAtTime(tappedTime);
    if (chord != null) {
      callback(chord);
    }
  }

  void _handleDragStart(DragStartDetails details) {
    if (widget.onSeek == null) return;
    _dragStartDx = details.localPosition.dx;
    _dragStartTime = widget.effectiveTimeListenable.value;
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    final callback = widget.onSeek;
    if (callback == null || widget.pixelsPerSecond <= 0) return;
    final deltaX = details.localPosition.dx - _dragStartDx;
    final rawTime = _dragStartTime - deltaX / widget.pixelsPerSecond;
    final maxEnd = _maxDuration;
    final clamped =
        maxEnd > 0 ? rawTime.clamp(0.0, maxEnd) : math.max(0.0, rawTime);
    callback(clamped);
  }

  @override
  Widget build(BuildContext context) {
    final colors = ChordiColors.of(context);
    final radius = BorderRadius.circular(12);

    return Container(
      height: widget.height,
      decoration: BoxDecoration(
        color: colors.canvas,
        borderRadius: radius,
        border: Border.all(color: colors.border, width: 1),
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: widget.onChordTap != null
                  ? (details) => _handleTapUp(details, width)
                  : null,
              onHorizontalDragStart:
                  widget.onSeek != null ? _handleDragStart : null,
              onHorizontalDragUpdate:
                  widget.onSeek != null ? _handleDragUpdate : null,
              child: ValueListenableBuilder<double>(
                valueListenable: widget.effectiveTimeListenable,
                builder: (context, currentTime, _) {
                  return CustomPaint(
                    size: Size(width, widget.height),
                    painter: _ChordTimelinePainter(
                      chords: widget.chords,
                      beats: widget.beats,
                      downbeats: widget.downbeats,
                      currentTime: currentTime,
                      labelBuilder: widget.labelBuilder,
                      loopStart: widget.loopStart,
                      loopEnd: widget.loopEnd,
                      pixelsPerSecond: widget.pixelsPerSecond,
                      playheadFraction: _playheadFraction,
                      colors: colors,
                    ),
                  );
                },
              ),
            );
          },
        ),
      ),
    );
  }
}

class _ChordTimelinePainter extends CustomPainter {
  const _ChordTimelinePainter({
    required this.chords,
    required this.beats,
    required this.downbeats,
    required this.currentTime,
    required this.labelBuilder,
    required this.loopStart,
    required this.loopEnd,
    required this.pixelsPerSecond,
    required this.playheadFraction,
    required this.colors,
  });

  final List<ChordEvent> chords;
  final List<double> beats;
  final List<double> downbeats;
  final double currentTime;
  final String Function(ChordEvent chord) labelBuilder;
  final double? loopStart;
  final double? loopEnd;
  final double pixelsPerSecond;
  final double playheadFraction;
  final ChordiColors colors;

  int _lowerBound(List<double> values, double target) {
    var lo = 0;
    var hi = values.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (values[mid] < target) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  int _firstVisibleChord(double windowStart) {
    var lo = 0;
    var hi = chords.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (chords[mid].end < windowStart) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  double _timeToX(double t, double playheadX) {
    return playheadX + (t - currentTime) * pixelsPerSecond;
  }

  void _drawLoopBadge(
    Canvas canvas, {
    required String label,
    required double x,
    required double top,
    required bool alignRight,
  }) {
    final badgeW = 14.0;
    final badgeH = 14.0;
    final left = alignRight ? x - badgeW : x;
    final rect = Rect.fromLTWH(left, top, badgeW, badgeH);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(3)),
      Paint()..color = colors.accent,
    );
    final tp = TextPainter(
      text: TextSpan(
        text: label,
        style: chordiMonoStyle(
          fontSize: 9,
          fontWeight: FontWeight.w700,
          color: colors.onAccent,
          height: 1.0,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(
      canvas,
      Offset(left + (badgeW - tp.width) * 0.5, top + (badgeH - tp.height) * 0.5),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0 || pixelsPerSecond <= 0) return;

    final playheadX = size.width * playheadFraction;
    const topRailHeight = 18.0;
    final trackTop = topRailHeight + 6.0;
    final trackBottom = size.height - 14.0;
    final trackHeight = math.max(24.0, trackBottom - trackTop);
    final windowStart = currentTime - playheadX / pixelsPerSecond - 0.5;
    final windowEnd =
        currentTime + (size.width - playheadX) / pixelsPerSecond + 0.5;

    // 1. Subtle top rail background and divider line.
    canvas.drawRect(
      Rect.fromLTWH(0, 0, size.width, topRailHeight),
      Paint()..color = colors.surface,
    );
    canvas.drawLine(
      const Offset(0, topRailHeight),
      Offset(size.width, topRailHeight),
      Paint()
        ..color = colors.border
        ..strokeWidth = 1.0,
    );

    // 2. A-B loop region band and top markers.
    final hasLoop =
        loopStart != null && loopEnd != null && loopEnd! > loopStart!;
    if (hasLoop) {
      final loopLeft = _timeToX(loopStart!, playheadX);
      final loopRight = _timeToX(loopEnd!, playheadX);
      if (loopRight >= -16 && loopLeft <= size.width + 16) {
        final clampedLeft = loopLeft.clamp(0.0, size.width);
        final clampedRight = loopRight.clamp(0.0, size.width);
        if (clampedRight > clampedLeft) {
          canvas.drawRect(
            Rect.fromLTRB(clampedLeft, 0, clampedRight, size.height),
            Paint()..color = colors.accent.withValues(alpha: 0.08),
          );
          canvas.drawRect(
            Rect.fromLTRB(clampedLeft, 0, clampedRight, topRailHeight),
            Paint()..color = colors.accent.withValues(alpha: 0.22),
          );
        }

        final edgePaint = Paint()
          ..color = colors.accent.withValues(alpha: 0.78)
          ..strokeWidth = 1.4;
        if (loopLeft >= -14 && loopLeft <= size.width + 14) {
          canvas.drawLine(
            Offset(loopLeft, 0),
            Offset(loopLeft, size.height),
            edgePaint,
          );
          _drawLoopBadge(canvas, label: 'A', x: loopLeft, top: 2, alignRight: false);
        }
        if (loopRight >= -14 && loopRight <= size.width + 14) {
          canvas.drawLine(
            Offset(loopRight, 0),
            Offset(loopRight, size.height),
            edgePaint,
          );
          _drawLoopBadge(canvas, label: 'B', x: loopRight, top: 2, alignRight: true);
        }
      }
    }

    // 3. Beat ticks and stronger downbeat bar lines.
    if (beats.isNotEmpty) {
      final beatPaint = Paint()
        ..color = colors.border.withValues(alpha: 0.75)
        ..strokeWidth = 1.0;
      var i = _lowerBound(beats, windowStart);
      while (i < beats.length && beats[i] <= windowEnd) {
        final x = _timeToX(beats[i], playheadX);
        canvas.drawLine(
          Offset(x, topRailHeight),
          Offset(x, size.height),
          beatPaint,
        );
        i++;
      }
    }

    if (downbeats.isNotEmpty) {
      final barPaint = Paint()
        ..color = colors.muted.withValues(alpha: 0.45)
        ..strokeWidth = 1.25;
      var i = _lowerBound(downbeats, windowStart);
      while (i < downbeats.length && downbeats[i] <= windowEnd) {
        final x = _timeToX(downbeats[i], playheadX);
        canvas.drawLine(
          Offset(x, topRailHeight - 4),
          Offset(x, size.height),
          barPaint,
        );
        i++;
      }
    }

    // 4. Proportional rounded chord blocks.
    final blockRadius = BorderRadius.circular(8);
    if (chords.isEmpty) {
      final emptyPainter = TextPainter(
        text: TextSpan(
          text: 'No chords',
          style: chordiMonoStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: colors.muted,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      emptyPainter.paint(
        canvas,
        Offset(
          (size.width - emptyPainter.width) * 0.5,
          trackTop + (trackHeight - emptyPainter.height) * 0.5,
        ),
      );
    } else {
      var idx = _firstVisibleChord(windowStart);
      while (idx < chords.length) {
        final chord = chords[idx];
        if (chord.start > windowEnd) break;

        final rawLeft = _timeToX(chord.start, playheadX) + 1.5;
        final rawRight = _timeToX(chord.end, playheadX) - 1.5;
        final right = math.max(rawLeft + 4.0, rawRight);
        final blockWidth = right - rawLeft;

        final isActive = currentTime >= chord.start && currentTime < chord.end;
        final isPast = chord.end <= currentTime;
        final isNoChord = chord.chord == 'N' || chord.chord == 'X';

        final Color fillColor;
        final Color borderColor;
        final double borderWidth;
        final Color labelColor;

        if (isActive && !isNoChord) {
          fillColor = colors.accentSoft;
          borderColor = colors.accent;
          borderWidth = 1.5;
          labelColor = colors.ink;
        } else if (isActive && isNoChord) {
          fillColor = colors.elevated.withValues(alpha: 0.7);
          borderColor = colors.muted.withValues(alpha: 0.7);
          borderWidth = 1.2;
          labelColor = colors.muted;
        } else if (isPast) {
          fillColor = colors.surface.withValues(alpha: 0.45);
          borderColor = colors.border.withValues(alpha: 0.45);
          borderWidth = 1.0;
          labelColor = colors.muted.withValues(alpha: 0.65);
        } else {
          fillColor = isNoChord ? colors.canvas : colors.surface;
          borderColor =
              isNoChord ? colors.border.withValues(alpha: 0.6) : colors.border;
          borderWidth = 1.0;
          labelColor = isNoChord ? colors.muted : colors.ink;
        }

        final rect = Rect.fromLTWH(rawLeft, trackTop, blockWidth, trackHeight);
        final rrect = blockRadius.toRRect(rect);

        canvas.drawRRect(rrect, Paint()..color = fillColor);
        canvas.drawRRect(
          rrect,
          Paint()
            ..color = borderColor
            ..strokeWidth = borderWidth
            ..style = PaintingStyle.stroke,
        );

        canvas.save();
        canvas.clipRRect(rrect);

        // Subtle beat dots along bottom edge inside wide chord blocks.
        if (beats.isNotEmpty && blockWidth >= 34) {
          final dotColor = isActive
              ? colors.accent.withValues(alpha: 0.65)
              : colors.muted.withValues(alpha: isPast ? 0.25 : 0.42);
          final dotPaint = Paint()..color = dotColor;
          final dotY = rect.bottom - 11.0;
          var bIdx = _lowerBound(beats, chord.start + 0.04);
          while (bIdx < beats.length && beats[bIdx] < chord.end - 0.04) {
            final bx = _timeToX(beats[bIdx], playheadX);
            if (bx >= rect.left + 8 && bx <= rect.right - 8) {
              canvas.drawCircle(Offset(bx, dotY), 2.1, dotPaint);
            }
            bIdx++;
          }
        }

        // Chord label inside the block.
        if (blockWidth >= 18) {
          final rawLabel = isNoChord ? '-' : labelBuilder(chord);
          final labelFontSize = isActive ? 20.0 : 16.0;
          final labelPainter = TextPainter(
            text: TextSpan(
              text: rawLabel,
              style: chordiMonoStyle(
                fontSize: labelFontSize,
                fontWeight: isActive ? FontWeight.w700 : FontWeight.w600,
                color: labelColor,
                height: 1.0,
                letterSpacing: -0.3,
              ),
            ),
            maxLines: 1,
            ellipsis: '..',
            textDirection: TextDirection.ltr,
          )..layout(maxWidth: math.max(8.0, blockWidth - 16.0));

          final labelX = rect.left + 9.0;
          final labelY =
              rect.top + (rect.height - (blockWidth >= 34 ? 10.0 : 0.0) - labelPainter.height) * 0.5;
          labelPainter.paint(canvas, Offset(labelX, labelY));
        }

        canvas.restore();
        idx++;
      }
    }

    // 5. Fixed vertical playhead and top triangle indicator.
    final playheadPaint = Paint()
      ..color = colors.accent
      ..strokeWidth = 2.0;
    canvas.drawLine(
      Offset(playheadX, 0),
      Offset(playheadX, size.height),
      playheadPaint,
    );

    final indicatorPath = Path()
      ..moveTo(playheadX - 6.0, 0)
      ..lineTo(playheadX + 6.0, 0)
      ..lineTo(playheadX, 9.0)
      ..close();
    canvas.drawPath(indicatorPath, Paint()..color = colors.accent);

    // Tiny bottom anchor cap on playhead.
    canvas.drawRect(
      Rect.fromCenter(
        center: Offset(playheadX, size.height - 2.0),
        width: 8.0,
        height: 4.0,
      ),
      Paint()..color = colors.accent,
    );
  }

  @override
  bool shouldRepaint(covariant _ChordTimelinePainter oldDelegate) {
    return oldDelegate.currentTime != currentTime ||
        oldDelegate.chords != chords ||
        oldDelegate.beats != beats ||
        oldDelegate.downbeats != downbeats ||
        oldDelegate.loopStart != loopStart ||
        oldDelegate.loopEnd != loopEnd ||
        oldDelegate.pixelsPerSecond != pixelsPerSecond ||
        oldDelegate.colors != colors;
  }
}
