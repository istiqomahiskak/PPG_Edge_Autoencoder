import 'dart:convert';
import 'dart:io';

import 'package:tflite_flutter/tflite_flutter.dart';

import 'ppg_arrhythmia_classifier.dart';

class _FusionPrediction {
  const _FusionPrediction(this.scores, this.gate);
  final List<double> scores;
  final double gate;
}

class FusionArrhythmiaClassifier {
  static const modelPath = 'assets/models/arrhythmia_late2_fusion.tflite';
  static const sampleRate = 125;
  static const segmentSize = 3750;
  static const windowSize = 2048;
  static const cropStarts = [0, 851, 1702];

  static Future<Interpreter> _open() async {
    final model = await Interpreter.fromAsset(modelPath);
    try {
      final input = model.getInputTensor(0);
      final outputs = model.getOutputTensors();
      if (input.shape.join(',') != '1,2,2048' ||
          input.type != TensorType.float32 ||
          outputs.length != 2 ||
          outputs.any((t) => t.type != TensorType.float32) ||
          outputs.where((t) => t.shape.join(',') == '1,4').length != 1 ||
          outputs.where((t) => t.shape.join(',') == '1,1').length != 1) {
        throw StateError('Unexpected fusion model tensor contract');
      }
      return model;
    } catch (_) {
      model.close();
      rethrow;
    }
  }

  static _FusionPrediction _run(
    Interpreter model,
    List<double> ppg,
    List<double> ecg,
  ) {
    final tensors = model.getOutputTensors();
    final probIndex = tensors.indexWhere((t) => t.shape.join(',') == '1,4');
    final gateIndex = tensors.indexWhere((t) => t.shape.join(',') == '1,1');
    final scores = [List<double>.filled(4, 0)];
    final gate = [List<double>.filled(1, 0)];
    model.runForMultipleInputs(
      [
        [
          [ppg, ecg],
        ],
      ],
      {probIndex: scores, gateIndex: gate},
    );
    final g = gate.single.single;
    final p = scores.single;
    if (p.any((v) => !v.isFinite || v < 0 || v > 1.001) ||
        (p.fold<double>(0, (a, b) => a + b) - 1).abs() > 0.01 ||
        !g.isFinite ||
        g < 0 ||
        g > 1.001) {
      throw StateError('Invalid fusion model outputs');
    }
    return _FusionPrediction(List<double>.unmodifiable(p), g);
  }

  static Future<PPGAnalysisResult> analyze({
    required String directory,
    bool Function()? cancelled,
  }) async {
    if (!await File('$directory/ppg_ecg.csv').exists() ||
        !await File('$directory/ecg_metadata.json').exists()) {
      throw StateError(
        'This recording contains PPG only. Save a new recording with generated ECG.',
      );
    }
    final meta = jsonDecode(
      await File('$directory/metadata.json').readAsString(),
    ) as Map<String, dynamic>;
    final em = jsonDecode(
      await File('$directory/ecg_metadata.json').readAsString(),
    ) as Map<String, dynamic>;
    final total = meta['total_timeline_samples'];
    if (meta['sample_rate_hz'] != sampleRate ||
        em['sample_rate_hz'] != sampleRate ||
        total is! int ||
        total <= 0) {
      throw const FormatException('Invalid paired timeline or sample rate');
    }
    final model = await _open();
    try {
      final results = <PPGSegmentResult>[];
      final ppg = <double>[];
      final ecg = <double>[];
      var previous = -1,
          previousRow = -1,
          startIndex = 0,
          rejected = 0,
          missing = 0;
      var hasHeader = false;
      await for (final line in File(
        '$directory/ppg_ecg.csv',
      ).openRead().transform(utf8.decoder).transform(const LineSplitter())) {
        if (cancelled?.call() == true) throw StateError('Analysis cancelled');
        if (!hasHeader) {
          if (line.trim() !=
              'sample_index,sequence,window_sample_index,time_s,reconstructed_ppg,valid,generated_ecg,ecg_valid') {
            throw const FormatException('Unexpected paired CSV header');
          }
          hasHeader = true;
          continue;
        }
        if (line.trim().isEmpty) continue;
        final f = line.split(',');
        if (f.length != 8)
          throw const FormatException('Invalid paired CSV row');
        final index = int.parse(f[0]);
        if (index < 0 || index >= total || index <= previousRow)
          throw const FormatException('Invalid paired sample indices');
        previousRow = index;
        if ((f[5] != '0' && f[5] != '1') || (f[7] != '0' && f[7] != '1'))
          throw const FormatException('Invalid validity flags');
        final p = double.tryParse(f[4]);
        final e = double.tryParse(f[6]);
        if (f[5] != '1' || p == null || !p.isFinite) {
          ppg.clear();
          ecg.clear();
          previous = -1;
          continue;
        }
        // Do not stitch discontinuous or missing paired samples.
        if (f[7] != '1' || e == null || !e.isFinite) {
          missing++;
          ppg.clear();
          ecg.clear();
          previous = -1;
          continue;
        }
        if (index != previous + 1) {
          ppg.clear();
          ecg.clear();
        }
        if (ppg.isEmpty) startIndex = index;
        ppg.add(p);
        ecg.add(e);
        previous = index;
        if (ppg.length == segmentSize) {
          if (PPGArrhythmiaClassifier.isFlat(ppg) ||
              PPGArrhythmiaClassifier.isFlat(ecg)) {
            rejected++;
            ppg.clear();
            ecg.clear();
            continue;
          }
          final filteredPpg = PPGArrhythmiaClassifier.filterSegment(ppg);
          // Provisional ECG filter from the supplied classifier preprocessing notebook.
          final filteredEcg = PPGArrhythmiaClassifier.filterSegment(
            ecg,
            ecg: true,
          );
          final avg = List<double>.filled(4, 0);
          var avgGate = 0.0, elapsed = 0.0;
          for (final start in cropStarts) {
            final x = PPGArrhythmiaClassifier.normalizeWindow(
              filteredPpg.sublist(start, start + windowSize),
            );
            final y = PPGArrhythmiaClassifier.normalizeWindow(
              filteredEcg.sublist(start, start + windowSize),
            );
            final watch = Stopwatch()..start();
            final prediction = _run(model, x, y);
            watch.stop();
            elapsed += watch.elapsedMicroseconds / 1000;
            avgGate += prediction.gate / cropStarts.length;
            for (var j = 0; j < 4; j++) {
              avg[j] += prediction.scores[j] / cropStarts.length;
            }
            await Future<void>.delayed(Duration.zero);
            if (cancelled?.call() == true)
              throw StateError('Analysis cancelled');
          }
          results.add(
            PPGSegmentResult(
              startIndex / sampleRate,
              List<double>.unmodifiable(avg),
              elapsed,
              gate: avgGate,
            ),
          );
          ppg.clear();
          ecg.clear();
        }
      }
      if (!hasHeader || results.isEmpty) {
        throw StateError(
          'No complete valid paired 30 s segment. Missing ECG samples: $missing; flat segments: $rejected. Start recording after live ECG is ready.',
        );
      }
      return PPGAnalysisResult(
        results,
        PPGArrhythmiaClassifier.labels,
        sampleRate,
        total,
        rejected,
        missingEcgSamples: missing,
      );
    } finally {
      model.close();
    }
  }
}
