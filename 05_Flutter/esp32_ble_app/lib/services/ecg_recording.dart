import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Captures model output, never the animated display buffer.
class ECGRecording {
  static const hopSize = 125;
  final Map<int, Float32List> _windows = {};

  void clear() => _windows.clear();

  void append(int sequence, List<double> samples) {
    if (samples.length != hopSize || samples.any((v) => !v.isFinite)) {
      throw ArgumentError('Expected 125 finite ECG samples');
    }
    _windows.putIfAbsent(sequence, () => Float32List.fromList(samples));
  }

  /// Existing PPG CSV is authoritative for the recording timeline.
  /// Missing predictions are blank, not fabricated zeros.
  Future<void> save({
    required String directoryPath,
    required String ppgCsvPath,
  }) async {
    final csv = File('$directoryPath/ppg_ecg.csv');
    final temp = File('${csv.path}.tmp');
    final metadata = File('$directoryPath/ecg_metadata.json');
    final metaTemp = File('${metadata.path}.tmp');
    var rows = 0;
    var valid = 0;
    var headerSeen = false;
    final sink = temp.openWrite();
    try {
      await for (final line in File(
        ppgCsvPath,
      ).openRead().transform(utf8.decoder).transform(const LineSplitter())) {
        if (!headerSeen) {
          if (line.trim() !=
              'sample_index,sequence,window_sample_index,time_s,reconstructed_ppg,valid') {
            throw const FormatException('Unexpected PPG CSV schema');
          }
          headerSeen = true;
          sink.writeln('$line,generated_ecg,ecg_valid');
          continue;
        }
        if (line.isEmpty) continue;
        final fields = line.split(',');
        if (fields.length != 6)
          throw const FormatException('Invalid PPG CSV row');
        final sequence = int.parse(fields[1]);
        final index = int.parse(fields[2]);
        if (index < 0 || index >= hopSize)
          throw const FormatException('Invalid sample index');
        final window = _windows[sequence];
        final double? value = (fields[5] == '1' && window != null)
            ? window[index]
            : null;
        rows++;
        if (value != null && value.isFinite) {
          valid++;
          sink.writeln('$line,$value,1');
        } else {
          sink.writeln('$line,,0');
        }
        if (rows % 4096 == 0) await sink.flush();
      }
      if (!headerSeen || rows == 0)
        throw const FormatException('Empty PPG recording');
      await sink.flush();
    } finally {
      await sink.close();
    }
    await metaTemp.writeAsString(
      const JsonEncoder.withIndent('  ').convert({
        'schema_version': 1,
        'csv_file': 'ppg_ecg.csv',
        'sample_rate_hz': 125,
        'model': 'ppg_to_ecg_21_dual_cross_w1024_float32.tflite',
        'input_window_samples': 1024,
        'hop_samples': 125,
        'ecg_amplitude_unit': 'standardized_a.u.',
        'ecg_kind': 'AI-generated estimate, not measured ECG',
        'alignment': 'PPG sequence and within-window sample index',
        'ppg_rows': rows,
        'valid_ecg_samples': valid,
        'unavailable_ecg_samples_on_ppg_rows': rows - valid,
        'missing_policy':
            'blank ECG, ecg_valid=0; missing PPG rows remain sparse',
      }),
      flush: true,
    );
    await temp.rename(csv.path);
    await metaTemp.rename(metadata.path);
  }
}
