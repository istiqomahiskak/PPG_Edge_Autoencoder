
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/cupertino.dart';

// =====================================
// RECORDED PPG PLOT
// =====================================

class RecordedPPGPlot extends StatelessWidget {
  const RecordedPPGPlot({
    super.key,
    required this.samples,
    required this.sampleIndices,
    required this.sampleRate,
    required this.startSeconds,
    required this.durationSeconds,
  });

  final Float32List samples;
  final Int64List sampleIndices;

  final int sampleRate;

  final double startSeconds;
  final double durationSeconds;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF142B48),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: const Color(0xFF29415F),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Reconstructed PPG',
            style: TextStyle(
              color: Color(0xFFF1F5FF),
              fontSize: 18,
              fontWeight: FontWeight.w700,
            ),
          ),

          const SizedBox(height: 4),

          Text(
            'Recorded signal · $sampleRate Hz',
            style: const TextStyle(
              color: Color(0xFFB0C4DE),
              fontSize: 12,
            ),
          ),

          const SizedBox(height: 16),

          SizedBox(
            width: double.infinity,
            height: 220,
            child: RepaintBoundary(
              child: CustomPaint(
                painter: RecordedPPGPainter(
                  samples: samples,
                  sampleIndices: sampleIndices,
                  sampleRate: sampleRate,
                  startSeconds: startSeconds,
                  durationSeconds: durationSeconds,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// =====================================
// RECORDED PPG PAINTER
// =====================================

class RecordedPPGPainter extends CustomPainter {
  RecordedPPGPainter({
    required this.samples,
    required this.sampleIndices,
    required this.sampleRate,
    required this.startSeconds,
    required this.durationSeconds,
  });

  final Float32List samples;
  final Int64List sampleIndices;

  final int sampleRate;

  final double startSeconds;
  final double durationSeconds;

  static const Color gridColor =
      Color(0xFF29415F);

  static const Color signalColor =
      Color(0xFF60A5FA);

  static const Color labelColor =
      Color(0xFFB0C4DE);

  // Find the first sample index >= target.
  int _lowerBound(int target) {
    int low = 0;
    int high = sampleIndices.length;

    while (low < high) {
      final middle = (low + high) ~/ 2;

      if (sampleIndices[middle] < target) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }

    return low;
  }

  void _drawText(
    Canvas canvas,
    String text,
    Offset position, {
    bool alignRight = false,
    bool alignCenter = false,
  }) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: const TextStyle(
          color: labelColor,
          fontSize: 10,
        ),
      ),
      textDirection: TextDirection.ltr,
    );

    painter.layout();

    double x = position.dx;

    if (alignRight) {
      x -= painter.width;
    }

    if (alignCenter) {
      x -= painter.width / 2;
    }

    painter.paint(
      canvas,
      Offset(x, position.dy),
    );

    painter.dispose();
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (samples.isEmpty ||
        sampleIndices.length != samples.length ||
        sampleRate <= 0 ||
        durationSeconds <= 0) {
      return;
    }

    const leftMargin = 52.0;
    const rightMargin = 12.0;
    const topMargin = 10.0;
    const bottomMargin = 32.0;

    final plotWidth =
        size.width - leftMargin - rightMargin;

    final plotHeight =
        size.height - topMargin - bottomMargin;

    if (plotWidth <= 0 || plotHeight <= 0) {
      return;
    }

    final plotRect = Rect.fromLTWH(
      leftMargin,
      topMargin,
      plotWidth,
      plotHeight,
    );

    // =====================================
    // SELECT VISIBLE SAMPLES
    // =====================================

    final startIndex =
        (startSeconds * sampleRate).floor();

    final endIndex =
        ((startSeconds + durationSeconds) *
                sampleRate)
            .ceil();

    final first = _lowerBound(startIndex);
    final last = _lowerBound(endIndex);

    // =====================================
    // CALCULATE VISIBLE AMPLITUDE RANGE
    // =====================================

    double minValue = double.infinity;
    double maxValue = double.negativeInfinity;

    for (int i = first; i < last; i++) {
      final value = samples[i];

      if (!value.isFinite) {
        continue;
      }

      minValue = math.min(minValue, value);
      maxValue = math.max(maxValue, value);
    }

    if (!minValue.isFinite ||
        !maxValue.isFinite) {
      minValue = 0.0;
      maxValue = 1.0;
    }

    if (maxValue == minValue) {
      minValue -= 1.0;
      maxValue += 1.0;
    }

    final padding =
        (maxValue - minValue) * 0.08;

    minValue -= padding;
    maxValue += padding;

    final amplitudeRange =
        maxValue - minValue;

    // =====================================
    // DRAW GRID AND AXIS LABELS
    // =====================================

    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1.0;

    for (int i = 0; i <= 10; i++) {
      final x =
          plotRect.left + plotWidth * i / 10;

      canvas.drawLine(
        Offset(x, plotRect.top),
        Offset(x, plotRect.bottom),
        gridPaint,
      );

      if (i.isEven) {
        final time = startSeconds +
            durationSeconds * i / 10;

        _drawText(
          canvas,
          time.toStringAsFixed(1),
          Offset(x, plotRect.bottom + 8),
          alignCenter: true,
        );
      }
    }

    for (int i = 0; i <= 4; i++) {
      final y =
          plotRect.top + plotHeight * i / 4;

      final amplitude =
          maxValue - amplitudeRange * i / 4;

      canvas.drawLine(
        Offset(plotRect.left, y),
        Offset(plotRect.right, y),
        gridPaint,
      );

      _drawText(
        canvas,
        amplitude.toStringAsFixed(0),
        Offset(plotRect.left - 6, y - 6),
        alignRight: true,
      );
    }

    _drawText(
      canvas,
      'Time (s)',
      Offset(
        plotRect.center.dx,
        size.height - 12,
      ),
      alignCenter: true,
    );

    // =====================================
    // DRAW PPG WAVEFORM
    // =====================================

    final path = Path();

    int? previousIndex;
    bool pathStarted = false;

    for (int i = first; i < last; i++) {
      final amplitude = samples[i];
      final sampleIndex = sampleIndices[i];

      if (!amplitude.isFinite) {
        pathStarted = false;
        previousIndex = null;
        continue;
      }

      final sampleTime =
          sampleIndex / sampleRate;

      final relativeTime =
          sampleTime - startSeconds;

      final x = plotRect.left +
          relativeTime /
              durationSeconds *
              plotWidth;

      final normalized =
          (amplitude - minValue) /
              amplitudeRange;

      final y = plotRect.bottom -
          normalized * plotHeight;

      final hasGap = previousIndex != null &&
          sampleIndex != previousIndex + 1;

      if (!pathStarted || hasGap) {
        path.moveTo(x, y);
        pathStarted = true;
      } else {
        path.lineTo(x, y);
      }

      previousIndex = sampleIndex;
    }

    final signalPaint = Paint()
      ..color = signalColor
      ..strokeWidth = 1.8
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;

    canvas.save();

    canvas.clipRect(plotRect);

    canvas.drawPath(path, signalPaint);

    canvas.restore();

    if (first == last) {
      _drawText(
        canvas,
        'No valid samples in this interval',
        Offset(
          plotRect.center.dx,
          plotRect.center.dy - 6,
        ),
        alignCenter: true,
      );
    }
  }

  @override
  bool shouldRepaint(
    covariant RecordedPPGPainter oldDelegate,
  ) {
    return oldDelegate.samples != samples ||
        oldDelegate.sampleIndices != sampleIndices ||
        oldDelegate.sampleRate != sampleRate ||
        oldDelegate.startSeconds != startSeconds ||
        oldDelegate.durationSeconds != durationSeconds;
  }
}
