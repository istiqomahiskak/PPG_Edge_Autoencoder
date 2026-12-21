import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:tflite_flutter/tflite_flutter.dart';

class PPGDecoder {
  // Encoder output quantization parameters
  static const double latentScale = 0.0078125;
  static const int latentZeroPoint = 0;

  // Latent tensor dimensions
  static const int latentLength = 8;
  static const int latentChannels = 4;
  static const int latentSize = 32;
  // Decoder output configuration
  static const int outputSize = 125;
  static const int sampleRate = 125;

  // Inference performance
  int lastInferenceTimeUs = 0;

  double get lastInferenceTimeMs => lastInferenceTimeUs / 1000.0;

  static const String modelPath = 'assets/models/ppg_decoder_float32.tflite';

  Interpreter? _interpreter;
  IsolateInterpreter? _isolateInterpreter;

  bool get isReady => _interpreter != null && _isolateInterpreter != null;

  // =====================================
  // INITIALIZE DECODER
  // =====================================

  Future<void> initialize() async {
    if (isReady) {
      return;
    }

    debugPrint('[DECODER] Loading model...');

    final interpreter = await Interpreter.fromAsset(modelPath);

    try {
      final inputTensor = interpreter.getInputTensor(0);

      final outputTensor = interpreter.getOutputTensor(0);

      debugPrint('[DECODER] Input shape: ${inputTensor.shape}');

      debugPrint('[DECODER] Input type: ${inputTensor.type}');

      debugPrint('[DECODER] Output shape: ${outputTensor.shape}');

      debugPrint('[DECODER] Output type: ${outputTensor.type}');

      // Create dedicated decoder isolate
      final isolateInterpreter = await IsolateInterpreter.create(
        address: interpreter.address,
        debugName: 'PPGDecoderIsolate',
      );

      _interpreter = interpreter;
      _isolateInterpreter = isolateInterpreter;

      debugPrint('[DECODER] Model loaded successfully');

      debugPrint('[DECODER] Dedicated isolate initialized');
    } catch (_) {
      interpreter.close();
      rethrow;
    }
  }

  // =====================================
  // LATENT DEQUANTIZATION
  // =====================================

  static Float32List dequantize(Int8List latent) {
    // Validate latent size
    if (latent.length != latentSize) {
      throw ArgumentError('Invalid latent size: ${latent.length}');
    }

    // Allocate Float32 output
    final output = Float32List(latentSize);

    // Convert INT8 to Float32
    for (int i = 0; i < latentSize; i++) {
      output[i] = (latent[i] - latentZeroPoint) * latentScale;
    }

    return output;
  }

  // =====================================
  // DECODER INFERENCE
  // =====================================

  Future<Float32List> decode(
    Float32List latent, {
    required double mean,
    required double stdDev,
  }) async {
    final interpreter = _isolateInterpreter;

    // Validate interpreter
    if (interpreter == null) {
      throw StateError('Decoder isolate is not initialized');
    }

    // Validate latent size
    if (latent.length != latentSize) {
      throw ArgumentError('Invalid latent size: ${latent.length}');
    }

    // Validate normalization metadata
    if (!mean.isFinite || !stdDev.isFinite || stdDev <= 0) {
      throw ArgumentError('Invalid normalization metadata');
    }

    // Reshape input: [1, 8, 4]
    final input = [
      List.generate(
        latentLength,
        (i) => List.generate(
          latentChannels,
          (j) => latent[i * latentChannels + j],
        ),
      ),
    ];

    // Allocate output: [1, 125, 1]
    final output = [
      List.generate(outputSize, (_) => List<double>.filled(1, 0.0)),
    ];

    // Asynchronous inference
    final stopwatch = Stopwatch()..start();

    await interpreter.run(input, output);

    stopwatch.stop();

    lastInferenceTimeUs = stopwatch.elapsedMicroseconds;

    // Denormalization
    final reconstructed = Float32List(outputSize);

    for (int i = 0; i < outputSize; i++) {
      final value = output[0][i][0] * stdDev + mean;

      if (!value.isFinite) {
        throw StateError('Invalid decoder output at index $i');
      }

      reconstructed[i] = value;
    }

    return reconstructed;
  }

  // =====================================
  // RELEASE DECODER
  // =====================================

  Future<void> close() async {
    await _isolateInterpreter?.close();
    _isolateInterpreter = null;

    _interpreter?.close();
    _interpreter = null;
  }
}
