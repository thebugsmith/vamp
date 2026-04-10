import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/app_settings.dart';
import '../music/chord_voicings.dart';
import '../theme/app_theme.dart';

/// Draws a crisp vector fretboard diagram for Guitar (6 strings) or
/// Ukulele (4 strings), with optional left-handed mirroring.
class FretboardPainter extends CustomPainter {
  const FretboardPainter({
    required this.voicing,
    required this.colors,
    this.leftHanded = false,
    this.showFingerNumbers = true,
  });

  final ChordVoicing voicing;
  final ChordiColors colors;
  final bool leftHanded;
  final bool showFingerNumbers;

  @override
  void paint(Canvas canvas, Size size) {
    final numStrings = voicing.stringCount;
    if (numStrings < 2 || size.width <= 8 || size.height <= 8) return;

    final baseFret = voicing.baseFret < 1 ? 1 : voicing.baseFret;
    var maxFret = 0;
    for (final fret in voicing.frets) {
      if (fret > maxFret) maxFret = fret;
    }
    final fretSpan = maxFret > 0 ? (maxFret - baseFret + 1) : 4;
    final fretRows = math.max(4, math.min(5, fretSpan));

    final topMargin = (size.height * 0.16).clamp(12.0, 26.0);
    final bottomPad = (size.height * 0.06).clamp(4.0, 10.0);
    final sidePad = (size.width * 0.10).clamp(6.0, 16.0);
    final fretLabelGutter =
        baseFret > 1 ? (size.width * 0.22).clamp(20.0, 38.0) : sidePad;

    final gridLeft = leftHanded ? sidePad : fretLabelGutter;
    final gridRight = size.width - (leftHanded ? fretLabelGutter : sidePad);
    final gridTop = topMargin;
    final gridBottom = size.height - bottomPad;

    final gridWidth = gridRight - gridLeft;
    final gridHeight = gridBottom - gridTop;
    if (gridWidth <= 4 || gridHeight <= 4) return;

    final stringGap = gridWidth / (numStrings - 1);
    final fretGap = gridHeight / fretRows;
    final dotRadius = math
        .min(stringGap * 0.36, fretGap * 0.34)
        .clamp(3.2, 14.0);

    double stringX(int index) {
      final mapped = leftHanded ? (numStrings - 1 - index) : index;
      return gridLeft + mapped * stringGap;
    }

    // 1. Horizontal fret lines.
    final fretLinePaint = Paint()
      ..color = colors.muted.withValues(alpha: 0.42)
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;

    for (var row = 1; row <= fretRows; row++) {
      final y = gridTop + row * fretGap;
      canvas.drawLine(Offset(gridLeft, y), Offset(gridRight, y), fretLinePaint);
    }

    // 2. Vertical string lines with subtle bass-to-treble taper.
    for (var s = 0; s < numStrings; s++) {
      final x = stringX(s);
      final ratio = numStrings > 1 ? s / (numStrings - 1) : 0.0;
      final strokeWidth =
          numStrings >= 6 ? (1.55 - ratio * 0.65) : (1.25 - ratio * 0.35);
      final stringPaint = Paint()
        ..color = colors.muted.withValues(alpha: 0.72)
        ..strokeWidth = strokeWidth
        ..style = PaintingStyle.stroke;
      canvas.drawLine(Offset(x, gridTop), Offset(x, gridBottom), stringPaint);
    }

    // 3. Nut line (thick at fret 1) or subtle top fret line + position marker.
    if (baseFret == 1) {
      final nutHeight = (fretGap * 0.14).clamp(2.5, 4.5);
      final nutPaint = Paint()
        ..color = colors.ink
        ..strokeWidth = nutHeight
        ..strokeCap = StrokeCap.square;
      canvas.drawLine(
        Offset(gridLeft - 0.5, gridTop),
        Offset(gridRight + 0.5, gridTop),
        nutPaint,
      );
    } else {
      final topLinePaint = Paint()
        ..color = colors.muted.withValues(alpha: 0.65)
        ..strokeWidth = 1.4;
      canvas.drawLine(
        Offset(gridLeft, gridTop),
        Offset(gridRight, gridTop),
        topLinePaint,
      );

      final markerFontSize = (fretGap * 0.44).clamp(8.5, 13.0);
      final markerPainter = TextPainter(
        text: TextSpan(
          text: '${baseFret}fr',
          style: chordiMonoStyle(
            fontSize: markerFontSize,
            fontWeight: FontWeight.w600,
            color: colors.muted,
            height: 1.0,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();

      final rowCenterY = gridTop + fretGap * 0.5;
      final markerX = leftHanded
          ? gridRight + math.max(4.0, (fretLabelGutter - markerPainter.width) * 0.45)
          : math.max(1.0, gridLeft - markerPainter.width - 5.0);
      markerPainter.paint(
        canvas,
        Offset(markerX, rowCenterY - markerPainter.height * 0.5),
      );
    }

    // 4. Open (O) and muted (X) indicators above the nut.
    final markerY = gridTop - topMargin * 0.52;
    final markerRadius =
        (math.min(stringGap, topMargin) * 0.23).clamp(2.4, 5.2);
    final openPaint = Paint()
      ..color = colors.ink.withValues(alpha: 0.85)
      ..strokeWidth = 1.4
      ..style = PaintingStyle.stroke;
    final mutePaint = Paint()
      ..color = colors.muted
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round;

    for (var s = 0; s < numStrings; s++) {
      final fret = voicing.frets[s];
      final x = stringX(s);
      if (fret == 0) {
        canvas.drawCircle(Offset(x, markerY), markerRadius, openPaint);
      } else if (fret < 0) {
        canvas.drawLine(
          Offset(x - markerRadius, markerY - markerRadius),
          Offset(x + markerRadius, markerY + markerRadius),
          mutePaint,
        );
        canvas.drawLine(
          Offset(x - markerRadius, markerY + markerRadius),
          Offset(x + markerRadius, markerY - markerRadius),
          mutePaint,
        );
      }
    }

    // 5. Rounded barre pills spanning lowest to highest string held at barre fret.
    final accentPaint = Paint()
      ..color = colors.accent
      ..style = PaintingStyle.fill;

    for (final barreFret in voicing.barres) {
      final row = barreFret - baseFret;
      if (row < 0 || row >= fretRows) continue;

      int? firstIdx;
      int? lastIdx;
      for (var s = 0; s < numStrings; s++) {
        if (voicing.frets[s] == barreFret) {
          firstIdx ??= s;
          lastIdx = s;
        }
      }
      if (firstIdx == null || lastIdx == null || firstIdx == lastIdx) continue;

      final xA = stringX(firstIdx);
      final xB = stringX(lastIdx);
      final left = math.min(xA, xB) - dotRadius;
      final right = math.max(xA, xB) + dotRadius;
      final centerY = gridTop + (row + 0.5) * fretGap;
      final pillHalfHeight = dotRadius * 0.92;
      final rect = Rect.fromLTRB(
        left,
        centerY - pillHalfHeight,
        right,
        centerY + pillHalfHeight,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(pillHalfHeight)),
        accentPaint,
      );
    }

    // 6. Finger dots with optional high-contrast finger numbers.
    final numberFontSize = (dotRadius * 1.15).clamp(6.8, 13.5);
    for (var s = 0; s < numStrings; s++) {
      final fret = voicing.frets[s];
      if (fret <= 0) continue;
      final row = fret - baseFret;
      if (row < 0 || row >= fretRows) continue;

      final center = Offset(stringX(s), gridTop + (row + 0.5) * fretGap);
      canvas.drawCircle(center, dotRadius, accentPaint);

      if (showFingerNumbers && s < voicing.fingers.length) {
        final finger = voicing.fingers[s];
        if (finger >= 1 && finger <= 4 && dotRadius >= 5.2) {
          final textPainter = TextPainter(
            text: TextSpan(
              text: '$finger',
              style: chordiMonoStyle(
                fontSize: numberFontSize,
                fontWeight: FontWeight.w700,
                color: colors.onAccent,
                height: 1.0,
              ),
            ),
            textDirection: TextDirection.ltr,
          )..layout();
          textPainter.paint(
            canvas,
            Offset(
              center.dx - textPainter.width * 0.5,
              center.dy - textPainter.height * 0.5,
            ),
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant FretboardPainter oldDelegate) {
    return oldDelegate.voicing != voicing ||
        oldDelegate.colors != colors ||
        oldDelegate.leftHanded != leftHanded ||
        oldDelegate.showFingerNumbers != showFingerNumbers;
  }
}

/// Bordered hardware card (or compact inline frame) wrapping [FretboardPainter].
class FretboardDiagram extends StatelessWidget {
  const FretboardDiagram({
    super.key,
    required this.voicing,
    this.chordLabel,
    this.instrument = InstrumentType.guitar,
    this.leftHanded = false,
    this.showFingerNumbers = true,
    this.showTitle = true,
    this.compact = false,
    this.showCardBorder = true,
    this.onTap,
    this.width,
    this.height,
  });

  final ChordVoicing? voicing;
  final String? chordLabel;
  final InstrumentType instrument;
  final bool leftHanded;
  final bool showFingerNumbers;
  final bool showTitle;
  final bool compact;
  final bool showCardBorder;
  final VoidCallback? onTap;
  final double? width;
  final double? height;

  @override
  Widget build(BuildContext context) {
    final colors = ChordiColors.of(context);
    final activeVoicing = voicing;
    final hasTitle =
        showTitle && chordLabel != null && chordLabel!.trim().isNotEmpty;
    final radius = BorderRadius.circular(compact ? 8 : 12);

    final padding = compact
        ? const EdgeInsets.symmetric(horizontal: 6, vertical: 6)
        : const EdgeInsets.fromLTRB(10, 10, 10, 8);

    final Widget diagramArea = activeVoicing == null
        ? Center(
            child: Text(
              '-',
              style: chordiMonoStyle(
                fontSize: compact ? 18 : 26,
                fontWeight: FontWeight.w600,
                color: colors.muted,
              ),
            ),
          )
        : CustomPaint(
            painter: FretboardPainter(
              voicing: activeVoicing,
              colors: colors,
              leftHanded: leftHanded,
              showFingerNumbers: showFingerNumbers,
            ),
            child: const SizedBox.expand(),
          );

    final Widget innerContent = Column(
      mainAxisSize: height != null ? MainAxisSize.max : MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (hasTitle) ...[
          Text(
            chordLabel!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: chordiMonoStyle(
              fontSize: compact ? 12 : 16,
              fontWeight: FontWeight.w700,
              color: activeVoicing == null ? colors.muted : colors.ink,
              letterSpacing: -0.2,
            ),
          ),
          SizedBox(height: compact ? 2 : 4),
        ],
        if (height != null)
          Expanded(child: diagramArea)
        else
          AspectRatio(
            aspectRatio: instrument == InstrumentType.ukulele ? 0.90 : 0.86,
            child: diagramArea,
          ),
        if (!compact && activeVoicing != null) ...[
          const SizedBox(height: 4),
          Text(
            activeVoicing.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: chordiMonoStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w500,
              color: colors.muted,
            ),
          ),
        ],
      ],
    );

    final decoration = showCardBorder
        ? BoxDecoration(
            color: colors.surface,
            borderRadius: radius,
            border: Border.all(color: colors.border, width: 1),
          )
        : null;

    Widget card = Container(
      width: width,
      height: height,
      padding: padding,
      decoration: decoration,
      child: innerContent,
    );

    if (onTap != null) {
      card = Material(
        color: Colors.transparent,
        borderRadius: radius,
        child: InkWell(
          onTap: onTap,
          borderRadius: radius,
          splashColor: colors.accentSoft,
          highlightColor: colors.accentSoft,
          child: card,
        ),
      );
    }

    return card;
  }
}
