import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:esp32_ble_app/services/ppg_recorder.dart';

void main() {
  late PPGRecorder recorder;

  // =====================================
  // TEST INITIALIZATION
  // =====================================

  setUp(() {
    recorder = PPGRecorder();
  });

  Float32List createWindow(double value) {
    return Float32List.fromList(List<double>.filled(125, value));
  }

  // =====================================
  // TEST 1: INITIAL STATE
  // =====================================

  test('Initial recorder state', () {
    expect(recorder.state, PPGRecordingState.idle);

    expect(recorder.isRecording, isFalse);
    expect(recorder.recordedWindows, 0);
    expect(recorder.validSamples, 0);
    expect(recorder.totalTimelineSamples, 0);
  });

  // =====================================
  // TEST 2: START RECORDING
  // =====================================

  test('Start recording session', () {
    recorder.start();

    expect(recorder.isRecording, isTrue);

    expect(recorder.state, PPGRecordingState.recording);

    expect(recorder.startedAt, isNotNull);
    expect(recorder.stoppedAt, isNull);
  });

  // =====================================
  // TEST 3: SINGLE WINDOW
  // =====================================

  test('Record one PPG window', () {
    recorder.start();

    final accepted = recorder.appendWindow(
      sequence: 100,
      samples: createWindow(1500),
    );

    expect(accepted, isTrue);

    expect(recorder.recordedWindows, 1);
    expect(recorder.validSamples, 125);
    expect(recorder.totalTimelineSamples, 125);
    expect(recorder.durationSeconds, 1.0);

    expect(recorder.firstSequence, 100);
    expect(recorder.lastSequence, 100);

    expect(recorder.windows.first.startSampleIndex, 0);
  });

  // =====================================
  // TEST 4: SEQUENTIAL WINDOWS
  // =====================================

  test('Record sequential PPG windows', () {
    recorder.start();

    for (int i = 0; i < 5; i++) {
      recorder.appendWindow(
        sequence: 100 + i,
        samples: createWindow(1500.0 + i),
      );
    }

    expect(recorder.recordedWindows, 5);
    expect(recorder.validSamples, 625);
    expect(recorder.missingWindows, 0);
    expect(recorder.durationSeconds, 5.0);

    expect(recorder.windows.last.startSampleIndex, 500);
  });

  // =====================================
  // TEST 5: MISSING WINDOW
  // =====================================

  test('Preserve timeline across missing window', () {
    recorder.start();

    recorder.appendWindow(sequence: 100, samples: createWindow(1000));

    recorder.appendWindow(sequence: 101, samples: createWindow(1100));

    // Sequence 102 is missing

    recorder.appendWindow(sequence: 103, samples: createWindow(1300));

    recorder.appendWindow(sequence: 104, samples: createWindow(1400));

    expect(recorder.recordedWindows, 4);
    expect(recorder.validSamples, 500);

    expect(recorder.missingWindows, 1);
    expect(recorder.missingSamples, 125);

    expect(recorder.totalTimelineSamples, 625);
    expect(recorder.durationSeconds, 5.0);
    expect(recorder.validDurationSeconds, 4.0);

    expect(recorder.windows[2].startSampleIndex, 375);

    expect(recorder.windows[3].startSampleIndex, 500);

    expect(recorder.missingRate, 20.0);
  });

  // =====================================
  // TEST 6: DUPLICATE WINDOW
  // =====================================

  test('Reject duplicate window', () {
    recorder.start();

    recorder.appendWindow(sequence: 100, samples: createWindow(1000));

    final accepted = recorder.appendWindow(
      sequence: 100,
      samples: createWindow(2000),
    );

    expect(accepted, isFalse);
    expect(recorder.duplicateWindows, 1);
    expect(recorder.recordedWindows, 1);
    expect(recorder.validSamples, 125);
  });

  // =====================================
  // TEST 7: OLD WINDOW
  // =====================================

  test('Reject old or out-of-order window', () {
    recorder.start();

    recorder.appendWindow(sequence: 105, samples: createWindow(1500));

    final accepted = recorder.appendWindow(
      sequence: 104,
      samples: createWindow(1400),
    );

    expect(accepted, isFalse);
    expect(recorder.oldWindows, 1);
    expect(recorder.recordedWindows, 1);
    expect(recorder.lastSequence, 105);
  });

  // =====================================
  // TEST 8: INVALID WINDOW SIZE
  // =====================================

  test('Reject invalid window size', () {
    recorder.start();

    expect(
      () => recorder.appendWindow(sequence: 100, samples: Float32List(124)),
      throwsArgumentError,
    );

    expect(recorder.recordedWindows, 0);
    expect(recorder.validSamples, 0);
  });

  // =====================================
  // TEST 9: INVALID AMPLITUDE
  // =====================================

  test('Reject non-finite PPG samples', () {
    recorder.start();

    final samples = createWindow(1500);

    samples[10] = double.nan;

    expect(
      () => recorder.appendWindow(sequence: 100, samples: samples),
      throwsArgumentError,
    );

    expect(recorder.recordedWindows, 0);
  });

  // =====================================
  // TEST 10: STOP RECORDING
  // =====================================

  test('Stop recording session', () {
    recorder.start();

    recorder.appendWindow(sequence: 100, samples: createWindow(1500));

    recorder.stop();

    expect(recorder.isRecording, isFalse);

    expect(recorder.state, PPGRecordingState.completed);

    expect(recorder.stoppedAt, isNotNull);
    expect(recorder.validSamples, 125);
  });

  // =====================================
  // TEST 11: APPEND AFTER STOP
  // =====================================

  test('Ignore windows after recording stops', () {
    recorder.start();

    recorder.appendWindow(sequence: 100, samples: createWindow(1500));

    recorder.stop();

    final accepted = recorder.appendWindow(
      sequence: 101,
      samples: createWindow(1600),
    );

    expect(accepted, isFalse);
    expect(recorder.recordedWindows, 1);
    expect(recorder.validSamples, 125);
  });

  // =====================================
  // TEST 12: RESET RECORDING
  // =====================================

  test('Reset completed recording session', () {
    recorder.start();

    recorder.appendWindow(sequence: 100, samples: createWindow(1500));

    recorder.stop();

    recorder.reset();

    expect(recorder.state, PPGRecordingState.idle);

    expect(recorder.recordedWindows, 0);
    expect(recorder.validSamples, 0);
    expect(recorder.totalTimelineSamples, 0);

    expect(recorder.firstSequence, isNull);
    expect(recorder.lastSequence, isNull);

    expect(recorder.startedAt, isNull);
    expect(recorder.stoppedAt, isNull);
  });

  // =====================================
  // TEST 13: SEQUENCE ROLLOVER
  // =====================================

  test('Handle uint32 sequence rollover', () {
    recorder.start();

    recorder.appendWindow(sequence: 0xFFFFFFFF, samples: createWindow(1500));

    recorder.appendWindow(sequence: 0, samples: createWindow(1600));

    expect(recorder.recordedWindows, 2);
    expect(recorder.validSamples, 250);
    expect(recorder.missingWindows, 0);
    expect(recorder.lastSequence, 0);
    expect(recorder.durationSeconds, 2.0);
  });

  // =====================================
  // TEST 14: INDEPENDENT STORAGE
  // =====================================

  test('Preserve independent copy of PPG data', () {
    recorder.start();

    final original = createWindow(1500);

    recorder.appendWindow(sequence: 100, samples: original);

    // Modify original decoder output
    original[0] = 9999;

    expect(recorder.windows.first.samples[0], 1500);

    // Modify returned copy
    final copiedSamples = recorder.windows.first.samples;

    copiedSamples[0] = 8888;

    expect(recorder.windows.first.samples[0], 1500);
  });

  // =====================================
  // TEST 15: DATA SOURCE METADATA
  // =====================================

  test('Preserve data source metadata', () {
    recorder.start(source: PPGDataSource.simulation);

    expect(recorder.source, PPGDataSource.simulation);

    recorder.stop();
    recorder.reset();

    recorder.start(source: PPGDataSource.realSensor);

    expect(recorder.source, PPGDataSource.realSensor);
  });
}
