import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:esp32_ble_app/services/ppg_recorder.dart';
import 'package:esp32_ble_app/services/ppg_storage_reader.dart';
import 'package:esp32_ble_app/services/ppg_storage_verifier.dart';

// =====================================
// TEST DATA GENERATOR
// =====================================

Float32List createSamples({double offset = 0.0}) {
  return Float32List.fromList(
    List<double>.generate(
      PPGRecorder.samplesPerWindow,
      (index) => 1000.0 + index + offset,
    ),
  );
}

// =====================================
// COMPLETED RECORDING GENERATOR
// =====================================

PPGRecorder createRecorder({List<int> sequences = const [10]}) {
  final recorder = PPGRecorder();

  recorder.start(source: PPGDataSource.simulation);

  for (int i = 0; i < sequences.length; i++) {
    recorder.appendWindow(
      sequence: sequences[i],
      samples: createSamples(offset: i * 100.0),
    );
  }

  recorder.stop();

  return recorder;
}

// =====================================
// LOADED RECORDING GENERATOR
// =====================================

PPGLoadedRecording createLoadedRecording(
  PPGRecorder recorder, {
  Float32List? modifiedSamples,
  Int64List? modifiedIndices,
  Map<String, dynamic>? metadataOverrides,
}) {
  final samples = <double>[];
  final sampleIndices = <int>[];

  for (final window in recorder.windows) {
    final windowSamples = window.samples;

    for (int i = 0; i < windowSamples.length; i++) {
      samples.add(windowSamples[i]);

      sampleIndices.add(window.startSampleIndex + i);
    }
  }

  final metadata = <String, dynamic>{
    'schema_version': 1,
    'session_id': 'session_test',
    'data_source': recorder.source.name,
    'sample_rate_hz': PPGRecorder.sampleRate,
    'samples_per_window': PPGRecorder.samplesPerWindow,
    'started_at_utc': recorder.startedAt!.toIso8601String(),
    'stopped_at_utc': (recorder.stoppedAt ?? recorder.startedAt!)
        .toIso8601String(),
    'first_sequence': recorder.firstSequence ?? 0,
    'last_sequence': recorder.lastSequence ?? 0,
    'recorded_windows': recorder.recordedWindows,
    'valid_samples': recorder.validSamples,
    'missing_samples': recorder.missingSamples,
    'missing_windows': recorder.missingWindows,
    'total_timeline_samples': recorder.totalTimelineSamples,
    'duration_seconds': recorder.durationSeconds,
    'csv_missing_policy': 'sparse',
    'csv_file': 'ppg.csv',
  };

  if (metadataOverrides != null) {
    metadata.addAll(metadataOverrides);
  }

  return PPGLoadedRecording(
    metadata: metadata,
    samples: modifiedSamples ?? Float32List.fromList(samples),
    sampleIndices: modifiedIndices ?? Int64List.fromList(sampleIndices),
  );
}

// =====================================
// STORAGE VERIFIER UNIT TESTING
// =====================================

