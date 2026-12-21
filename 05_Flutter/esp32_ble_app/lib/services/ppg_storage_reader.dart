import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'ppg_recorder.dart';

// =====================================
// LOADED RECORDING DATA
// =====================================

class PPGLoadedRecording {
  PPGLoadedRecording({
    required Map<String, dynamic> metadata,
    required Float32List samples,
    required Int64List sampleIndices,
  }) : metadata = Map.unmodifiable(metadata),
       _samples = samples,
       _sampleIndices = sampleIndices;

  final Map<String, dynamic> metadata;

  final Float32List _samples;

  final Int64List _sampleIndices;

  // =====================================
  // SESSION INFORMATION
  // =====================================

  String get sessionId => metadata['session_id'] as String;

  String get dataSource => metadata['data_source'] as String;

  int get sampleRate => metadata['sample_rate_hz'] as int;

  int get recordedWindows => metadata['recorded_windows'] as int;

  int get missingSamples => metadata['missing_samples'] as int;

  int get totalTimelineSamples => metadata['total_timeline_samples'] as int;

  int get firstSequence => metadata['first_sequence'] as int;

  int get lastSequence => metadata['last_sequence'] as int;

  double get durationSeconds =>
      (metadata['duration_seconds'] as num).toDouble();

  DateTime get startedAt =>
      DateTime.parse(metadata['started_at_utc'] as String);

  DateTime get stoppedAt =>
      DateTime.parse(metadata['stopped_at_utc'] as String);

  // =====================================
  // SAMPLE INFORMATION
  // =====================================

  int get validSamples => _samples.length;

  Float32List get samples => Float32List.fromList(_samples);

  Int64List get sampleIndices => Int64List.fromList(_sampleIndices);

  double get firstTimestamp => _sampleIndices.first / sampleRate;

  double get lastTimestamp => _sampleIndices.last / sampleRate;

  double get completenessPercent => validSamples / totalTimelineSamples * 100;

  // =====================================
  // SIGNAL AMPLITUDE
  // =====================================

  double get minAmplitude {
    return _samples.reduce((a, b) => a < b ? a : b);
  }

  double get maxAmplitude {
    return _samples.reduce((a, b) => a > b ? a : b);
  }
}

// =====================================
// PPG STORAGE READER
// =====================================

class PPGStorageReader {
  static const String expectedHeader =
      'sample_index,'
      'sequence,'
      'window_sample_index,'
      'time_s,'
      'reconstructed_ppg,'
      'valid';

  static const int sequenceMask = 0xFFFFFFFF;

  // =====================================
  // LOAD RECORDING SESSION
  // =====================================

  Future<PPGLoadedRecording> loadRecording({
    required String directoryPath,
  }) async {
    final metadataFile = File('$directoryPath/metadata.json');

    final csvFile = File('$directoryPath/ppg.csv');

    // Verify file existence
    if (!await metadataFile.exists()) {
      throw const FormatException('metadata.json not found');
    }

    if (!await csvFile.exists()) {
      throw const FormatException('ppg.csv not found');
    }

    // =====================================
    // READ METADATA
    // =====================================

    final decoded = jsonDecode(await metadataFile.readAsString());

    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Invalid metadata structure');
    }

    final metadata = decoded;

    _validateMetadata(metadata);

    final sampleRate = metadata['sample_rate_hz'] as int;

    final samplesPerWindow = metadata['samples_per_window'] as int;

    final expectedSamples = metadata['valid_samples'] as int;

    final expectedTimeline = metadata['total_timeline_samples'] as int;

    final expectedFirstSequence = metadata['first_sequence'] as int;

    final expectedLastSequence = metadata['last_sequence'] as int;

    // =====================================
    // ALLOCATE VALID SAMPLE STORAGE
    // =====================================

    final samples = Float32List(expectedSamples);

    final sampleIndices = Int64List(expectedSamples);

    int rowCount = 0;

    int? previousSampleIndex;
    int? previousSequence;

    bool headerFound = false;

    // =====================================
    // READ CSV IN STREAMING MODE
    // =====================================

