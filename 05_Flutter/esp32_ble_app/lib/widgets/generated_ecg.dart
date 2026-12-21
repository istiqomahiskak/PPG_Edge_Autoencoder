import 'dart:math' as math;
import 'dart:collection';
import 'package:flutter/scheduler.dart';
import 'package:flutter/cupertino.dart';

class GeneratedECG extends StatefulWidget {
  const GeneratedECG({super.key, required this.samples, required this.status,
    required this.totalTimelineSamples});
  final ValueNotifier<List<double>> samples;
  final String status;
  final int Function() totalTimelineSamples;

  @override
  State<GeneratedECG> createState() => _GeneratedECGState();
}

class _GeneratedECGState extends State<GeneratedECG>
    with SingleTickerProviderStateMixin {
  static const int _capacity = 625;
  static const double _rate = 125;
  final Queue<double> _pending = Queue<double>();
  final List<double> _visible = [];
  final _ECGRepaintNotifier _repaint = _ECGRepaintNotifier();
  late final Ticker _ticker;
  Duration? _lastTick;
  int _seen = 0;
  double _fraction = 0;
  double _warmup = 0.15;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
    widget.samples.addListener(_onSamples);
    _onSamples();
    _ticker.start();
  }

  @override
  void didUpdateWidget(covariant GeneratedECG oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.samples != widget.samples) {
      oldWidget.samples.removeListener(_onSamples);
      _reset();
      widget.samples.addListener(_onSamples);
      _onSamples();
    }
  }

  void _reset() {
    _pending.clear();
    _visible.clear();
    _seen = 0;
    _fraction = 0;
    _warmup = 0.15;
  }

  void _onSamples() {
    final values = widget.samples.value;
    final total = widget.totalTimelineSamples();
    if (values.isEmpty || total < _seen) {
      _reset();
      _repaint.repaint();
      if (values.isEmpty) return;
    }
    final delta = total - _seen;
    if (delta <= 0) return;
    // A missing snapshot or large gap must not join unrelated segments.
    if (delta > values.length || _pending.length + delta > 375) {
      _pending.clear();
      _visible.clear();
      _fraction = 0;
      _warmup = 0.15;
      _pending.addAll(values.skip(math.max(0, values.length - 125)));
    } else {
      _pending.addAll(values.skip(values.length - delta));
    }
    _seen = total;
    _repaint.repaint();
  }

  void _onTick(Duration elapsed) {
    final previous = _lastTick;
    _lastTick = elapsed;
    if (previous == null || _pending.isEmpty) return;
    final dt = math.min(0.1, (elapsed - previous).inMicroseconds / 1e6);
    if (_warmup > 0) {
      _warmup -= dt;
      return;
    }
    _fraction += dt * _rate;
    while (_fraction >= 1 && _pending.isNotEmpty) {
      _visible.add(_pending.removeFirst());
      if (_visible.length > _capacity) _visible.removeAt(0);
      _fraction -= 1;
    }
    if (_pending.isEmpty) _fraction = 0;
    _repaint.repaint();
  }

  @override
  void dispose() {
    widget.samples.removeListener(_onSamples);
    _ticker.dispose();
    _repaint.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF142B48),
        border: Border.all(color: const Color(0xFF29415F)),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('AI-Generated ECG', style: TextStyle(
          color: Color(0xFFF1F5FF), fontSize: 18, fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        const Text('Estimated from PPG · 125 Hz · Normalized amplitude (a.u.)',
          style: TextStyle(color: Color(0xFFB0C4DE), fontSize: 12)),
        const SizedBox(height: 6),
        Text(widget.status, style: const TextStyle(color: Color(0xFF60A5FA), fontSize: 12)),
        const SizedBox(height: 8),
        SizedBox(
          height: 120,
          child: RepaintBoundary(
            child: CustomPaint(painter: _ECGPainter(this)),
          ),
        ),
        const Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text('−5 s', style: TextStyle(color: Color(0xFFB0C4DE), fontSize: 11)),
          Text('−2.5 s', style: TextStyle(color: Color(0xFFB0C4DE), fontSize: 11)),
          Text('Latest', style: TextStyle(color: Color(0xFFB0C4DE), fontSize: 11)),
        ]),
        const SizedBox(height: 6),
        const Text('Research estimate · Not a measured or diagnostic ECG',
          style: TextStyle(color: Color(0xFFB0C4DE), fontSize: 11)),
      ]),
    );
  }
}

class _ECGRepaintNotifier extends ChangeNotifier {
  void repaint() => notifyListeners();
}

class _ECGPainter extends CustomPainter {
  _ECGPainter(this.state) : super(repaint: state._repaint);
  final _GeneratedECGState state;
  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()..color = const Color(0xFF29415F)..strokeWidth = 1;
    for (int i = 0; i <= 10; i++) {
      final x = size.width * i / 10;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), grid);
    }
    for (int i = 0; i <= 4; i++) {
      final y = size.height * i / 4;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    final samples = state._visible;
    final finite = samples.where((v) => v.isFinite).toList();
    if (finite.isEmpty) return;
    // Original dynamic min-max scaling (7.14 live).
    final low = finite.reduce(math.min);
    final high = finite.reduce(math.max);
    final range = math.max(high - low, 0.01);
    final center = (high + low) / 2;
    final path = Path();
    bool started = false;
    for (int i = 0; i < samples.length; i++) {
      final v = samples[i];
      if (!v.isFinite) { started = false; continue; }
      final x = (625 - samples.length + i - state._fraction) * size.width / 624;
      final y = size.height * (0.5 - 0.8 * (v - center) / range);
      if (started) { path.lineTo(x, y); } else { path.moveTo(x, y); }
      started = true;
    }
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.drawPath(path, Paint()..color = const Color(0xFF34D399)
      ..strokeWidth = 1.6..style = PaintingStyle.stroke);
    canvas.restore();
  }
  @override
  bool shouldRepaint(covariant _ECGPainter oldDelegate) =>
      oldDelegate.state != state;
}
