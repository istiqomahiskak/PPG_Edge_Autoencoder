import 'dart:math' as math;

import 'ppg_recorder.dart';
import 'ppg_storage_reader.dart';

// =====================================
// VERIFICATION RESULT
// =====================================

class PPGVerificationResult {
  const PPGVerificationResult({
    required this.comparedSamples,
    required this.amplitudeMismatches,
    required this.indexMismatches,
    required this.metadataMatches,
    required this.mae,
    required this.rmse,
    required this.maxAbsoluteError,
  });

  final int comparedSamples;

  final int amplitudeMismatches;

  final int indexMismatches;

  final bool metadataMatches;

  final double mae;

  final double rmse;

  final double maxAbsoluteError;

  bool get passed =>
      comparedSamples > 0 &&
      amplitudeMismatches == 0 &&
      indexMismatches == 0 &&
      metadataMatches &&
      maxAbsoluteError == 0.0;
}

// =====================================
// STORAGE VERIFICATION SERVICE
// =====================================

class PPGStorageVerifier {
  PPGVerificationResult verify({
    required PPGRecorder recorder,
    required PPGLoadedRecording loaded,
  }) {
    // =====================================
    // VALIDATE RECORDING STATE
    // =====================================

    if (recorder.state != PPGRecordingState.completed) {
      throw StateError('Recording must be completed');
    }

    if (recorder.validSamples == 0) {
      throw StateError('Cannot verify empty recording');
    }

    // =====================================
    // VALIDATE SAMPLE COUNT
    // =====================================

    if (recorder.validSamples != loaded.validSamples) {
      throw FormatException(
        'Sample count mismatch: '
        '${recorder.validSamples} != '
        '${loaded.validSamples}',
      );
    }

    // =====================================
    // VALIDATE METADATA
    // =====================================

    final metadataMatches =
        recorder.firstSequence == loaded.firstSequence &&
        recorder.lastSequence == loaded.lastSequence &&
        recorder.recordedWindows == loaded.recordedWindows &&
        recorder.missingSamples == loaded.missingSamples &&
        recorder.totalTimelineSamples == loaded.totalTimelineSamples &&
        recorder.durationSeconds == loaded.durationSeconds &&
        recorder.source.name == loaded.dataSource &&
        recorder.startedAt == loaded.startedAt &&
        recorder.stoppedAt == loaded.stoppedAt &&
        loaded.sampleRate == PPGRecorder.sampleRate;

    // =====================================
    // PREPARE LOADED DATA
    // =====================================

    final restoredSamples = loaded.samples;

    final restoredIndices = loaded.sampleIndices;

    int comparedSamples = 0;

    int amplitudeMismatches = 0;

    int indexMismatches = 0;

    double absoluteErrorSum = 0.0;

    double squaredErrorSum = 0.0;

    double maxAbsoluteError = 0.0;

    // =====================================
    // SAMPLE-BY-SAMPLE COMPARISON
    // =====================================

    for (final window in recorder.windows) {
      final originalSamples = window.samples;

      for (int i = 0; i < originalSamples.length; i++) {
        final original = originalSamples[i];

        final restored = restoredSamples[comparedSamples];

        final expectedIndex = window.startSampleIndex + i;

        final restoredIndex = restoredIndices[comparedSamples];

        // Verify temporal alignment
        if (expectedIndex != restoredIndex) {
          indexMismatches++;
        }

        // Verify amplitude
        if (original != restored) {
          amplitudeMismatches++;
        }

        final error = original - restored;

        final absoluteError = error.abs();

        absoluteErrorSum += absoluteError;

        squaredErrorSum += error * error;

        maxAbsoluteError = math.max(maxAbsoluteError, absoluteError);

        comparedSamples++;
      }
    }

    // =====================================
    // CALCULATE VERIFICATION METRICS
    // =====================================

    final mae = absoluteErrorSum / comparedSamples;

    final rmse = math.sqrt(squaredErrorSum / comparedSamples);

    return PPGVerificationResult(
      comparedSamples: comparedSamples,
      amplitudeMismatches: amplitudeMismatches,
      indexMismatches: indexMismatches,
      metadataMatches: metadataMatches,
      mae: mae,
      rmse: rmse,
      maxAbsoluteError: maxAbsoluteError,
    );
  }
}
