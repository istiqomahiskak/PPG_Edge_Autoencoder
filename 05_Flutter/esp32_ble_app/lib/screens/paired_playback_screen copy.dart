import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/cupertino.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/rendering.dart' show RenderBox;
import 'package:share_plus/share_plus.dart';

import '../services/ppg_recording_catalog.dart';
import 'ppg_arrhythmia_screen.dart';

const _rate = 125;
const _windowSeconds = 5.0;
const _background = Color(0xFF0B192C);
const _foreground = Color(0xFFF1F5FF);
const _accent = Color(0xFF60A5FA);
const _surface = Color(0xFF142B48);
const _border = Color(0xFF29415F);
const _muted = Color(0xFFB0C4DE);

/// Preserves the existing playback screen for sessions without paired files.
class PairedPlaybackScreen extends StatefulWidget {
  const PairedPlaybackScreen({
    super.key,
    required this.directoryPath,
    required this.legacyBuilder,
    this.recording,
  });
  final String directoryPath;
  final WidgetBuilder legacyBuilder;
  final PPGRecordingSummary? recording;
  @override
  State<PairedPlaybackScreen> createState() => _PairedPlaybackScreenState();
}

class _PairedData {
  _PairedData(this.indices, this.ppg, this.ecg, this.total, this.valid);
  final Int64List indices;
  final Float64List ppg, ecg;
  final int total, valid;
  double get duration => total / _rate;

  static Future<_PairedData?> load(String directory) async {
    final csv = File('$directory/ppg_ecg.csv');
    final ecgMeta = File('$directory/ecg_metadata.json');
    final hasCsv = await csv.exists();
    final hasMeta = await ecgMeta.exists();
    if (!hasCsv && !hasMeta) return null;
    if (!hasCsv || !hasMeta) {
      throw const FormatException('Incomplete paired recording');
    }
    final meta = jsonDecode(
      await File('$directory/metadata.json').readAsString(),
    ) as Map<String, dynamic>;
    final em = jsonDecode(await ecgMeta.readAsString()) as Map<String, dynamic>;
    final total = meta['total_timeline_samples'];
    final rows = em['ppg_rows'];
    final valid = em['valid_ecg_samples'];
    if (meta['schema_version'] != 1 ||
        em['schema_version'] != 1 ||
        meta['sample_rate_hz'] != _rate ||
        em['sample_rate_hz'] != _rate ||
        total is! int ||
        total <= 0 ||
        rows is! int ||
        rows <= 0 ||
        rows > 450000 ||
        rows > total ||
        valid is! int ||
        valid < 0 ||
        valid > rows ||
        meta['valid_samples'] != rows) {
      throw const FormatException('Invalid paired recording metadata');
    }
    final indices = Int64List(rows);
    final ppg = Float64List(rows);
    final ecg = Float64List(rows);
    var n = 0, good = 0, previous = -1;
    var header = false;
    await for (final line
        in csv
            .openRead()
            .transform(utf8.decoder)
            .transform(const LineSplitter())) {
      if (!header) {
        if (line.trim() !=
            'sample_index,sequence,window_sample_index,time_s,reconstructed_ppg,valid,generated_ecg,ecg_valid') {
          throw const FormatException('Unexpected paired CSV header');
        }
        header = true;
        continue;
      }
      if (line.trim().isEmpty) continue;
      final f = line.split(',');
      if (f.length != 8 || n >= rows)
        throw const FormatException('Invalid CSV row');
      final i = int.parse(f[0]);
      final t = double.parse(f[3]);
      final p = double.parse(f[4]);
      if (i <= previous ||
          i >= total ||
          !t.isFinite ||
          (t - i / _rate).abs() > 1e-6 ||
          !p.isFinite ||
          f[5] != '1') {
        throw const FormatException('Invalid PPG timeline');
      }
      double e = double.nan;
      if (f[7] == '1') {
        e = double.parse(f[6]);
        if (!e.isFinite) throw const FormatException('Invalid ECG amplitude');
        good++;
      } else if (f[7] != '0' || f[6].isNotEmpty) {
        throw const FormatException('Invalid ECG validity flag');
      }
      indices[n] = i;
      ppg[n] = p;
      ecg[n] = e;
      previous = i;
      n++;
    }
    if (!header || n != rows || good != valid)
      throw const FormatException('Paired CSV count mismatch');
    return _PairedData(indices, ppg, ecg, total, good);
  }
}

