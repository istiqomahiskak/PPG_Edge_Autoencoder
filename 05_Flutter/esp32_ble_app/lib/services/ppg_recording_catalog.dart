import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'ppg_storage.dart';

// =====================================
// RECORDING SUMMARY MODEL
// =====================================

class PPGRecordingSummary {
  const PPGRecordingSummary({
    required this.sessionId,
    required this.directoryPath,
    required this.startedAt,
    required this.stoppedAt,
    required this.dataSource,
    required this.sampleRate,
    required this.recordedWindows,
    required this.validSamples,
    required this.missingSamples,
    required this.durationSeconds,
  });

  final String sessionId;
  final String directoryPath;

  final DateTime startedAt;
  final DateTime stoppedAt;

  final String dataSource;

  final int sampleRate;
  final int recordedWindows;
  final int validSamples;
  final int missingSamples;

  final double durationSeconds;

  String get csvPath => '$directoryPath/${PPGStorage.csvFileName}';

  String get metadataPath => '$directoryPath/${PPGStorage.metadataFileName}';

  int get totalSamples => validSamples + missingSamples;

  double get completenessPercent =>
      totalSamples == 0 ? 0.0 : validSamples / totalSamples * 100.0;
}

// =====================================
// PERSISTENT RECORDING CATALOG
// =====================================

class PPGRecordingCatalog {
  final PPGStorage _storage = PPGStorage();

  Future<void> deleteRecording(PPGRecordingSummary recording) async {
    final root = await _storage.getRecordingsDirectory();

    final sessionId = recording.sessionId;

    // Validate the session identifier.
    if (!RegExp(r'^session_[a-zA-Z0-9_]+$').hasMatch(sessionId)) {
      throw ArgumentError('Invalid recording session ID');
    }

    final expectedPath = '${root.path}/$sessionId';

    // Prevent deletion outside the recording folder.
    if (recording.directoryPath != expectedPath) {
      throw StateError('Invalid recording directory');
    }

    final directory = Directory(expectedPath);

    final entityType = await FileSystemEntity.type(
      expectedPath,
      followLinks: false,
    );

    if (entityType != FileSystemEntityType.directory) {
      throw StateError('Recording directory not found or invalid');
    }

    debugPrint('[RECORDING DELETE] Session: $sessionId');

    await directory.delete(recursive: true);

    debugPrint('[RECORDING DELETED] Session: $sessionId');
  }

  Future<List<PPGRecordingSummary>> listRecordings() async {
    final root = await _storage.getRecordingsDirectory();

    final recordings = <PPGRecordingSummary>[];

    debugPrint(
      '[RECORDING CATALOG] '
      'Scanning: ${root.path}',
    );

    await for (final entity in root.list(followLinks: false)) {
      if (entity is! Directory) {
        continue;
      }

      final folderName = entity.uri.pathSegments
          .where((value) => value.isNotEmpty)
          .last;

      // Ignore temporary or incomplete folders.
      if (!folderName.startsWith('session_')) {
        continue;
      }

      final metadataFile = File(
        '${entity.path}/${PPGStorage.metadataFileName}',
      );

      final csvFile = File('${entity.path}/${PPGStorage.csvFileName}');

      try {
        if (!await metadataFile.exists() || !await csvFile.exists()) {
          debugPrint(
            '[RECORDING CATALOG] '
            'Incomplete session: $folderName',
          );

          continue;
        }

        final content = await metadataFile.readAsString();

        final metadata = jsonDecode(content) as Map<String, dynamic>;

        if (metadata['schema_version'] != 1) {
          continue;
        }

        if (metadata['session_id'] != folderName) {
          continue;
        }

        final recording = PPGRecordingSummary(
          sessionId: metadata['session_id'] as String,
          directoryPath: entity.path,
          startedAt: DateTime.parse(metadata['started_at_utc'] as String),
          stoppedAt: DateTime.parse(metadata['stopped_at_utc'] as String),
          dataSource: metadata['data_source'] as String,
          sampleRate: metadata['sample_rate_hz'] as int,
          recordedWindows: metadata['recorded_windows'] as int,
          validSamples: metadata['valid_samples'] as int,
          missingSamples: metadata['missing_samples'] as int,
          durationSeconds: (metadata['duration_seconds'] as num).toDouble(),
        );

        if (recording.validSamples <= 0 ||
            recording.missingSamples < 0 ||
            !recording.durationSeconds.isFinite ||
            recording.durationSeconds <= 0) {
          continue;
        }

        recordings.add(recording);

        debugPrint(
          '[RECORDING FOUND] '
          'Session: ${recording.sessionId} | '
          'Duration: ${recording.durationSeconds} s | '
          'Samples: ${recording.validSamples}',
        );
      } catch (error) {
        debugPrint(
          '[RECORDING CATALOG ERROR] '
          '$folderName: $error',
        );
      }
    }

    // Newest recordings first.
    recordings.sort((a, b) => b.startedAt.compareTo(a.startedAt));

    debugPrint(
      '[RECORDING CATALOG] '
      'Total recordings: ${recordings.length}',
    );

    return recordings;
  }
}
