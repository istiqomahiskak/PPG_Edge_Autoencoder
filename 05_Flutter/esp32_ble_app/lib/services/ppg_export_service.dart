import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:share_plus/share_plus.dart';

import 'ppg_recording_catalog.dart';

class PPGExportService {
  Future<ShareResult> exportRecording({
    required PPGRecordingSummary recording,
    Rect? sharePositionOrigin,
  }) async {
    final csvFile = File(recording.csvPath);
    final metadataFile = File(recording.metadataPath);

    // =====================================
    // VERIFY FILE EXISTENCE
    // =====================================

    if (!await csvFile.exists()) {
      throw StateError('Recording CSV file not found');
    }

    if (!await metadataFile.exists()) {
      throw StateError('Recording metadata file not found');
    }

    final csvSize = await csvFile.length();
    final metadataSize = await metadataFile.length();

    debugPrint(
      '[PPG EXPORT] '
      'Session: ${recording.sessionId}',
    );

    debugPrint(
      '[PPG EXPORT FILE] '
      'CSV: $csvSize bytes | '
      'JSON: $metadataSize bytes',
    );

    // =====================================
    // NATIVE FILE SHARING
    // =====================================

    final result = await SharePlus.instance.share(
      ShareParams(
        files: [
          XFile(csvFile.path, mimeType: 'text/csv'),
          XFile(metadataFile.path, mimeType: 'application/json'),
        ],

        fileNameOverrides: [
          '${recording.sessionId}_ppg.csv',
          '${recording.sessionId}_metadata.json',
        ],

        subject: 'PPG Recording Export',

        sharePositionOrigin: sharePositionOrigin,
      ),
    );

    debugPrint(
      '[PPG EXPORT RESULT] '
      '${result.status.name}',
    );

    return result;
  }
}