class _PairedPlaybackScreenState extends State<PairedPlaybackScreen>
    with SingleTickerProviderStateMixin {
  late final Future<_PairedData?> _load;
  late final Ticker _ticker;
  double _position = 0;
  double _anchor = 0;
  double _duration = 0;
  bool _playing = false;
  bool _exporting = false;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
    _load = _loadRecording();
  }

  Future<_PairedData?> _loadRecording() async {
    final data = await _PairedData.load(widget.directoryPath);
    if (mounted && data != null) {
      _duration = data.duration;
      // Immediately show the last five seconds (like the live view).
      _position = _duration;
    }
    return data;
  }

  void _onTick(Duration elapsed) {
    if (!mounted || !_playing) return;
    setState(() {
      _position = math.min(
        _duration,
        _anchor + elapsed.inMicroseconds / 1000000,
      );
      if (_position >= _duration) _pause();
    });
  }

  void _pause() {
    _ticker.stop();
    _playing = false;
  }

  void _seek(double value) {
    setState(() {
      _pause();
      _position = value.clamp(0.0, _duration).toDouble();
    });
  }

  void _toggle() {
    if (_playing) {
      setState(_pause);
      return;
    }
    setState(() {
      if (_position >= _duration) _position = 0;
      _anchor = _position;
      _playing = true;
    });
    _ticker.start();
  }

  Future<void> _exportRecording(BuildContext buttonContext) async {
    if (_exporting || !mounted) return;

    // Anchor the native share sheet to the button (especially on iPad).
    final renderObject = buttonContext.findRenderObject();
    final origin =
        renderObject is RenderBox &&
            renderObject.attached &&
            renderObject.hasSize &&
            !renderObject.size.isEmpty
        ? renderObject.localToGlobal(Offset.zero) & renderObject.size
        : null;

    setState(() {
      _pause();
      _exporting = true;
    });

    try {
      final files = <XFile>[];
      for (final filename in [
        'ppg_ecg.csv',
        'ppg.csv',
        'metadata.json',
        'ecg_metadata.json',
      ]) {
        final path = '${widget.directoryPath}/$filename';
        if (!await File(path).exists()) {
          throw FileSystemException('Recording file not found', path);
        }
        files.add(XFile(path));
      }
      if (!mounted) return;

      await SharePlus.instance.share(
        ShareParams(files: files, sharePositionOrigin: origin),
      );
    } catch (error) {
      debugPrint('[RECORDING EXPORT ERROR] $error');
      if (!mounted) return;
      await showCupertinoDialog<void>(
        context: context,
        builder: (dialogContext) => CupertinoAlertDialog(
          title: const Text('Export Failed'),
          content: Text('$error'),
          actions: [
            CupertinoDialogAction(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('OK'),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  String _formatDate(DateTime value) {
    final date = value.toLocal();
    String pad(int number) => number.toString().padLeft(2, '0');
    return '${date.year}-${pad(date.month)}-${pad(date.day)} '
        '${pad(date.hour)}:${pad(date.minute)}:${pad(date.second)}';
  }

  Widget _detailRow(String label, String value, {Color color = _foreground}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Text(
              label,
              style: const TextStyle(color: _muted, fontSize: 13),
            ),
          ),
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: TextStyle(
                color: color,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _recordDetails(_PairedData data) {
    final recording = widget.recording;
    final ppgMissing = data.total - data.indices.length;
    final ecgMissing = data.total - data.valid;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _surface,
        border: Border.all(color: _border),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Recording Details',
            style: TextStyle(
              color: _foreground,
              fontSize: 18,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          if (recording != null) ...[
            _detailRow('Date', _formatDate(recording.startedAt)),
            _detailRow(
              'Source',
              recording.dataSource == 'simulation'
                  ? 'Simulation'
                  : '${recording.dataSource}',
            ),
          ],
          _detailRow('Duration', '${data.duration.toStringAsFixed(2)} s'),
          _detailRow('Sampling rate', '125 Hz'),
          _detailRow('Timeline samples', '${data.total}'),
          _detailRow('Valid PPG samples', '${data.indices.length}'),
          _detailRow(
            'Missing PPG samples',
            '$ppgMissing',
            color: ppgMissing == 0
                ? const Color(0xFF34D399)
                : const Color(0xFFFBBF24),
          ),
          _detailRow('Valid ECG samples', '${data.valid}'),
          _detailRow(
            'Unavailable ECG samples',
            '$ecgMissing',
            color: ecgMissing == 0
                ? const Color(0xFF34D399)
                : const Color(0xFFFBBF24),
          ),
          _detailRow(
            'ECG timeline coverage',
            '${(100 * data.valid / data.total).toStringAsFixed(1)}%',
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<_PairedData?>(
      future: _load,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const CupertinoPageScaffold(
            backgroundColor: _background,
            navigationBar: CupertinoNavigationBar(
              backgroundColor: _surface,
              middle: Text('Playback'),
            ),
            child: Center(child: CupertinoActivityIndicator()),
          );
        }
        if (snap.hasError) {
          return CupertinoPageScaffold(
            backgroundColor: _background,
            navigationBar: const CupertinoNavigationBar(
              backgroundColor: _surface,
              middle: Text('Playback'),
            ),
            child: SafeArea(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Cannot load paired recording: ${snap.error}',
                        style: const TextStyle(color: _foreground),
                      ),
                      CupertinoButton(
                        onPressed: () => Navigator.of(context).pushReplacement(
                          CupertinoPageRoute<void>(
                            builder: widget.legacyBuilder,
                          ),
                        ),
                        child: const Text('Open PPG only'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }
        final data = snap.data;
        if (data == null) return widget.legacyBuilder(context);

        // Both plots use exactly the same saved time coordinates.
        // Before five seconds have elapsed, the unused left side is blank.
        return CupertinoPageScaffold(
          backgroundColor: _background,
          navigationBar: const CupertinoNavigationBar(
            backgroundColor: _surface,
            middle: Text('Record Detail', style: TextStyle(color: _foreground)),
          ),
          child: SafeArea(
            child: LayoutBuilder(
              builder: (context, constraints) => ListView(
                padding: EdgeInsets.symmetric(
                  horizontal: math.max(16.0, (constraints.maxWidth - 820) / 2),
                  vertical: 16,
                ),
                children: [
                  _recordDetails(data),
                  const SizedBox(height: 12),
                  _card(
                    title: 'Reconstructed PPG',
                    subtitle: 'Decoded PPG · 125 Hz',
                    status: 'Saved PPG',
                    data: data,
                    values: data.ppg,
                    color: const Color(0xFF38BDF8),
                  ),
                  const SizedBox(height: 12),
                  _card(
                    title: 'AI-Generated ECG',
                    subtitle: 'Estimated from PPG · 125 Hz · Normalized amplitude (a.u.)',
                    status: data.valid == 0
                        ? 'No ECG samples available in this recording'
                        : 'Saved ECG · ${(100 * data.valid / data.indices.length).toStringAsFixed(1)}% coverage',
                    data: data,
                    values: data.ecg,
                    color: const Color(0xFF34D399),
                    footer:
                        'Research estimate · Not a measured or diagnostic ECG',
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Blank segments indicate unavailable samples.',
                    style: TextStyle(color: _muted, fontSize: 12),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    '${_position.toStringAsFixed(2)} / ${data.duration.toStringAsFixed(2)} s',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: _foreground,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  CupertinoSlider(
                    value: _position,
                    min: 0,
                    max: data.duration,
                    activeColor: _accent,
                    onChanged: _exporting ? null : _seek,
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      CupertinoButton(
                        onPressed: _exporting ? null : () => _seek(0),
                        child: const Text('Restart'),
                      ),
                      CupertinoButton.filled(
                        onPressed: _exporting ? null : _toggle,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              _playing
                                  ? CupertinoIcons.pause_fill
                                  : CupertinoIcons.play_fill,
                            ),
                            const SizedBox(width: 8),
                            Text(_playing ? 'Pause' : 'Play'),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Builder(
                    builder: (buttonContext) => CupertinoButton.filled(
                      onPressed: _exporting
                          ? null
                          : () => _exportRecording(buttonContext),
                      child: _exporting
                          ? const CupertinoActivityIndicator()
                          : const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(CupertinoIcons.share),
                                SizedBox(width: 8),
                                Text('Export Recording'),
                              ],
                            ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'PPG + ECG CSV, PPG CSV, and metadata',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: _muted, fontSize: 12),
                  ),
                  const SizedBox(height: 12),
                  CupertinoButton(
                    color: const Color(0xFF0D9488),
                    onPressed: _exporting
                        ? null
                        : () {
                            setState(_pause);
                            Navigator.of(context).push<void>(
                              CupertinoPageRoute<void>(
                                builder: (_) => PPGArrhythmiaScreen(
                                  directoryPath: widget.directoryPath,
                                ),
                              ),
                            );
                          },
                    child: const Text('Analyze Arrhythmia (PPG Only)'),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _card({
    required String title,
    required String subtitle,
    required String status,
    required _PairedData data,
    required Float64List values,
    required Color color,
    String? footer,
  }) {
    const labelStyle = TextStyle(color: _muted, fontSize: 11);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _surface,
        border: Border.all(color: _border),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: const TextStyle(
              color: _foreground,
              fontSize: 18,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(subtitle, style: const TextStyle(color: _muted, fontSize: 12)),
          const SizedBox(height: 6),
          Text(status, style: const TextStyle(color: _accent, fontSize: 12)),
          const SizedBox(height: 8),
          SizedBox(
            height: 120,
            child: RepaintBoundary(
              child: CustomPaint(
                painter: _TracePainter(data.indices, values, _position, color),
              ),
            ),
          ),
          const Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('−5 s', style: labelStyle),
              Text('−2.5 s', style: labelStyle),
              Text('Latest', style: labelStyle),
            ],
          ),
          if (footer != null) ...[
            const SizedBox(height: 6),
            Text(footer, style: labelStyle),
          ],
        ],
      ),
    );
  }
}

class _TracePainter extends CustomPainter {
  _TracePainter(this.indices, this.values, this.position, this.color);

  final Int64List indices;
  final Float64List values;
  final double position;
  final Color color;

  int _lower(double target) {
    var a = 0;
    var b = indices.length;
    while (a < b) {
      final m = (a + b) ~/ 2;
      if (indices[m] < target) {
        a = m + 1;
      } else {
        b = m;
      }
    }
    return a;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()
      ..color = _border
      ..strokeWidth = 1;
    for (var i = 0; i <= 10; i++) {
      final x = size.width * i / 10;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), grid);
    }
    for (var i = 0; i <= 4; i++) {
      final y = size.height * i / 4;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }

    final start = position - _windowSeconds;
    final first = _lower(start * _rate);
    final end = _lower(position * _rate);
    var lo = double.infinity;
    var hi = -double.infinity;
    for (var i = first; i < end; i++) {
      final v = values[i];
      if (v.isFinite) {
        lo = math.min(lo, v);
        hi = math.max(hi, v);
      }
    }
    if (!lo.isFinite || !hi.isFinite) return;

    // Same dynamic display scaling as the live ECG painter.
    // Neither saved amplitudes nor model parameters are modified.
    final center = (lo + hi) / 2;
    final range = math.max(hi - lo, 0.01);
    final path = Path();
    final trace = Paint()
      ..color = color
      ..strokeWidth = 1.6
      ..style = PaintingStyle.stroke;
    int? previous;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    for (var i = first; i < end; i++) {
      final v = values[i];
      if (!v.isFinite) {
        previous = null;
        continue;
      }
      final x = (indices[i] / _rate - start) / _windowSeconds * size.width;
      final y = size.height * (0.5 - 0.8 * (v - center) / range);
      if (previous == null || indices[i] != previous + 1) {
        path.moveTo(x, y);
        canvas.drawCircle(Offset(x, y), 0.8, Paint()..color = color);
      } else {
        path.lineTo(x, y);
      }
      previous = indices[i];
    }
    canvas.drawPath(path, trace);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _TracePainter old) =>
      old.indices != indices ||
      old.values != values ||
      old.position != position ||
      old.color != color;
}
