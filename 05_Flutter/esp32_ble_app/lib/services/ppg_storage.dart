import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'ppg_recorder.dart';

// =====================================
// SAVED RECORDING INFORMATION
// =====================================

class PPGSavedRecording {
  const PPGSavedRecording({
    required this.sessionId,
    required this.directoryPath,
    required this.csvPath,
    required this.metadataPath,
    required this.validSamples,
    required this.missingSamples,
    required this.durationSeconds,
  });

  final String sessionId;

  final String directoryPath;

  final String csvPath;

  final String metadataPath;

  final int validSamples;

  final int missingSamples;

  final double durationSeconds;
}

// =====================================
// LOCAL STORAGE SERVICE
// =====================================

class PPGStorage {
  PPGStorage({Directory? baseDirectory}) : _baseDirectory = baseDirectory;

  // Optional directory for unit testing
  final Directory? _baseDirectory;

  static const String folderName = 'ppg_recordings';

  static const String csvFileName = 'ppg.csv';

  static const String metadataFileName = 'metadata.json';

  // =====================================
  // GET RECORDINGS DIRECTORY
  // =====================================

  Future<Directory> getRecordingsDirectory() async {
    final base = _baseDirectory ?? await getApplicationDocumentsDirectory();

    final directory = Directory('${base.path}/$folderName');

    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }

    return directory;
  }

  // =====================================
  // SAVE COMPLETED RECORDING
  // =====================================

  Future<PPGSavedRecording> saveRecording(PPGRecorder recorder) async {
    // Only completed sessions can be saved
    if (recorder.state != PPGRecordingState.completed) {
      throw StateError('Stop recording before saving');
    }

    if (recorder.recordedWindows == 0) {
      throw StateError('Cannot save an empty recording');
    }

    // Capture independent session metadata
    final windows = recorder.windows;

    final startedAt = recorder.startedAt!;
    final stoppedAt = recorder.stoppedAt!;

    final source = recorder.source;
    final validSamples = recorder.validSamples;
    final missingSamples = recorder.missingSamples;
    final durationSeconds = recorder.durationSeconds;

    final root = await getRecordingsDirectory();

    // Unique temporary session folder
    final temporary = await root.createTemp(
      '.session_${startedAt.microsecondsSinceEpoch}_',
    );

    final temporaryName = temporary.uri.pathSegments
        .where((value) => value.isNotEmpty)
        .last;

    final sessionId = temporaryName.substring(1);

    final finalPath = '${root.path}/$sessionId';

    final csvFile = File('${temporary.path}/$csvFileName');

    final metadataFile = File('${temporary.path}/$metadataFileName');

    // =====================================
    // PREPARE METADATA
    // =====================================

    final metadata = <String, dynamic>{
      'schema_version': 1,
      'session_id': sessionId,
      'data_source': source.name,
      'sample_rate_hz': PPGRecorder.sampleRate,
      'samples_per_window': PPGRecorder.samplesPerWindow,
      'started_at_utc': startedAt.toIso8601String(),
      'stopped_at_utc': stoppedAt.toIso8601String(),
      'first_sequence': windows.first.sequence,
      'last_sequence': windows.last.sequence,
      'recorded_windows': windows.length,
      'valid_samples': validSamples,
      'missing_samples': missingSamples,
      'missing_windows': missingSamples ~/ PPGRecorder.samplesPerWindow,
      'total_timeline_samples': validSamples + missingSamples,
      'duration_seconds': durationSeconds,
      'csv_missing_policy': 'sparse',
      'csv_file': csvFileName,
    };

    try {
      // Save reconstructed PPG
      await _writeCSV(csvFile, windows);

      // Save recording metadata
      await metadataFile.writeAsString(
        const JsonEncoder.withIndent('  ').convert(metadata),
        flush: true,
      );

      // Publish only after both files are saved
      final savedDirectory = await temporary.rename(finalPath);

      return PPGSavedRecording(
        sessionId: sessionId,
        directoryPath: savedDirectory.path,
        csvPath: '${savedDirectory.path}/$csvFileName',
        metadataPath: '${savedDirectory.path}/$metadataFileName',
        validSamples: validSamples,
        missingSamples: missingSamples,
        durationSeconds: durationSeconds,
      );
    } catch (_) {
      // Remove incomplete recording
      if (await temporary.exists()) {
        await temporary.delete(recursive: true);
      }

      rethrow;
    }
  }

  // =====================================
  // WRITE CSV FILE
  // =====================================

  Future<void> _writeCSV(File file, List<PPGRecordedWindow> windows) async {
    final sink = file.openWrite();

    try {
      // CSV header
      sink.writeln(
        'sample_index,'
        'sequence,'
        'window_sample_index,'
        'time_s,'
        'reconstructed_ppg,'
        'valid',
      );

      // Write one reconstructed window at a time
      for (final window in windows) {
        final samples = window.samples;

        final chunk = StringBuffer();

        for (int i = 0; i < samples.length; i++) {
          final sampleIndex = window.startSampleIndex + i;

          final timeSeconds = sampleIndex / PPGRecorder.sampleRate;

          chunk.writeln(
            '$sampleIndex,'
            '${window.sequence},'
            '$i,'
            '${timeSeconds.toStringAsFixed(6)},'
            '${samples[i]},'
            '1',
          );
        }

        sink.write(chunk.toString());

        // Limit pending file-write buffering
        await sink.flush();
      }
    } finally {
      await sink.close();
    }
  }
}