    final lines = csvFile
        .openRead()
        .transform(utf8.decoder)
        .transform(const LineSplitter());

    await for (final line in lines) {
      // Validate CSV header
      if (!headerFound) {
        if (line != expectedHeader) {
          throw const FormatException('Invalid CSV header');
        }

        headerFound = true;
        continue;
      }

      if (rowCount >= expectedSamples) {
        throw const FormatException('CSV contains more samples than metadata');
      }

      final columns = line.split(',');

      if (columns.length != 6) {
        throw FormatException('Invalid CSV row: ${rowCount + 1}');
      }

      // =====================================
      // PARSE SAMPLE
      // =====================================

      final sampleIndex = int.parse(columns[0]);

      final sequence = int.parse(columns[1]);

      final windowSampleIndex = int.parse(columns[2]);

      final timestamp = double.parse(columns[3]);

      final amplitude = double.parse(columns[4]);

      final valid = int.parse(columns[5]);

      // =====================================
      // VALIDATE SAMPLE DATA
      // =====================================

      if (valid != 1 || !amplitude.isFinite || !timestamp.isFinite) {
        throw FormatException('Invalid sample at row ${rowCount + 1}');
      }

      if (sampleIndex < 0 || sampleIndex >= expectedTimeline) {
        throw const FormatException('Sample index outside timeline');
      }

      if (sequence < 0 || sequence > sequenceMask) {
        throw const FormatException('Invalid sequence number');
      }

      if (windowSampleIndex < 0 || windowSampleIndex >= samplesPerWindow) {
        throw const FormatException('Invalid window sample index');
      }

      // =====================================
      // VALIDATE FIRST SAMPLE
      // =====================================

      if (rowCount == 0) {
        if (sampleIndex != 0 ||
            windowSampleIndex != 0 ||
            sequence != expectedFirstSequence) {
          throw const FormatException('Invalid first sample');
        }
      }

      // =====================================
      // VALIDATE SEQUENCE AND TIMELINE
      // =====================================

      if (previousSampleIndex != null && previousSequence != null) {
        if (sampleIndex <= previousSampleIndex) {
          throw const FormatException('Sample indices are not increasing');
        }

        final delta = (sequence - previousSequence) & sequenceMask;

        if (windowSampleIndex == 0) {
          // A new window must follow a complete
          // previous window.
          if (rowCount % samplesPerWindow != 0) {
            throw const FormatException('Incomplete previous window');
          }

          if (delta == 0 || delta >= 0x80000000) {
            throw const FormatException('Invalid sequence transition');
          }

          final expectedIndex =
              previousSampleIndex + 1 + (delta - 1) * samplesPerWindow;

          if (sampleIndex != expectedIndex) {
            throw const FormatException('Invalid missing window alignment');
          }
        } else {
          // Samples inside a window must be
          // contiguous and share one sequence.
          if (delta != 0 || sampleIndex != previousSampleIndex + 1) {
            throw const FormatException('Invalid intra-window alignment');
          }
        }
      }

      if (windowSampleIndex != rowCount % samplesPerWindow) {
        throw const FormatException('Incorrect window sample ordering');
      }

      // =====================================
      // VALIDATE RELATIVE TIMESTAMP
      // =====================================

      final expectedTimestamp = sampleIndex / sampleRate;

      if ((timestamp - expectedTimestamp).abs() > 0.000001) {
        throw FormatException('Timestamp mismatch at sample $sampleIndex');
      }

      // =====================================
      // STORE VALIDATED SAMPLE
      // =====================================

      samples[rowCount] = amplitude;

      // Verify that the CSV value can be
      // represented without changing Float32 data.
      if (!samples[rowCount].isFinite || samples[rowCount] != amplitude) {
        throw FormatException(
          'Invalid Float32 amplitude at sample '
          '$sampleIndex',
        );
      }

      sampleIndices[rowCount] = sampleIndex;

      previousSampleIndex = sampleIndex;
      previousSequence = sequence;

      rowCount++;
    }

    // =====================================
    // FINAL CONSISTENCY VALIDATION
    // =====================================

    if (!headerFound) {
      throw const FormatException('CSV header not found');
    }

