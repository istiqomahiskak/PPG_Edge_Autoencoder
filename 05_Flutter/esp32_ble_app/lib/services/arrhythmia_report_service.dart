import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'ppg_arrhythmia_classifier.dart';

class ArrhythmiaReport {
  const ArrhythmiaReport({required this.bytes, required this.filename});
  final Uint8List bytes;
  final String filename;
}

class _WaveformExcerpt {
  const _WaveformExcerpt(this.start, this.ppg, this.ecg);
  final double start;
  final List<double> ppg;
  final List<double> ecg;
}

class ArrhythmiaReportService {
  static const _navy = PdfColor.fromInt(0xFF10364C);
  static const _teal = PdfColor.fromInt(0xFF087D89);
  static const _muted = PdfColor.fromInt(0xFF546B7A);
  static const _pale = PdfColor.fromInt(0xFFEAF3F5);
  static const _line = PdfColor.fromInt(0xFFD7E3E8);
  static const _segmentSamples = 3750;
  static const _excerptSeconds = 8;

  static Future<ArrhythmiaReport> generate({
    required String directoryPath,
    required PPGAnalysisResult result,
    required bool fusion,
  }) async {
    if (result.segments.isEmpty ||
        result.sampleRate != 125 ||
        result.totalSamples <= 0 ||
        result.labels.length != 4) {
      throw StateError('No valid analysis result available.');
    }
    for (final segment in result.segments) {
      if (segment.scores.length != result.labels.length ||
          segment.scores.any((v) => !v.isFinite || v < 0 || v > 1.001) ||
          !segment.start.isFinite ||
          segment.start < 0 ||
          !segment.elapsedMs.isFinite ||
          segment.elapsedMs < 0 ||
          (fusion && (segment.gate == null || !segment.gate!.isFinite))) {
        throw StateError('Invalid analysis result.');
      }
    }

    final meta = jsonDecode(
      await File('$directoryPath/metadata.json').readAsString(),
    ) as Map<String, dynamic>;
    if (meta['sample_rate_hz'] != result.sampleRate ||
        meta['total_timeline_samples'] != result.totalSamples) {
      throw StateError('Recording metadata changed. Analyze again.');
    }
    final source = meta['source'] ?? meta['source_mode'] ?? meta['ppg_source'];
    final sourceName = switch (source?.toString().toLowerCase()) {
      'dataset' => 'Dataset',
      'hardware' => 'Hardware',
      _ => 'Not recorded',
    };
    final session = Directory(directoryPath).uri.pathSegments
        .where((s) => s.isNotEmpty)
        .last;
    final cleanSession = session.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
    final label = fusion ? 'PPG + ECG Late Fusion' : 'PPG-only Student KD';
    final mode = fusion ? 'fusion' : 'ppg_only';
    final filename = 'PulseWear_${cleanSession}_$mode.pdf';
    final timestamp = DateTime.now().toUtc().toIso8601String();
    final excerpt = await _readExcerpt(directoryPath, result, fusion);

    // An optional existing app asset: a missing logo must not block the report.
    pw.MemoryImage? logo;
    try {
      final data = await rootBundle.load('assets/images/pulsewear_icon.png');
      logo = pw.MemoryImage(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
    } catch (_) {
      logo = null;
    }

    final counts = List<int>.filled(result.labels.length, 0);
    var totalInference = 0.0;
    var gateSum = 0.0;
    for (final segment in result.segments) {
      counts[_top(segment.scores)]++;
      totalInference += segment.elapsedMs;
      gateSum += segment.gate ?? 0;
    }
    final n = result.segments.length;
    final covered = n * _segmentSamples;
    final coverage = 100 * covered / result.totalSamples;
    final duration = result.totalSamples / result.sampleRate;
    final logoImage = logo;
    final doc = pw.Document(
      title: 'PulseWear AI - $label',
      author: 'PulseWear AI',
    );

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.fromLTRB(34, 36, 34, 36),
        maxPages: 20 + n,
        theme: pw.ThemeData.withFont(
          base: pw.Font.helvetica(),
          bold: pw.Font.helveticaBold(),
        ),
        header: (_) => pw.Container(
          padding: const pw.EdgeInsets.only(bottom: 7),
          decoration: const pw.BoxDecoration(
            border: pw.Border(bottom: pw.BorderSide(color: _line)),
          ),
          child: pw.Row(
            children: [
              if (logoImage != null) ...[
                pw.Image(logoImage, width: 29, height: 29),
                pw.SizedBox(width: 9),
              ],
              pw.Expanded(
                child: pw.Text(
                  'PulseWear AI',
                  style: pw.TextStyle(
                    fontSize: 15,
                    fontWeight: pw.FontWeight.bold,
                    color: _navy,
                  ),
                ),
              ),
              _small('ARRHYTHMIA ANALYSIS REPORT'),
            ],
          ),
        ),
        footer: (context) => pw.Container(
          padding: const pw.EdgeInsets.only(top: 8),
          decoration: const pw.BoxDecoration(
            border: pw.Border(top: pw.BorderSide(color: _line)),
          ),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              _small('Research use only - not a medical diagnosis'),
              _small('Page ${context.pageNumber} / ${context.pagesCount}'),
            ],
          ),
        ),
        build: (_) => [
          pw.SizedBox(height: 13),
          pw.Text(
            'Recording Analysis',
            style: pw.TextStyle(
              fontSize: 25,
              fontWeight: pw.FontWeight.bold,
              color: _navy,
            ),
          ),
          pw.SizedBox(height: 4),
          pw.Text(label, style: const pw.TextStyle(fontSize: 13, color: _teal)),
          pw.SizedBox(height: 12),
          _small('Report created (UTC): $timestamp'),
          _small('Session: $cleanSession'),
          _section('Recording information'),
          _info([
            ['Data source', sourceName],
            ['Recording duration', '${duration.toStringAsFixed(2)} s'],
            ['Sampling rate', '${result.sampleRate} Hz'],
            ['Timeline samples', '${result.totalSamples}'],
            ['Analyzed segments', '$n x 30 s'],
            ['Analyzed coverage', '${coverage.toStringAsFixed(1)}%'],
            ['Analyzed samples', '$covered'],
            ['Rejected flat segments', '${result.rejectedSegments}'],
            if (fusion)
              ['PPG samples without valid ECG', '${result.missingEcgSamples}'],
          ]),
          _section('Signal waveforms'),
          _small(
            'Saved signal excerpt: ${excerpt.start.toStringAsFixed(2)} - '
            '${(excerpt.start + _excerptSeconds).toStringAsFixed(2)} s '
            'of the first analyzed segment. Not the full recording.',
          ),
          pw.SizedBox(height: 5),
          _plot(
            'Reconstructed PPG (saved amplitude, a.u.)',
            excerpt.ppg,
            '#087D89',
          ),
          if (fusion) ...[
            pw.SizedBox(height: 8),
            _plot(
              'AI-generated ECG (saved amplitude, a.u.)',
              excerpt.ecg,
              '#C85161',
            ),
          ],
          _section('Classification summary'),
          _small(
            'Number of analyzed segments with each top model class. '
            'These counts do not establish a recording-level diagnosis.',
          ),
          pw.SizedBox(height: 7),
          for (var i = 0; i < counts.length; i++)
            _countBar(result.labels[i], counts[i], n),
          _section('Technical details'),
          _info([
            [
              'Model file',
              fusion
                  ? 'arrhythmia_late2_fusion.tflite'
                  : 'ppg_classifier_v0.tflite',
            ],
            ['Classifier input', fusion ? '[1, 2, 2048]' : '[1, 1, 2048]'],
            ['Segment and crop', '3750 samples; 3 x 2048'],
            [
              'Mean inference / segment',
              '${(totalInference / n).toStringAsFixed(2)} ms',
            ],
            ['Total inference', '${totalInference.toStringAsFixed(2)} ms'],
            if (fusion)
              ['Mean fusion gate (raw)', '${(gateSum / n).toStringAsFixed(4)}'],
          ]),
          _small(
            'Inference times exclude PDF generation and other processing.',
          ),
          _section('Segment predictions'),
          _small(
            'Scores are the classifier outputs averaged across three crops. '
            'SR = Sinus-Origin Rhythm, AF = Atrial Fibrillation, '
            'AFLT = Atrial Flutter, SVT = Supraventricular Tachycardia.',
          ),
          pw.SizedBox(height: 6),
          _segmentsTable(result, fusion),
          _section('Research notes'),
          _small(
            'AI model predictions are exploratory research outputs, not a medical '
            'diagnosis or a recommendation for care. Model scores are not calibrated '
            'clinical probabilities. Gaps, invalid samples and incomplete segments '
            'are excluded by the classifier.',
          ),
          if (fusion) ...[
            pw.SizedBox(height: 4),
            _small(
              'Generated ECG is estimated from PPG, not independently measured '
              'ECG. The gate is a raw model value and is not a clinical metric. '
              'Fusion preprocessing parity with training remains to be verified.',
            ),
          ],
        ],
      ),
    );
    return ArrhythmiaReport(bytes: await doc.save(), filename: filename);
  }

  static Future<_WaveformExcerpt> _readExcerpt(
    String path,
    PPGAnalysisResult result,
    bool fusion,
  ) async {
    final rate = result.sampleRate;
    final start = (result.segments.first.start * rate).round();
    final size = _excerptSeconds * rate;
    final ppg = <double>[];
    final ecg = <double>[];
    var expected = start;
    var header = false;
    final baseHeader =
        'sample_index,sequence,window_sample_index,time_s,reconstructed_ppg,valid';
    final name = fusion ? 'ppg_ecg.csv' : 'ppg.csv';
    await for (final line in File(
      '$path/$name',
    ).openRead().transform(utf8.decoder).transform(const LineSplitter())) {
      if (!header) {
        final wanted = fusion
            ? '$baseHeader,generated_ecg,ecg_valid'
            : baseHeader;
        if (line.trim() != wanted)
          throw const FormatException('Unexpected CSV header');
        header = true;
        continue;
      }
      if (line.trim().isEmpty) continue;
      final f = line.split(',');
      if (f.length != (fusion ? 8 : 6)) {
        throw const FormatException('Invalid saved waveform row');
      }
      final index = int.parse(f[0]);
      if (index < start) continue;
      if (index >= start + size) break;
      final p = double.tryParse(f[4]);
      if (index != expected || f[5] != '1' || p == null || !p.isFinite) {
        throw StateError(
          'Saved PPG excerpt is no longer valid. Analyze again.',
        );
      }
      ppg.add(p);
      if (fusion) {
        final e = double.tryParse(f[6]);
        if (f[7] != '1' || e == null || !e.isFinite) {
          throw StateError(
            'Saved ECG excerpt is no longer valid. Analyze again.',
          );
        }
        ecg.add(e);
      }
      expected++;
      if (ppg.length == size) break;
    }
    if (ppg.length != size || (fusion && ecg.length != size)) {
      throw StateError('Saved waveform excerpt is incomplete.');
    }
    return _WaveformExcerpt(start / rate, ppg, ecg);
  }

  static int _top(List<double> scores) {
    var top = 0;
    for (var i = 1; i < scores.length; i++) {
      if (scores[i] > scores[top]) top = i;
    }
    return top;
  }

  static pw.Widget _small(String value) =>
      pw.Text(value, style: const pw.TextStyle(fontSize: 9, color: _muted));

  static pw.Widget _section(String value) => pw.Padding(
    padding: const pw.EdgeInsets.only(top: 15, bottom: 6),
    child: pw.Text(
      value,
      style: pw.TextStyle(
        fontSize: 14,
        fontWeight: pw.FontWeight.bold,
        color: _navy,
      ),
    ),
  );

  static pw.Widget _info(List<List<String>> rows) => pw.Table(
    columnWidths: const {0: pw.FlexColumnWidth(1), 1: pw.FlexColumnWidth(1)},
    children: [
      for (var i = 0; i < rows.length; i++)
        pw.TableRow(
          decoration: pw.BoxDecoration(
            color: i.isEven ? _pale : PdfColors.white,
          ),
          children: [
            _cell(rows[i][0], color: _muted),
            _cell(rows[i][1], bold: true),
          ],
        ),
    ],
  );

  static pw.Widget _cell(
    String value, {
    bool bold = false,
    PdfColor color = _navy,
  }) => pw.Padding(
    padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 5),
    child: pw.Text(
      value,
      style: pw.TextStyle(
        fontSize: 9,
        color: color,
        fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
      ),
    ),
  );

  static pw.Widget _countBar(String text, int count, int total) {
    final ratio = count / total;
    return pw.Padding(
      padding: const pw.EdgeInsets.only(bottom: 7),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Row(
            children: [
              pw.Expanded(child: _small(text)),
              _small('$count/$total (${(100 * ratio).toStringAsFixed(1)}%)'),
            ],
          ),
          pw.SizedBox(height: 3),
          pw.Container(
            height: 5,
            color: _pale,
            child: pw.Row(
              children: [
                if (count > 0)
                  pw.Expanded(
                    flex: count,
                    child: pw.Container(height: 5, color: _teal),
                  ),
                if (count < total)
                  pw.Expanded(
                    flex: total - count,
                    child: pw.SizedBox(height: 5),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static pw.Widget _segmentsTable(PPGAnalysisResult result, bool fusion) {
    const short = ['SR', 'AF', 'AFLT', 'SVT'];
    final headers = ['Time (s)', 'Top', ...short, 'ms', if (fusion) 'Gate'];
    return pw.Table(
      border: pw.TableBorder.all(color: _line, width: .35),
      columnWidths: {0: const pw.FlexColumnWidth(1.6)},
      children: [
        pw.TableRow(
          repeat: true,
          decoration: const pw.BoxDecoration(color: _navy),
          children: [
            for (final h in headers)
              _cell(h, bold: true, color: PdfColors.white),
          ],
        ),
        for (var i = 0; i < result.segments.length; i++)
          pw.TableRow(
            decoration: pw.BoxDecoration(
              color: i.isEven ? _pale : PdfColors.white,
            ),
            children: [
              _cell(
                '${result.segments[i].start.toStringAsFixed(2)}-'
                '${(result.segments[i].start + 30).toStringAsFixed(2)}',
              ),
              _cell(short[_top(result.segments[i].scores)], bold: true),
              for (final score in result.segments[i].scores)
                _cell('${(100 * score).toStringAsFixed(1)}%'),
              _cell(result.segments[i].elapsedMs.toStringAsFixed(1)),
              if (fusion) _cell(result.segments[i].gate!.toStringAsFixed(3)),
            ],
          ),
      ],
    );
  }

  static pw.Widget _plot(String title, List<double> values, String color) {
    final min = values.reduce(math.min);
    final max = values.reduce(math.max);
    final range = max > min ? max - min : 1.0;
    const width = 500.0, height = 82.0;
    final svg = StringBuffer(
      '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 500 82">',
    );
    for (var i = 0; i <= 8; i++) {
      final x = 5 + i * (width - 10) / 8;
      svg.write('<path d="M$x 5 V77" stroke="#D7E3E8" stroke-width="0.5"/>');
    }
    for (var i = 0; i <= 4; i++) {
      final y = 5 + i * (height - 10) / 4;
      svg.write('<path d="M5 $y H495" stroke="#D7E3E8" stroke-width="0.5"/>');
    }
    svg.write('<path fill="none" stroke="$color" stroke-width="0.9" d="');
    for (var i = 0; i < values.length; i++) {
      final x = 5 + i * (width - 10) / values.length;
      final y = max == min
          ? height / 2
          : 5 + (max - values[i]) * (height - 10) / range;
      svg.write(
        '${i == 0 ? 'M' : 'L'}${x.toStringAsFixed(2)} ${y.toStringAsFixed(2)} ',
      );
    }
    svg.write('"/></svg>');
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Text(
          title,
          style: pw.TextStyle(
            color: _navy,
            fontSize: 10,
            fontWeight: pw.FontWeight.bold,
          ),
        ),
        pw.SvgImage(svg: svg.toString(), width: width, height: height),
        pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [_small('0 s'), _small('4 s'), _small('8 s')],
        ),
        _small(
          'Range: ${min.toStringAsFixed(3)} to ${max.toStringAsFixed(3)} a.u. '
          '(independent amplitude scale)',
        ),
      ],
    );
  }
}
