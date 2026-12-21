import 'dart:convert';
import 'dart:io';

import 'package:flutter/cupertino.dart';

import '../services/ppg_arrhythmia_classifier.dart';
import '../services/fusion_arrhythmia_classifier.dart';
import '../services/arrhythmia_report_service.dart';
import 'arrhythmia_report_screen.dart';

const _bg = Color(0xFF0B192C);
const _surface = Color(0xFF142B48);
const _fg = Color(0xFFF1F5FF);
const _muted = Color(0xFFB0C4DE);
const _accent = Color(0xFF60A5FA);

class PPGArrhythmiaScreen extends StatefulWidget {
  const PPGArrhythmiaScreen({super.key, required this.directoryPath});
  final String directoryPath;

  @override
  State<PPGArrhythmiaScreen> createState() => _PPGArrhythmiaScreenState();
}

class _PPGArrhythmiaScreenState extends State<PPGArrhythmiaScreen> {
  PPGAnalysisResult? _result;
  bool _busy = false;
  bool _reportBusy = false;
  bool _showFusion = false;
  double? _duration;
  String? _error;

  @override
  void initState() {
    super.initState();
    // The saved PPG is analyzed automatically once the page opens.
    _analyze();
  }

  Future<void> _analyze() async {
    if (_busy || _reportBusy) return;
    final fusion = _showFusion;
    setState(() {
      _busy = true;
      _error = null;
      _result = null;
    });
    try {
      final meta = jsonDecode(
        await File('${widget.directoryPath}/metadata.json').readAsString(),
      ) as Map<String, dynamic>;
      final samples = meta['total_timeline_samples'];
      final rate = meta['sample_rate_hz'];
      if (samples is! int || samples <= 0 || rate is! int || rate <= 0) {
        throw const FormatException('Invalid recording metadata');
      }
      if (!mounted) return;
      setState(() => _duration = samples / rate);
      if (rate != PPGArrhythmiaClassifier.sampleRate) {
        throw StateError(
          'Recording sample rate is $rate Hz; model requires 125 Hz.',
        );
      }
      if (samples < PPGArrhythmiaClassifier.segmentSize) {
        throw StateError(
          'Recording is only ${_duration!.toStringAsFixed(2)} s. '
          'The classifier requires at least 30 seconds of continuous ${fusion ? 'paired PPG and ECG' : 'PPG'}.',
        );
      }
      final tag = fusion ? 'FUSION CLASSIFIER' : 'PPG CLASSIFIER';
      debugPrint('[$tag] Analyzing saved recording');
      final result = fusion
          ? await FusionArrhythmiaClassifier.analyze(
              directory: widget.directoryPath,
              cancelled: () => !mounted,
            )
          : await PPGArrhythmiaClassifier.analyze(
              directory: widget.directoryPath,
              cancelled: () => !mounted,
            );
      if (!mounted) return;
      setState(() => _result = result);
      debugPrint('[$tag] PASS | Segments: ${result.segments.length}');
    } catch (e) {
      debugPrint('[${fusion ? 'FUSION' : 'PPG'} CLASSIFIER ERROR] $e');
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _generateReport() async {
    final result = _result;
    if (result == null || _busy || _reportBusy) return;
    final fusion = _showFusion;
    setState(() => _reportBusy = true);
    try {
      final report = await ArrhythmiaReportService.generate(
        directoryPath: widget.directoryPath,
        result: result,
        fusion: fusion,
      );
      if (!mounted) return;
      debugPrint('[REPORT] PDF generated: ${report.filename}');
      await Navigator.of(context).push(
        CupertinoPageRoute<void>(
          builder: (_) => ArrhythmiaReportScreen(report: report),
        ),
      );
    } catch (e) {
      debugPrint('[REPORT ERROR] $e');
      if (!mounted) return;
      await showCupertinoDialog<void>(
        context: context,
        builder: (context) => CupertinoAlertDialog(
          title: const Text('Report unavailable'),
          content: Text('$e'),
          actions: [
            CupertinoDialogAction(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('OK'),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) setState(() => _reportBusy = false);
    }
  }

  Widget _card(List<Widget> children) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: _surface,
      border: Border.all(color: const Color(0xFF29415F)),
      borderRadius: BorderRadius.circular(16),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    ),
  );

  int _top(List<double> scores) {
    var index = 0;
    for (var i = 1; i < scores.length; i++) {
      if (scores[i] > scores[index]) index = i;
    }
    return index;
  }

  Widget _probabilityRow(String label, double score, bool top) {
    final color = top ? const Color(0xFF34D399) : _accent;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: const TextStyle(color: _fg, fontSize: 13),
                ),
              ),
              Text(
                '${(score * 100).toStringAsFixed(1)}%',
                style: TextStyle(color: color, fontWeight: FontWeight.w600),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: Container(
              height: 6,
              color: const Color(0xFF29415F),
              child: Align(
                alignment: Alignment.centerLeft,
                child: FractionallySizedBox(
                  widthFactor: score.clamp(0.0, 1.0).toDouble(),
                  heightFactor: 1,
                  child: ColoredBox(color: color),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final result = _result;
    final error = _error;
    const heading = TextStyle(
      color: _fg,
      fontSize: 18,
      fontWeight: FontWeight.w700,
    );
    const body = TextStyle(color: _muted, fontSize: 14);
    return CupertinoPageScaffold(
      backgroundColor: _bg,
      navigationBar: const CupertinoNavigationBar(
        backgroundColor: _surface,
        middle: Text('Arrhythmia Analysis', style: TextStyle(color: _fg)),
      ),
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            CupertinoSlidingSegmentedControl<bool>(
              groupValue: _showFusion,
              children: const {
                false: Padding(
                  padding: EdgeInsets.all(8),
                  child: Text('PPG Only'),
                ),
                true: Padding(
                  padding: EdgeInsets.all(8),
                  child: Text('PPG + ECG'),
                ),
              },
              onValueChanged: (value) {
                if (value == null ||
                    _busy ||
                    _reportBusy ||
                    value == _showFusion)
                  return;
                setState(() => _showFusion = value);
                _analyze();
              },
            ),
            const SizedBox(height: 12),
            _card([
              Text(
                _showFusion ? 'PPG–ECG Late Fusion' : 'PPG-only Classifier',
                style: heading,
              ),
              const SizedBox(height: 6),
              Text(
                _showFusion
                    ? 'Reconstructed PPG + Generated ECG'
                    : 'CNN Student KD · Reconstructed PPG',
                style: body,
              ),
              const SizedBox(height: 6),
              Text(
                _duration == null
                    ? 'Loading saved recording…'
                    : 'Recording: ${_duration!.toStringAsFixed(2)} s',
                style: body,
              ),
              const SizedBox(height: 6),
              const Text(
                '125 Hz · 30 s per segment · 3 × 2048 samples',
                style: body,
              ),
              if (_showFusion)
                const Text(
                  'PPG 0.5–8 Hz · ECG 0.5–40 Hz · z-score per crop',
                  style: body,
                ),
            ]),
            const SizedBox(height: 12),
            if (_busy)
              _card([
                const CupertinoActivityIndicator(),
                const SizedBox(height: 12),
                Text(
                  _showFusion
                      ? 'Analyzing saved PPG and ECG…'
                      : 'Analyzing saved PPG…',
                  textAlign: TextAlign.center,
                  style: body,
                ),
              ]),
            if (error != null) ...[
              _card([
                const Text('Analysis not available', style: heading),
                const SizedBox(height: 6),
                Text(
                  error,
                  style: const TextStyle(
                    color: Color(0xFFFBBF24),
                    fontSize: 14,
                  ),
                ),
              ]),
              const SizedBox(height: 12),
            ],
            if (result != null) ...[
              _card([
                Text(
                  '${result.segments.length} analyzed 30 s segments',
                  style: heading,
                ),
                const SizedBox(height: 8),
                Text(
                  'Analyzed coverage: ${(100 * result.segments.length * 3750 / result.totalSamples).toStringAsFixed(1)}%',
                  style: body,
                ),
                if (result.rejectedSegments > 0)
                  Text(
                    'Rejected flat segments: ${result.rejectedSegments}',
                    style: body,
                  ),
                if (result.missingEcgSamples > 0)
                  Text(
                    'Samples without valid ECG: ${result.missingEcgSamples}',
                    style: body,
                  ),
                const Text(
                  'Partial segments and gaps are excluded.',
                  style: body,
                ),
              ]),
              const SizedBox(height: 12),
              _card([
                const Text('Analysis Report', style: heading),
                const SizedBox(height: 6),
                const Text(
                  'Export the current model results and saved signal excerpt as a PDF.',
                  style: body,
                ),
                const SizedBox(height: 10),
                CupertinoButton.filled(
                  onPressed: _reportBusy ? null : _generateReport,
                  child: _reportBusy
                      ? const CupertinoActivityIndicator(
                          color: CupertinoColors.white,
                        )
                      : const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(CupertinoIcons.doc_text),
                            SizedBox(width: 8),
                            Text('Generate & Share Report'),
                          ],
                        ),
                ),
              ]),
              const SizedBox(height: 12),
              for (final w in result.segments)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: _card([
                    Text(
                      'Segment ${result.segments.indexOf(w) + 1} · ${w.start.toStringAsFixed(2)}–${(w.start + 30).toStringAsFixed(2)} s',
                      style: body,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      result.labels[_top(w.scores)],
                      style: const TextStyle(
                        color: Color(0xFF34D399),
                        fontSize: 24,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Top model score: ${(w.scores[_top(w.scores)] * 100).toStringAsFixed(1)}%',
                      style: body,
                    ),
                    const SizedBox(height: 12),
                    const Text('Class Probabilities', style: heading),
                    for (var i = 0; i < w.scores.length; i++)
                      _probabilityRow(
                        result.labels[i],
                        w.scores[i],
                        i == _top(w.scores),
                      ),
                    const SizedBox(height: 12),
                    Text(
                      'Inference (3 crops): ${w.elapsedMs.toStringAsFixed(2)} ms',
                      style: body,
                    ),
                    if (w.gate != null)
                      Text(
                        'Mean fusion gate: ${w.gate!.toStringAsFixed(4)}',
                        style: body,
                      ),
                  ]),
                ),
            ],
            CupertinoButton.filled(
              onPressed: (_busy || _reportBusy) ? null : _analyze,
              child: Text(
                result != null
                    ? 'Analyze Again'
                    : (_showFusion ? 'Analyze PPG + ECG' : 'Analyze PPG Only'),
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              'Research model outputs only. Not a medical diagnosis.',
              style: body,
            ),
          ],
        ),
      ),
    );
  }
}