    if (rowCount != expectedSamples) {
      throw FormatException(
        'Sample count mismatch: '
        '$rowCount != $expectedSamples',
      );
    }

    if (previousSampleIndex != expectedTimeline - 1) {
      throw const FormatException('Final timeline index mismatch');
    }

    if (previousSequence != expectedLastSequence) {
      throw const FormatException('Final sequence mismatch');
    }

    return PPGLoadedRecording(
      metadata: metadata,
      samples: samples,
      sampleIndices: sampleIndices,
    );
  }

  // =====================================
  // VALIDATE METADATA
  // =====================================

  void _validateMetadata(Map<String, dynamic> metadata) {
    if (metadata['schema_version'] != 1) {
      throw const FormatException('Unsupported metadata schema');
    }

    final requiredIntegers = [
      'sample_rate_hz',
      'samples_per_window',
      'first_sequence',
      'last_sequence',
      'recorded_windows',
      'valid_samples',
      'missing_windows',
      'missing_samples',
      'total_timeline_samples',
    ];

    for (final key in requiredIntegers) {
      if (metadata[key] is! int) {
        throw FormatException('Missing or invalid metadata: $key');
      }
    }

    final requiredStrings = [
      'session_id',
      'data_source',
      'started_at_utc',
      'stopped_at_utc',
    ];

    for (final key in requiredStrings) {
      final value = metadata[key];

      if (value is! String || value.isEmpty) {
        throw FormatException('Missing or invalid metadata: $key');
      }
    }

    if (!PPGDataSource.values.any(
      (source) => source.name == metadata['data_source'],
    )) {
      throw const FormatException('Invalid data source');
    }

    if (metadata['csv_missing_policy'] != 'sparse' ||
        metadata['csv_file'] != 'ppg.csv') {
      throw const FormatException('Unsupported CSV storage format');
    }

    final startedAt = DateTime.parse(metadata['started_at_utc'] as String);

    final stoppedAt = DateTime.parse(metadata['stopped_at_utc'] as String);

    if (!startedAt.isUtc || !stoppedAt.isUtc || stoppedAt.isBefore(startedAt)) {
      throw const FormatException('Invalid recording timestamps');
    }

    final sampleRate = metadata['sample_rate_hz'] as int;

    final samplesPerWindow = metadata['samples_per_window'] as int;

    final firstSequence = metadata['first_sequence'] as int;

    final lastSequence = metadata['last_sequence'] as int;

    final recordedWindows = metadata['recorded_windows'] as int;

    final validSamples = metadata['valid_samples'] as int;

    final missingWindows = metadata['missing_windows'] as int;

    final missingSamples = metadata['missing_samples'] as int;

    final totalTimeline = metadata['total_timeline_samples'] as int;

    final duration = metadata['duration_seconds'];

    if (sampleRate != PPGRecorder.sampleRate ||
        samplesPerWindow != PPGRecorder.samplesPerWindow) {
      throw const FormatException('Unsupported sampling configuration');
    }

    if (firstSequence < 0 ||
        firstSequence > sequenceMask ||
        lastSequence < 0 ||
        lastSequence > sequenceMask) {
      throw const FormatException('Invalid metadata sequence');
    }

    if (recordedWindows <= 0 ||
        recordedWindows > PPGRecorder.maxWindows ||
        validSamples <= 0 ||
        missingWindows < 0 ||
        missingSamples < 0 ||
        totalTimeline <= 0) {
      throw const FormatException('Invalid recording sample counts');
    }

    if (validSamples != recordedWindows * samplesPerWindow) {
      throw const FormatException('Invalid valid sample count');
    }

    if (missingSamples != missingWindows * samplesPerWindow) {
      throw const FormatException('Invalid missing sample count');
    }

    if (totalTimeline != validSamples + missingSamples) {
      throw const FormatException('Invalid total timeline');
    }

    if (duration is! num ||
        !duration.isFinite ||
        (duration.toDouble() - totalTimeline / sampleRate).abs() > 0.000001) {
      throw const FormatException('Invalid recording duration');
    }
  }
}
