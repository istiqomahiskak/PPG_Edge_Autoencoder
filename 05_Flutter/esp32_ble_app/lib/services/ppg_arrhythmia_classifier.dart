import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:tflite_flutter/tflite_flutter.dart';

class PPGSegmentResult {
  const PPGSegmentResult(this.start, this.scores, this.elapsedMs, {this.gate});
  final double start;
  final List<double> scores;
  final double elapsedMs;
  final double? gate;
}

class PPGAnalysisResult {
  const PPGAnalysisResult(
    this.segments,
    this.labels,
    this.sampleRate,
    this.totalSamples,
    this.rejectedSegments, {
    this.missingEcgSamples = 0,
  });
  final List<PPGSegmentResult> segments;
  final List<String> labels;
  final int sampleRate, totalSamples, rejectedSegments, missingEcgSamples;
}

class PPGArrhythmiaClassifier {
  static const modelPath = 'assets/models/ppg_classifier_v0.tflite';
  static const windowSize = 2048;
  static const segmentSize = 3750;
  static const sampleRate = 125;
  static const cropStarts = [0, 851, 1702];
  static const labels = [
    'Sinus-Origin Rhythm',
    'Atrial Fibrillation',
    'Atrial Flutter',
    'Supraventricular Tachycardia',
  ];

  // scipy.signal.butter(3, (0.5, 8), btype='bandpass', fs=125, output='sos')
  // and scipy.signal.sosfilt_zi(sos). Denominators have a0 = 1.
  static const _sos = [
    [
      0.00475052361098086,
      0.00950104722196173,
      0.00475052361098086,
      -1.57595375909213,
      0.7053619134919527,
    ],
    [1.0, 0.0, -1.0, -1.6710171625506556, 0.6795992982245267],
    [1.0, -2.0, 1.0, -1.9762881531197025, 0.9769457809751023],
  ];
  static const _zi = [
    [0.14208793901954322, -0.09882373536430218],
    [-0.14683846263052355, -0.14683846263052452],
    [0.0, 0.0],
  ];

  static Future<Interpreter> _open() async {
    final model = await Interpreter.fromAsset(modelPath);
    try {
      final input = model.getInputTensor(0);
      final output = model.getOutputTensor(0);
      if (input.shape.join(',') != '1,1,2048' ||
          output.shape.join(',') != '1,4' ||
          input.type != TensorType.float32 ||
          output.type != TensorType.float32) {
        throw StateError(
          'Unexpected classifier tensors: ${input.shape} / ${output.shape}',
        );
      }
      return model;
    } catch (_) {
      model.close();
      rethrow;
    }
  }

  static List<double> _run(Interpreter model, List<double> input) {
    final output = [List<double>.filled(4, 0)];
    model.run([
      [input],
    ], output);
    final values = output.single;
    final sum = values.fold<double>(0, (a, b) => a + b);
    if (values.any((v) => !v.isFinite || v < 0 || v > 1.001) ||
        (sum - 1).abs() > 0.01) {
      throw StateError('Classifier output is not a valid softmax vector');
    }
    return List<double>.unmodifiable(values);
  }

  // A synthetic zero-input test verifies runtime only, not clinical accuracy.
  static Future<void> smokeTest() async {
    final model = await _open();
    try {
      _run(model, List<double>.filled(windowSize, 0));
    } finally {
      model.close();
    }
  }

  static const _ecgSos = [
    [
      0.29123384217688464,
      0.5824676843537693,
      0.29123384217688464,
      0.5837829901102561,
      0.3814907499952065,
    ],
    [1.0, 0.0, -1.0, -0.7589654376277443, -0.21036851205652818],
    [1.0, -2.0, 1.0, -1.9747531585483802, 0.975381899304024],
  ];
  static const _ecgZi = [
    [0.3015260084915645, 0.06510144217833139],
    [-0.5927598506684492, -0.5927598506684492],
    [0.0, 0.0],
  ];

  static List<double> _sosPass(
    List<double> input,
    List<List<double>> sos,
    List<List<double>> zi,
  ) {
    final output = List<double>.of(input);
    final initial = input.first;
    for (var section = 0; section < sos.length; section++) {
      final c = sos[section];
      var z0 = zi[section][0] * initial;
      var z1 = zi[section][1] * initial;
      for (var i = 0; i < output.length; i++) {
        final x = output[i];
        final y = c[0] * x + z0;
        z0 = c[1] * x - c[3] * y + z1;
        z1 = c[2] * x - c[4] * y;
        output[i] = y;
      }
    }
    return output;
  }

  // The notebook filters the full 3750-point PPG segment before cropping.
  // Reproduce scipy SOS forward/backward filtering with default odd padding.
  static List<double> filterSegment(List<double> raw, {bool ecg = false}) {
    if (raw.length != segmentSize)
      throw ArgumentError('Expected 3750 PPG samples');
    final x = Float32List.fromList(raw);
    const pad = 21;
    final ext = <double>[
      for (var i = pad; i >= 1; i--) 2.0 * x.first - x[i],
      ...x,
      for (var i = 1; i <= pad; i++) 2.0 * x.last - x[x.length - 1 - i],
    ];
    final sos = ecg ? _ecgSos : _sos;
    final zi = ecg ? _ecgZi : _zi;
    final forward = _sosPass(Float32List.fromList(ext), sos, zi);
    final backward = _sosPass(
      forward.reversed.toList(),
      sos,
      zi,
    ).reversed.toList();
    // Training notebook writes the result to a float32 dataset.
    return Float32List.fromList(backward.sublist(pad, pad + segmentSize));
  }