void main() {
  late PPGStorageVerifier verifier;

  setUp(() {
    verifier = PPGStorageVerifier();
  });

  group('PPGStorageVerifier', () {
    // =====================================
    // TEST 01
    // Identical recording
    // =====================================

    test('verifies identical recording', () {
      final recorder = createRecorder();

      final loaded = createLoadedRecording(recorder);

      final result = verifier.verify(recorder: recorder, loaded: loaded);

      expect(result.comparedSamples, 125);
      expect(result.amplitudeMismatches, 0);
      expect(result.indexMismatches, 0);
      expect(result.metadataMatches, isTrue);

      expect(result.mae, 0.0);
      expect(result.rmse, 0.0);
      expect(result.maxAbsoluteError, 0.0);

      expect(result.passed, isTrue);
    });

    // =====================================
    // TEST 02
    // Amplitude mismatch
    // =====================================

    test('detects amplitude mismatch', () {
      final recorder = createRecorder();

      final samples = createSamples();

      samples[20] += 10.0;

      final loaded = createLoadedRecording(recorder, modifiedSamples: samples);

      final result = verifier.verify(recorder: recorder, loaded: loaded);

      expect(result.comparedSamples, 125);
      expect(result.amplitudeMismatches, 1);
      expect(result.indexMismatches, 0);
      expect(result.metadataMatches, isTrue);

      expect(result.passed, isFalse);
    });

    // =====================================
    // TEST 03
    // Sample index mismatch
    // =====================================

    test('detects sample index mismatch', () {
      final recorder = createRecorder();

      final indices = Int64List.fromList(
        List<int>.generate(PPGRecorder.samplesPerWindow, (index) => index),
      );

      indices[50] = 999;

      final loaded = createLoadedRecording(recorder, modifiedIndices: indices);

      final result = verifier.verify(recorder: recorder, loaded: loaded);

      expect(result.amplitudeMismatches, 0);
      expect(result.indexMismatches, 1);
      expect(result.metadataMatches, isTrue);

      expect(result.mae, 0.0);
      expect(result.rmse, 0.0);

      expect(result.passed, isFalse);
    });

    // =====================================
    // TEST 04
    // Metadata mismatch
    // =====================================

    test('detects metadata mismatch', () {
      final recorder = createRecorder();

      final loaded = createLoadedRecording(
        recorder,
        metadataOverrides: {'data_source': 'realSensor'},
      );

      final result = verifier.verify(recorder: recorder, loaded: loaded);

      expect(result.amplitudeMismatches, 0);
      expect(result.indexMismatches, 0);
      expect(result.metadataMatches, isFalse);

      expect(result.passed, isFalse);
    });

    // =====================================
    // TEST 05
    // MAE calculation
    // =====================================

    test('calculates MAE correctly', () {
      final recorder = createRecorder();

      final samples = createSamples();

      samples[0] += 4.0;
      samples[1] -= 6.0;

      final loaded = createLoadedRecording(recorder, modifiedSamples: samples);

      final result = verifier.verify(recorder: recorder, loaded: loaded);

      const expectedMAE = (4.0 + 6.0) / 125;

      expect(result.amplitudeMismatches, 2);

      expect(result.mae, closeTo(expectedMAE, 1e-10));

      expect(result.passed, isFalse);
    });

    // =====================================
    // TEST 06
    // RMSE calculation
    // =====================================

    test('calculates RMSE correctly', () {
      final recorder = createRecorder();

      final samples = createSamples();

      samples[0] += 3.0;
      samples[1] -= 4.0;

      final loaded = createLoadedRecording(recorder, modifiedSamples: samples);

      final result = verifier.verify(recorder: recorder, loaded: loaded);

      final expectedRMSE = math.sqrt((3.0 * 3.0 + 4.0 * 4.0) / 125);

      expect(result.amplitudeMismatches, 2);

      expect(result.rmse, closeTo(expectedRMSE, 1e-10));

      expect(result.passed, isFalse);
    });

    // =====================================
    // TEST 07
    // Maximum absolute error
    // =====================================

    test('calculates maximum absolute error correctly', () {
      final recorder = createRecorder();

      final samples = createSamples();

      samples[0] += 2.0;
      samples[1] -= 15.0;
      samples[2] += 7.0;

      final loaded = createLoadedRecording(recorder, modifiedSamples: samples);

      final result = verifier.verify(recorder: recorder, loaded: loaded);

      expect(result.amplitudeMismatches, 3);

      expect(result.maxAbsoluteError, 15.0);

      expect(result.passed, isFalse);
    });

    // =====================================
    // TEST 08
    // Sample count mismatch
    // =====================================

    test('rejects sample count mismatch', () {
      final recorder = createRecorder();

      final samples = Float32List.fromList(createSamples().take(124).toList());

      final indices = Int64List.fromList(List<int>.generate(124, (i) => i));

      final loaded = createLoadedRecording(
        recorder,
        modifiedSamples: samples,
        modifiedIndices: indices,
        metadataOverrides: {'valid_samples': 124},
      );

      expect(
        () => verifier.verify(recorder: recorder, loaded: loaded),
        throwsA(isA<FormatException>()),
      );
    });

    // =====================================
    // TEST 09
    // Active recording rejection
    // =====================================

    test('rejects active recording', () {
      final recorder = PPGRecorder();

      recorder.start(source: PPGDataSource.simulation);

      recorder.appendWindow(sequence: 10, samples: createSamples());

      final loaded = createLoadedRecording(recorder);

      expect(
        () => verifier.verify(recorder: recorder, loaded: loaded),
        throwsA(isA<StateError>()),
      );
    });

    // =====================================
    // TEST 10
    // Empty recording rejection
    // =====================================

    test('rejects empty recording', () {
      final recorder = PPGRecorder();

      recorder.start(source: PPGDataSource.simulation);

      recorder.stop();

      final loaded = createLoadedRecording(recorder);

      expect(
        () => verifier.verify(recorder: recorder, loaded: loaded),
        throwsA(isA<StateError>()),
      );
    });

    // =====================================
    // TEST 11
    // Missing window verification
    // =====================================

    test('verifies recording with missing windows', () {
      final recorder = createRecorder(sequences: [10, 12]);

      final loaded = createLoadedRecording(recorder);

      final result = verifier.verify(recorder: recorder, loaded: loaded);

      expect(recorder.recordedWindows, 2);
      expect(recorder.missingWindows, 1);
      expect(recorder.validSamples, 250);
      expect(recorder.missingSamples, 125);

      expect(recorder.totalTimelineSamples, 375);

      expect(recorder.durationSeconds, 3.0);

      // Verify sparse sample indices.
      expect(loaded.sampleIndices[0], 0);
      expect(loaded.sampleIndices[124], 124);
      expect(loaded.sampleIndices[125], 250);
      expect(loaded.sampleIndices[249], 374);

      expect(result.comparedSamples, 250);
      expect(result.amplitudeMismatches, 0);
      expect(result.indexMismatches, 0);
      expect(result.metadataMatches, isTrue);

      expect(result.mae, 0.0);
      expect(result.rmse, 0.0);

      expect(result.passed, isTrue);
    });

    // =====================================
    // TEST 12
    // Sequence rollover verification
    // =====================================

    test('verifies uint32 sequence rollover', () {
      final recorder = createRecorder(
        sequences: [0xFFFFFFFE, 0xFFFFFFFF, 0x00000000],
      );

      final loaded = createLoadedRecording(recorder);

      final result = verifier.verify(recorder: recorder, loaded: loaded);

      expect(recorder.recordedWindows, 3);
      expect(recorder.missingWindows, 0);

      expect(recorder.firstSequence, 0xFFFFFFFE);

      expect(recorder.lastSequence, 0);

      expect(recorder.validSamples, 375);
      expect(recorder.durationSeconds, 3.0);

      expect(loaded.sampleIndices.first, 0);
      expect(loaded.sampleIndices.last, 374);

      expect(result.comparedSamples, 375);
      expect(result.amplitudeMismatches, 0);
      expect(result.indexMismatches, 0);
      expect(result.metadataMatches, isTrue);

      expect(result.mae, 0.0);
      expect(result.rmse, 0.0);
      expect(result.maxAbsoluteError, 0.0);

      expect(result.passed, isTrue);
    });
  });
}
