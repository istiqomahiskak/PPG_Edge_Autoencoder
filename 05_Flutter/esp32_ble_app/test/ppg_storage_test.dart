import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:esp32_ble_app/services/ppg_recorder.dart';
import 'package:esp32_ble_app/services/ppg_storage.dart';

void main() {
  late Directory tempDirectory;
  late PPGStorage storage;
  late PPGRecorder recorder;

  // =====================================
  // TEST INITIALIZATION
  // =====================================

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('ppg_storage_test_');

    storage = PPGStorage(baseDirectory: tempDirectory);

    recorder = PPGRecorder();
  });

  tearDown(() async {
    if (await tempDirectory.exists()) {
      await tempDirectory.delete(recursive: true);
    }
  });

  // =====================================
  // HELPER: CREATE ARTIFICIAL PPG
  // =====================================

  Float32List createWindow(double baseValue) {
    return Float32List.fromList(
      List<double>.generate(125, (index) => baseValue + index),
    );
  }

  // =====================================
  // HELPER: CREATE COMPLETED RECORDING
  // =====================================

  void createRecording({int numberOfWindows = 3, int firstSequence = 100}) {
    recorder.start(source: PPGDataSource.simulation);

    for (int i = 0; i < numberOfWindows; i++) {
      recorder.appendWindow(
        sequence: firstSequence + i,
        samples: createWindow(1500.0 + i * 100),
      );
    }

    recorder.stop();
  }

  // =====================================
  // TEST 1: RECORDING DIRECTORY
  // =====================================

  test('Create recording directory', () async {
    final directory = await storage.getRecordingsDirectory();

    expect(await directory.exists(), isTrue);

    expect(directory.path.endsWith('ppg_recordings'), isTrue);
  });

  // =====================================
  // TEST 2: SAVE COMPLETED RECORDING
  // =====================================

  test('Save completed recording', () async {
    createRecording();

    final saved = await storage.saveRecording(recorder);

    expect(await Directory(saved.directoryPath).exists(), isTrue);

    expect(await File(saved.csvPath).exists(), isTrue);

    expect(await File(saved.metadataPath).exists(), isTrue);

    expect(saved.validSamples, 375);
    expect(saved.missingSamples, 0);
    expect(saved.durationSeconds, 3.0);
  });

  // =====================================
  // TEST 3: CSV HEADER
  // =====================================

  test('Validate CSV header', () async {
    createRecording();

    final saved = await storage.saveRecording(recorder);

    final lines = await File(saved.csvPath).readAsLines();

    expect(
      lines.first,
      'sample_index,'
      'sequence,'
      'window_sample_index,'
      'time_s,'
      'reconstructed_ppg,'
      'valid',
    );
  });

  // =====================================
  // TEST 4: CSV SAMPLE COUNT
  // =====================================

  test('Validate CSV sample count', () async {
    createRecording(numberOfWindows: 5);

    final saved = await storage.saveRecording(recorder);

    final lines = await File(saved.csvPath).readAsLines();

    // 625 samples + one header
    expect(lines.length, 626);

    expect(saved.validSamples, 625);
  });

  // =====================================
  // TEST 5: AMPLITUDE PRESERVATION
  // =====================================

  test('Preserve PPG amplitude values', () async {
    createRecording(numberOfWindows: 1);

    final saved = await storage.saveRecording(recorder);

    final lines = await File(saved.csvPath).readAsLines();

    final original = recorder.windows.first.samples;

    for (int i = 0; i < original.length; i++) {
      final columns = lines[i + 1].split(',');

      final storedAmplitude = double.parse(columns[4]);

      expect(storedAmplitude, original[i]);
    }
  });

  // =====================================
  // TEST 6: SAMPLE TIMESTAMPS
  // =====================================

  test('Validate sample timestamps', () async {
    createRecording(numberOfWindows: 2);

    final saved = await storage.saveRecording(recorder);

    final lines = await File(saved.csvPath).readAsLines();

    for (int i = 0; i < 250; i++) {
      final columns = lines[i + 1].split(',');

      final sampleIndex = int.parse(columns[0]);

      final timestamp = double.parse(columns[3]);

      expect(sampleIndex, i);

      expect(timestamp, closeTo(i / 125, 0.000001));
    }

    // Verify boundary between windows
    final secondWindow = lines[126].split(',');

    expect(secondWindow[1], '101');
    expect(secondWindow[2], '0');
    expect(secondWindow[3], '1.000000');
  });

  // =====================================
  // TEST 7: JSON METADATA
  // =====================================

  test('Validate recording metadata', () async {
    createRecording(numberOfWindows: 3);

    final saved = await storage.saveRecording(recorder);

    final jsonText = await File(saved.metadataPath).readAsString();

    final metadata = jsonDecode(jsonText) as Map<String, dynamic>;

    expect(metadata['schema_version'], 1);

    expect(metadata['session_id'], saved.sessionId);

    expect(metadata['data_source'], 'simulation');

    expect(metadata['sample_rate_hz'], 125);
    expect(metadata['samples_per_window'], 125);

    expect(metadata['first_sequence'], 100);
    expect(metadata['last_sequence'], 102);

    expect(metadata['recorded_windows'], 3);
    expect(metadata['valid_samples'], 375);
    expect(metadata['missing_samples'], 0);
    expect(metadata['missing_windows'], 0);

    expect(metadata['total_timeline_samples'], 375);

    expect(metadata['duration_seconds'], 3.0);
    expect(metadata['csv_missing_policy'], 'sparse');
    expect(metadata['csv_file'], 'ppg.csv');

    expect(DateTime.parse(metadata['started_at_utc'] as String).isUtc, isTrue);

    expect(DateTime.parse(metadata['stopped_at_utc'] as String).isUtc, isTrue);
  });

  // =====================================
  // TEST 8: MISSING WINDOW STORAGE
  // =====================================

  test('Preserve missing window timeline', () async {
    recorder.start();

    recorder.appendWindow(sequence: 100, samples: createWindow(1500));

    recorder.appendWindow(sequence: 101, samples: createWindow(1600));

    // Sequence 102 is missing

    recorder.appendWindow(sequence: 103, samples: createWindow(1800));

    recorder.appendWindow(sequence: 104, samples: createWindow(1900));

    recorder.stop();

    final saved = await storage.saveRecording(recorder);

    final lines = await File(saved.csvPath).readAsLines();

    // 500 valid samples + one header
    expect(lines.length, 501);

    expect(saved.validSamples, 500);
    expect(saved.missingSamples, 125);
    expect(saved.durationSeconds, 5.0);

    // Last sample before missing window
    final beforeGap = lines[250].split(',');

    expect(beforeGap[0], '249');
    expect(beforeGap[1], '101');
    expect(beforeGap[3], '1.992000');

    // First sample after missing window
    final afterGap = lines[251].split(',');

    expect(afterGap[0], '375');
    expect(afterGap[1], '103');
    expect(afterGap[3], '3.000000');

    final metadata = jsonDecode(
      await File(saved.metadataPath).readAsString(),
    ) as Map<String, dynamic>;

    expect(metadata['missing_windows'], 1);
    expect(metadata['missing_samples'], 125);
    expect(metadata['valid_samples'], 500);

    expect(metadata['total_timeline_samples'], 625);

    expect(metadata['duration_seconds'], 5.0);
  });

  // =====================================
  // TEST 9: ACTIVE RECORDING
  // =====================================

  test('Reject saving active recording', () async {
    recorder.start();

    recorder.appendWindow(sequence: 100, samples: createWindow(1500));

    await expectLater(storage.saveRecording(recorder), throwsStateError);
  });

  // =====================================
  // TEST 10: EMPTY RECORDING
  // =====================================

  test('Reject empty recording', () async {
    recorder.start();
    recorder.stop();

    await expectLater(storage.saveRecording(recorder), throwsStateError);
  });

  // =====================================
  // TEST 11: UNIQUE RECORDING SESSIONS
  // =====================================

  test('Create unique recording sessions', () async {
    createRecording();

    final first = await storage.saveRecording(recorder);

    recorder.reset();

    createRecording(numberOfWindows: 2, firstSequence: 200);

    final second = await storage.saveRecording(recorder);

    expect(first.sessionId, isNot(second.sessionId));

    expect(first.directoryPath, isNot(second.directoryPath));

    expect(await File(first.csvPath).exists(), isTrue);

    expect(await File(second.csvPath).exists(), isTrue);

    final root = await storage.getRecordingsDirectory();

    final entries = await root.list().toList();

    expect(entries.length, 2);
  });

  // =====================================
  // TEST 12: PERSISTENT FILE ACCESS
  // =====================================

  test('Access recording from new storage instance', () async {
    createRecording(numberOfWindows: 3);

    final saved = await storage.saveRecording(recorder);

    // Clear in-memory recording
    recorder.reset();

    expect(recorder.validSamples, 0);

    // Simulate a new storage service instance
    final newStorage = PPGStorage(baseDirectory: tempDirectory);

    final root = await newStorage.getRecordingsDirectory();

    final csvFile = File(
      '${root.path}/'
      '${saved.sessionId}/'
      'ppg.csv',
    );

    expect(await csvFile.exists(), isTrue);

    final lines = await csvFile.readAsLines();

    expect(lines.length, 376);

    final firstSample = lines[1].split(',');

    expect(double.parse(firstSample[4]), 1500.0);
  });
}