  // NumPy population standard deviation, plus the notebook's epsilon.
  static List<double> normalizeWindow(List<double> x) {
    if (x.length != windowSize)
      throw ArgumentError('Expected 2048 PPG samples');
    final mean = x.fold<double>(0, (a, b) => a + b) / x.length;
    final variance =
        x.fold<double>(0, (a, b) => a + (b - mean) * (b - mean)) / x.length;
    final std = math.sqrt(variance);
    if (!std.isFinite || std == 0)
      throw const FormatException('Flat PPG window');
    return Float32List.fromList(
      x.map((v) => (v - mean) / (std + 1e-6)).toList(),
    );
  }

  // Same PPG longest-constant-run threshold as the training notebook.
  static bool isFlat(List<double> values) {
    final x = Float32List.fromList(values);
    var equalDifferences = 0;
    for (var i = 1; i < x.length; i++) {
      equalDifferences = x[i] == x[i - 1] ? equalDifferences + 1 : 0;
      if (equalDifferences > sampleRate) return true;
    }
    return false;
  }

  // Independent of ECG availability. The original saved PPG CSV is authoritative.
  // Never join gaps or create synthetic samples.
  static Future<PPGAnalysisResult> analyze({
    required String directory,
    bool Function()? cancelled,
  }) async {
    final meta = jsonDecode(
      await File('$directory/metadata.json').readAsString(),
    ) as Map<String, dynamic>;
    final rate = meta['sample_rate_hz'];
    if (rate != sampleRate) {
      throw StateError(
        'Recording rate is $rate Hz; classifier requires 125 Hz.',
      );
    }
    final total = meta['total_timeline_samples'];
    if (total is! int || total <= 0)
      throw const FormatException('Invalid PPG timeline');
    final model = await _open();
    try {
      final results = <PPGSegmentResult>[];
      final buffer = <double>[];
      var previous = -1;
      var rejectedSegments = 0;
      var previousRow = -1;
      var startIndex = 0;
      var hasHeader = false;
      await for (final line in File(
        '$directory/ppg.csv',
      ).openRead().transform(utf8.decoder).transform(const LineSplitter())) {
        if (cancelled?.call() == true) throw StateError('Analysis cancelled');
        if (!hasHeader) {
          if (line.trim() !=
              'sample_index,sequence,window_sample_index,time_s,reconstructed_ppg,valid') {
            throw const FormatException('Unexpected PPG CSV schema');
          }
          hasHeader = true;
          continue;
        }
        if (line.trim().isEmpty) continue;
        final f = line.split(',');
        if (f.length != 6) throw const FormatException('Invalid PPG CSV row');
        final index = int.parse(f[0]);
        if (index < 0 || index >= total || index <= previousRow) {
          throw const FormatException('Invalid PPG sample index order');
        }
        previousRow = index;
        if (f[5] != '0' && f[5] != '1') {
          throw const FormatException('Invalid PPG validity flag');
        }
        final value = double.tryParse(f[4]);
        if (f[5] != '1' || value == null || !value.isFinite) {
          buffer.clear();
          previous = -1;
          continue;
        }
        if (index != previous + 1) buffer.clear();
        if (buffer.isEmpty) startIndex = index;
        buffer.add(value);
        previous = index;
        if (buffer.length == segmentSize) {
          if (isFlat(buffer)) {
            rejectedSegments++;
            buffer.clear();
            continue;
          }
          final filtered = filterSegment(buffer);
          final average = List<double>.filled(4, 0);
          var inferenceMs = 0.0;
          for (final start in cropStarts) {
            final input = normalizeWindow(
              filtered.sublist(start, start + windowSize),
            );
            final clock = Stopwatch()..start();
            final scores = _run(model, input);
            clock.stop();
            inferenceMs += clock.elapsedMicroseconds / 1000;
            for (var i = 0; i < 4; i++) {
              average[i] += scores[i] / cropStarts.length;
            }
            await Future<void>.delayed(Duration.zero);
            if (cancelled?.call() == true)
              throw StateError('Analysis cancelled');
          }
          results.add(
            PPGSegmentResult(
              startIndex / sampleRate,
              List<double>.unmodifiable(average),
              inferenceMs,
            ),
          );
          buffer.clear();
        }
      }
      if (!hasHeader || results.isEmpty) {
        throw StateError(
          'No complete contiguous 30-second PPG segment. '
          'Record at least 30 seconds (3750 samples) without gaps or flat runs. Rejected flat segments: $rejectedSegments.',
        );
      }
      return PPGAnalysisResult(
        results,
        labels,
        sampleRate,
        total,
        rejectedSegments,
      );
    } finally {
      model.close();
    }
  }
}
