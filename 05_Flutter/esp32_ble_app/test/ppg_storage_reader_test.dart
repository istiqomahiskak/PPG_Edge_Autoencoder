import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:esp32_ble_app/services/ppg_recorder.dart';
import 'package:esp32_ble_app/services/ppg_storage.dart';
import 'package:esp32_ble_app/services/ppg_storage_reader.dart';

void main() {
  late Directory tempDirectory;
  late PPGRecorder recorder;
  late PPGStorage storage;
  late PPGStorageReader reader;

  // =====================================
  // TEST INITIALIZATION
  // =====================================

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('ppg_reader_test_');

    recorder = PPGRecorder();

    storage = PPGStorage(baseDirectory: tempDirectory);

    reader = PPGStorageReader();
  });

  tearDown(() async {
    if (await tempDirectory.exists()) {
      await tempDirectory.delete(recursive: true);
    }
  });

  // =====================================
  // HELPER: CREATE PPG TEST SIGNAL
  // =====================================

  Float32List createWindow(int windowIndex) {
    return Float32List.fromList(
      List<double>.generate(125, (i) {
        final sampleIndex = windowIndex * 125 + i;

        return 2000.0 +
            500.0 * math.sin(2.0 * math.pi * 1.2 * sampleIndex / 125.0);
      }),
    );
  }

  // =====================================
  // HELPER: SAVE RECORDING
  // =====================================

  Future<PPGSavedRecording> createRecording({
    List<int> sequences = const [100, 101, 102],
  }) async {
    recorder.start(source: PPGDataSource.simulation);

    for (int i = 0; i < sequences.length; i++) {
      recorder.appendWindow(sequence: sequences[i], samples: createWindow(i));
    }

    recorder.stop();

    return await storage.saveRecording(recorder);
  }

  // =====================================
  // HELPER: LOAD RECORDING
  // =====================================

  Future<PPGLoadedRecording> load(PPGSavedRecording saved) {
    return reader.loadRecording(directoryPath: saved.directoryPath);
  }

  // =====================================
  // HELPER: MODIFY CSV COLUMN
  // =====================================

  Future<void> modifyCSV({
    required PPGSavedRecording saved,
    required int row,
    required int column,
    required String value,
  }) async {
    final file = File(saved.csvPath);

    final lines = await file.readAsLines();

    final columns = lines[row].split(',');

    columns[column] = value;

    lines[row] = columns.join(',');

    await file.writeAsString('${lines.join('\n')}\n', flush: true);
  }

  // =====================================
  // HELPER: MODIFY METADATA
  // =====================================

  Future<void> modifyMetadata({
    required PPGSavedRecording saved,
    required String key,
    required dynamic value,
  }) async {
    final file = File(saved.metadataPath);

    final metadata =
        jsonDecode(await file.readAsString()) as Map<String, dynamic>;

    metadata[key] = value;

    await file.writeAsString(jsonEncode(metadata), flush: true);
  }

  // =====================================
  // TEST 1: LOAD VALID RECORDING
  // =====================================

  test('Load valid recording', () async {
    final saved = await createRecording();

    final loaded = await load(saved);

    expect(loaded.sessionId, saved.sessionId);

    expect(loaded.validSamples, 375);
    expect(loaded.recordedWindows, 3);
    expect(loaded.durationSeconds, 3.0);
    expect(loaded.missingSamples, 0);
    expect(loaded.completenessPercent, 100.0);
  });

  // =====================================
  // TEST 2: EXACT AMPLITUDE PRESERVATION
  // =====================================

  test('Preserve exact Float32 amplitudes', () async {
    final saved = await createRecording();

    final loaded = await load(saved);

    final original = <double>[
      for (final window in recorder.windows) ...window.samples,
    ];

    final restored = loaded.samples;

    expect(restored.length, original.length);

    for (int i = 0; i < original.length; i++) {
      expect(restored[i], original[i], reason: 'Amplitude mismatch at $i');
    }
  });

  // =====================================
  // TEST 3: SAMPLE INDEX PRESERVATION
  // =====================================

  test('Preserve sample indices', () async {
    final saved = await createRecording();

    final loaded = await load(saved);

    final indices = loaded.sampleIndices;

    expect(indices.length, 375);

    for (int i = 0; i < indices.length; i++) {
      expect(indices[i], i);
    }
  });

  // =====================================
  // TEST 4: TIMESTAMP VALIDATION
  // =====================================

  test('Validate relative timestamps', () async {
    final saved = await createRecording();

    final loaded = await load(saved);

    expect(loaded.firstTimestamp, 0.0);

    expect(loaded.lastTimestamp, closeTo(374 / 125, 0.000001));

    expect(loaded.lastTimestamp, closeTo(2.992, 0.000001));

    expect(loaded.durationSeconds, 3.0);
  });

  // =====================================
  // TEST 5: METADATA VALIDATION
  // =====================================

  test('Preserve recording metadata', () async {
    final saved = await createRecording();

    final loaded = await load(saved);

    expect(loaded.sampleRate, 125);
    expect(loaded.firstSequence, 100);
    expect(loaded.lastSequence, 102);
    expect(loaded.dataSource, 'simulation');

    expect(loaded.totalTimelineSamples, 375);

    expect(loaded.startedAt, recorder.startedAt);

    expect(loaded.stoppedAt, recorder.stoppedAt);

    expect(loaded.startedAt.isUtc, isTrue);
    expect(loaded.stoppedAt.isUtc, isTrue);
  });

  // =====================================
  // TEST 6: AMPLITUDE RANGE
  // =====================================

  test('Calculate amplitude range correctly', () async {
    final saved = await createRecording();

    final loaded = await load(saved);

    final original = <double>[
      for (final window in recorder.windows) ...window.samples,
    ];

    final expectedMin = original.reduce((a, b) => a < b ? a : b);

    final expectedMax = original.reduce((a, b) => a > b ? a : b);

    expect(loaded.minAmplitude, expectedMin);

    expect(loaded.maxAmplitude, expectedMax);
  });

  // =====================================
  // TEST 7: MISSING WINDOW PRESERVATION
  // =====================================

  test('Preserve missing window alignment', () async {
    final saved = await createRecording(sequences: [100, 101, 103, 104]);

    final loaded = await load(saved);

    expect(loaded.validSamples, 500);
    expect(loaded.missingSamples, 125);
    expect(loaded.recordedWindows, 4);
    expect(loaded.totalTimelineSamples, 625);
    expect(loaded.durationSeconds, 5.0);
    expect(loaded.completenessPercent, 80.0);

    final indices = loaded.sampleIndices;

    // Last valid sample before gap
    expect(indices[249], 249);

    // First valid sample after gap
    expect(indices[250], 375);

    // Last sample in recording
    expect(indices.last, 624);

    expect(loaded.lastTimestamp, closeTo(4.992, 0.000001));
  });

  // =====================================
  // TEST 8: SEQUENCE ROLLOVER
  // =====================================

  test('Handle uint32 sequence rollover', () async {
    final saved = await createRecording(
      sequences: [0xFFFFFFFE, 0xFFFFFFFF, 0, 1],
    );

    final loaded = await load(saved);

    expect(loaded.firstSequence, 0xFFFFFFFE);

    expect(loaded.lastSequence, 1);
    expect(loaded.recordedWindows, 4);
    expect(loaded.validSamples, 500);
    expect(loaded.missingSamples, 0);
    expect(loaded.durationSeconds, 4.0);
  });

  // =====================================
  // TEST 9: INDEPENDENT LOADED DATA
  // =====================================

  test('Protect loaded samples from modification', () async {
    final saved = await createRecording();

    final loaded = await load(saved);

    final originalValue = loaded.samples.first;

    final copiedSamples = loaded.samples;
    final copiedIndices = loaded.sampleIndices;

    copiedSamples[0] = 9999;
    copiedIndices[0] = 9999;

    expect(loaded.samples.first, originalValue);

    expect(loaded.sampleIndices.first, 0);

    expect(() {
      loaded.metadata['sample_rate_hz'] = 500;
    }, throwsUnsupportedError);
  });

  // =====================================
  // TEST 10: MISSING CSV FILE
  // =====================================

  test('Reject missing CSV file', () async {
    final saved = await createRecording();

    await File(saved.csvPath).delete();

    await expectLater(load(saved), throwsFormatException);
  });

  // =====================================
  // TEST 11: MISSING JSON FILE
  // =====================================

  test('Reject missing metadata file', () async {
    final saved = await createRecording();

    await File(saved.metadataPath).delete();

    await expectLater(load(saved), throwsFormatException);
  });

  // =====================================
  // TEST 12: INVALID CSV HEADER
  // =====================================

  test('Reject invalid CSV header', () async {
    final saved = await createRecording();

    final file = File(saved.csvPath);
    final lines = await file.readAsLines();

    lines[0] = 'invalid_header';

    await file.writeAsString('${lines.join('\n')}\n');

    await expectLater(load(saved), throwsFormatException);
  });

  // =====================================
  // TEST 13: INCORRECT SAMPLE COUNT
  // =====================================

  test('Reject truncated recording', () async {
    final saved = await createRecording();

    final file = File(saved.csvPath);
    final lines = await file.readAsLines();

    // Remove one valid sample
    lines.removeLast();

    await file.writeAsString('${lines.join('\n')}\n');

    await expectLater(load(saved), throwsFormatException);
  });

  // =====================================
  // TEST 14: INVALID AMPLITUDE
  // =====================================

  test('Reject non-finite amplitude', () async {
    final saved = await createRecording();

    await modifyCSV(saved: saved, row: 10, column: 4, value: 'NaN');

    await expectLater(load(saved), throwsFormatException);
  });

  // =====================================
  // TEST 15: INCORRECT TIMESTAMP
  // =====================================

  test('Reject incorrect timestamp', () async {
    final saved = await createRecording();

    await modifyCSV(saved: saved, row: 10, column: 3, value: '99.000000');

    await expectLater(load(saved), throwsFormatException);
  });

  // =====================================
  // TEST 16: INCORRECT SAMPLE INDEX
  // =====================================

  test('Reject incorrect sample index', () async {
    final saved = await createRecording();

    await modifyCSV(saved: saved, row: 10, column: 0, value: '0');

    await expectLater(load(saved), throwsFormatException);
  });

  // =====================================
  // TEST 17: INCORRECT SEQUENCE
  // =====================================

  test('Reject incorrect intra-window sequence', () async {
    final saved = await createRecording();

    await modifyCSV(saved: saved, row: 10, column: 1, value: '999');

    await expectLater(load(saved), throwsFormatException);
  });

  // =====================================
  // TEST 18: INVALID METADATA
  // =====================================

  test('Reject inconsistent metadata', () async {
    final saved = await createRecording();

    await modifyMetadata(saved: saved, key: 'valid_samples', value: 999);

    await expectLater(load(saved), throwsFormatException);
  });

  // =====================================
  // TEST 19: UNSUPPORTED SCHEMA VERSION
  // =====================================

  test('Reject unsupported schema version', () async {
    final saved = await createRecording();

    await modifyMetadata(saved: saved, key: 'schema_version', value: 999);

    await expectLater(load(saved), throwsFormatException);
  });

  // =====================================
  // TEST 20: PERSISTENT READ-BACK
  // =====================================

  test('Reload recording after recorder reset', () async {
    final saved = await createRecording();

    final original = <double>[
      for (final window in recorder.windows) ...window.samples,
    ];

    // Clear original recording from RAM
    recorder.reset();

    expect(recorder.validSamples, 0);

    // Create independent reader instance
    final newReader = PPGStorageReader();

    final loaded = await newReader.loadRecording(
      directoryPath: saved.directoryPath,
    );

    expect(loaded.validSamples, 375);

    expect(loaded.samples, orderedEquals(original));
  });
}
