/// Five-second display buffer, with explicit gaps for missed predictions.
class ECGBuffer {
  static const capacity = 625;
  static const hopSize = 125;
  final List<double> _samples = [];
  int? _lastSequence;
  int _totalTimelineSamples = 0;
  int get totalTimelineSamples => _totalTimelineSamples;

  void clear() {
    _samples.clear();
    _lastSequence = null;
    _totalTimelineSamples = 0;
  }

  void append(List<double> samples, {required int sequence}) {
    if (samples.length != hopSize || samples.any((x) => !x.isFinite)) {
      throw ArgumentError('Expected 125 finite ECG samples');
    }
    final previous = _lastSequence;
    if (previous != null) {
      final delta = (sequence - previous) & 0xffffffff;
      if (delta == 0 || delta >= 0x80000000) return;
      final missing = delta - 1;
      _totalTimelineSamples += missing * hopSize;
      if (missing >= capacity ~/ hopSize) {
        _samples.clear();
      } else {
        _samples.addAll(List<double>.filled(missing * hopSize, double.nan));
      }
    }
    _lastSequence = sequence;
    _samples.addAll(samples);
    _totalTimelineSamples += hopSize;
    if (_samples.length > capacity) {
      _samples.removeRange(0, _samples.length - capacity);
    }
  }

  List<double> snapshot() => List<double>.unmodifiable(_samples);
}
