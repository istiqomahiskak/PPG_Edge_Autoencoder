import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter/scheduler.dart';

// =====================================
// SMOOTH RECONSTRUCTED PPG WIDGET
// =====================================

class ReconstructedPPG extends StatefulWidget {
  const ReconstructedPPG({
    super.key,
    required this.samples,
    required this.totalTimelineSamples,
  });

  final ValueNotifier<List<double>> samples;

  final int Function() totalTimelineSamples;

  @override
  State<ReconstructedPPG> createState() => _ReconstructedPPGState();
}

class _ReconstructedPPGState extends State<ReconstructedPPG>
    with SingleTickerProviderStateMixin {
  // =====================================
  // CONFIGURATION
  // =====================================

  static const int sampleRate = 125;

  static const int capacity = 625;

  // Maximum queued playback samples
  static const int maxPendingSamples = 375;

  // Incoming reconstructed samples
  final Queue<double> _pendingSamples = Queue<double>();

  // Samples currently displayed
  final List<double> _displaySamples = [];

  // Dedicated waveform notifier
  final ValueNotifier<List<double>> _displayNotifier =
      ValueNotifier<List<double>>(<double>[]);

  late final Ticker _ticker;

  Duration? _lastTick;

  double _sampleAccumulator = 0.0;

  int _previousTotalSamples = 0;

  // =====================================
  // INITIALIZATION
  // =====================================

  @override
  void initState() {
    super.initState();

    _ticker = createTicker(_onTick);

    widget.samples.addListener(_onNewSamples);

    _onNewSamples();
  }

  // =====================================
  // RECEIVE RECONSTRUCTED DATA
  // =====================================

  void _onNewSamples() {
    final incoming = widget.samples.value;

    // Disconnect or buffer reset
    if (incoming.isEmpty) {
      _resetPlayback();
      return;
    }

    // Total timeline samples including missing data
    final currentTotal = widget.totalTimelineSamples();

    // Handle counter reset
    if (currentTotal < _previousTotalSamples) {
      _resetPlayback();
    }

    // Determine actual number of new samples
    final delta = currentTotal - _previousTotalSamples;

    if (delta <= 0) return;

    final newSampleCount = math.min(delta, incoming.length);

    _previousTotalSamples = currentTotal;

    // Append new valid and missing samples
    final startIndex = incoming.length - newSampleCount;

    _pendingSamples.addAll(incoming.skip(startIndex));

    // Prevent excessive visualization delay
    if (_pendingSamples.length > maxPendingSamples) {
      _pendingSamples.clear();

      _displaySamples
        ..clear()
        ..addAll(incoming.skip(math.max(0, incoming.length - capacity)));

      _displayNotifier.value = List<double>.of(_displaySamples);

      _sampleAccumulator = 0.0;
      _lastTick = null;

      if (_ticker.isActive) {
        _ticker.stop();
      }

      return;
    }

    // Start progressive playback
    if (!_ticker.isActive) {
      _lastTick = null;
      _sampleAccumulator = 0.0;
      _ticker.start();
    }
  }

  // =====================================
  // FRAME-SYNCHRONIZED SAMPLE PLAYBACK
  // =====================================

  void _onTick(Duration elapsed) {
    final previousTick = _lastTick;

    _lastTick = elapsed;

    if (previousTick == null) return;

    // Actual elapsed time between frames
    final deltaSeconds =
        (elapsed - previousTick).inMicroseconds /
        Duration.microsecondsPerSecond;

    // Maintain playback rate at 125 Hz
    _sampleAccumulator += deltaSeconds * sampleRate;

    final requestedSamples = _sampleAccumulator.floor();

    if (requestedSamples <= 0) return;

    final samplesToDisplay = math.min(requestedSamples, _pendingSamples.length);

    // Move queued samples into display buffer
    for (int i = 0; i < samplesToDisplay; i++) {
      _displaySamples.add(_pendingSamples.removeFirst());
    }

    _sampleAccumulator -= samplesToDisplay;

    // Maintain 5-second waveform
    final overflow = _displaySamples.length - capacity;

    if (overflow > 0) {
      _displaySamples.removeRange(0, overflow);
    }

    // Update only waveform widget
    if (samplesToDisplay > 0) {
      _displayNotifier.value = List<double>.of(_displaySamples);
    }

    // Wait for next packet if queue is empty
    if (_pendingSamples.isEmpty) {
      _ticker.stop();

      _sampleAccumulator = 0.0;
      _lastTick = null;
    }
  }

  // =====================================
  // RESET PLAYBACK
  // =====================================

  void _resetPlayback() {
    if (_ticker.isActive) {
      _ticker.stop();
    }

    _pendingSamples.clear();
    _displaySamples.clear();

    _previousTotalSamples = 0;
    _sampleAccumulator = 0.0;
    _lastTick = null;

    _displayNotifier.value = <double>[];
  }

  // =====================================
  // NOTIFIER LIFECYCLE
  // =====================================

  @override
  void didUpdateWidget(covariant ReconstructedPPG oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.samples != widget.samples) {
      oldWidget.samples.removeListener(_onNewSamples);

      _resetPlayback();

      widget.samples.addListener(_onNewSamples);

      _onNewSamples();
    }
  }

  @override
  void dispose() {
    widget.samples.removeListener(_onNewSamples);

    _ticker.dispose();

    _displayNotifier.dispose();

    _pendingSamples.clear();
    _displaySamples.clear();

    super.dispose();
  }

  // =====================================
  // USER INTERFACE
  // =====================================

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),

      decoration: BoxDecoration(
        color: const Color(0xFF142B48),
        border: Border.all(color: const Color(0xFF29415F)),
        borderRadius: BorderRadius.circular(16),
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

          ValueListenableBuilder<List<double>>(
            valueListenable: _displayNotifier,

            builder: (context, data, child) {
              final validData = data.where((value) => value.isFinite).toList();
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,

                children: [
                  Text(
                    data.isEmpty
                        ? 'Waiting for decoded PPG...'
                        : 'Autoencoder output · 125 Hz · '
                              '${data.length}/625 samples',

                    style: const TextStyle(
                      color: Color(0xFFB0C4DE),
                      fontSize: 12,
                    ),
                  ),

                  const SizedBox(height: 12),

                  SizedBox(
                    width: double.infinity,
                    height: 140,

                    child: RepaintBoundary(
                      child: CustomPaint(
                        painter: ReconstructedPPGPainter(data),
                      ),
                    ),
                  ),

                  if (validData.isNotEmpty) ...[
                    const SizedBox(height: 8),

                    Text(
                      'Min: '
                      '${validData.reduce(math.min).toStringAsFixed(1)}'
                      ' | Max: '
                      '${validData.reduce(math.max).toStringAsFixed(1)}',

                      style: const TextStyle(
                        color: Color(0xFFB0C4DE),
                        fontSize: 11,
                      ),
                    ),
                  ],
                ],
              );
            },
          ),

          const SizedBox(height: 6),

          const Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,

            children: [
              Text(
                '−5 s',
                style: TextStyle(color: Color(0xFFB0C4DE), fontSize: 11),
              ),

              Text(
                '−2.5 s',
                style: TextStyle(color: Color(0xFFB0C4DE), fontSize: 11),
              ),

              Text(
                'Latest',
                style: TextStyle(color: Color(0xFFB0C4DE), fontSize: 11),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// =====================================
// SMOOTH PPG WAVEFORM PAINTER
// =====================================

class ReconstructedPPGPainter extends CustomPainter {
  ReconstructedPPGPainter(this.samples);

  final List<double> samples;

  static const int capacity = 625;

  @override
  void paint(Canvas canvas, Size size) {
    // Background grid
    final grid = Paint()
      ..color = const Color(0xFF29415F)
      ..strokeWidth = 1;

    for (int i = 0; i <= 10; i++) {
      final x = size.width * i / 10;

      canvas.drawLine(Offset(x, 0), Offset(x, size.height), grid);
    }

    for (int i = 0; i <= 4; i++) {
      final y = size.height * i / 4;

      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }

    // =====================================
    // MISSING-WINDOW AWARE VISUALIZATION
    // =====================================

    if (samples.length < 2) return;

    // Exclude missing samples from amplitude scaling
    final validSamples = samples.where((value) => value.isFinite).toList();

    if (validSamples.isEmpty) return;

    // Calculate valid amplitude range
    final minimum = validSamples.reduce(math.min);
    final maximum = validSamples.reduce(math.max);

    final range = math.max(maximum - minimum, 0.000001);

    final startIndex = capacity - samples.length;

    final path = Path();

    bool startNewSegment = true;

    for (int i = 0; i < samples.length; i++) {
      final value = samples[i];

      // Break the waveform at missing samples
      if (!value.isFinite) {
        startNewSegment = true;
        continue;
      }

      final x = size.width * (startIndex + i) / (capacity - 1);

      final normalized = (value - minimum) / range;

      final y = size.height * (0.90 - 0.80 * normalized);

      if (startNewSegment) {
        path.moveTo(x, y);
        startNewSegment = false;
      } else {
        path.lineTo(x, y);
      }
    }

    final line = Paint()
      ..color = const Color(0xFF38BDF8)
      ..strokeWidth = 1.8
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;

    canvas.save();

    canvas.clipRect(Offset.zero & size);

    canvas.drawPath(path, line);

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant ReconstructedPPGPainter oldDelegate) {
    return oldDelegate.samples != samples;
  }
}
