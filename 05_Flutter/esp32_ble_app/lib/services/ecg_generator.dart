import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:tflite_flutter/tflite_flutter.dart';

/// PPG-to-ECG model. Output is standardized, not measured ECG in mV.
class ECGGenerator {
  static const int sampleRate = 125;
  static const int windowSize = 1024;
  static const int hopSize = 125;
  static const String modelPath =
      'assets/models/ppg_to_ecg_21_dual_cross_w1024_float32.tflite';

  Interpreter? _interpreter;
  IsolateInterpreter? _isolate;
  bool _busy = false;
  bool _initializing = false;
  double lastInferenceTimeMs = 0;

  bool get isReady => _interpreter != null && _isolate != null;
  bool get isBusy => _busy;

  Future<void> initialize() async {
    if (isReady) return;
    if (_initializing) throw StateError('ECG initialization already running');
    _initializing = true;
    Interpreter? interpreter;
    try {
      interpreter = await Interpreter.fromAsset(
        modelPath,
        options: InterpreterOptions()..threads = 2,
      );
      interpreter.allocateTensors();
      final input = interpreter.getInputTensor(0);
      final output = interpreter.getOutputTensor(0);
      const shape = [1, windowSize, 1];
      if (!listEquals(input.shape, shape) ||
          !listEquals(output.shape, shape) ||
          input.type != TensorType.float32 ||
          output.type != TensorType.float32) {
        throw StateError('Unexpected ECG model tensor shape or type');
      }
      final isolate = await IsolateInterpreter.create(
        address: interpreter.address,
      );
      _interpreter = interpreter;
      _isolate = isolate;
      debugPrint('[ECG MODEL] Input: ${input.shape} | ${input.type}');
      debugPrint('[ECG MODEL] Output: ${output.shape} | ${output.type}');
      debugPrint('[ECG MODEL] Ready');
    } catch (_) {
      interpreter?.close();
      rethrow;
    } finally {
      _initializing = false;
    }
  }

  /// Same population Z-score as Notebook 07 (epsilon = 1e-6).
  static Float32List normalize(List<double> ppg) {
    if (ppg.length != windowSize || ppg.any((x) => !x.isFinite)) {
      throw ArgumentError('Expected 1024 finite PPG samples');
    }
    final mean = ppg.reduce((a, b) => a + b) / windowSize;
    double variance = 0;
    for (final x in ppg) {
      final d = x - mean;
      variance += d * d;
    }
    final denominator = math.sqrt(variance / windowSize) + 1e-6;
    return Float32List.fromList(
      ppg.map((x) => (x - mean) / denominator).toList(),
    );
  }

  Future<Float32List> generate(List<double> ppg) async {
    final isolate = _isolate;
    if (!isReady || isolate == null) throw StateError('ECG model not ready');
    if (_busy) throw StateError('ECG inference already running');
    _busy = true;
    try {
      final normalized = normalize(ppg);
      final input = [
        List.generate(windowSize, (i) => [normalized[i]]),
      ];
      final output = [
        List.generate(windowSize, (_) => [0.0]),
      ];
      final timer = Stopwatch()..start();
      await isolate.run(input, output);
      timer.stop();
      lastInferenceTimeMs = timer.elapsedMicroseconds / 1000.0;
      final result = Float32List.fromList(output[0].map((x) => x[0]).toList());
      if (result.any((x) => !x.isFinite))
        throw StateError('Non-finite ECG output');
      return result;
    } finally {
      _busy = false;
    }
  }

  /// Synthetic input checks execution only, not clinical or reconstruction accuracy.
  Future<void> smokeTest() async {
    final ppg = List<double>.generate(windowSize, (i) {
      final t = i / sampleRate;
      return math.sin(2 * math.pi * 1.2 * t) +
          0.2 * math.sin(2 * math.pi * 2.4 * t);
    });
    final ecg = await generate(ppg);
    debugPrint('[ECG TEST] Input: ${ppg.length} | Output: ${ecg.length}');
    debugPrint(
      '[ECG TEST] Range: ${ecg.reduce(math.min)} to ${ecg.reduce(math.max)}',
    );
    debugPrint(
      '[ECG TEST] Inference: ${lastInferenceTimeMs.toStringAsFixed(3)} ms',
    );
    debugPrint('[ECG TEST] PASS');
  }

  Future<void> close() async {
    if (_busy || _initializing) throw StateError('ECG model is busy');
    await _isolate?.close();
    _isolate = null;
    _interpreter?.close();
    _interpreter = null;
  }
}
