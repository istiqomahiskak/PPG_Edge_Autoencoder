import 'dart:typed_data';

/// Contiguous PPG context; never interpolate over missing BLE windows.
class ECGInferenceBuffer {
  static const windowSize = 1024;
  static const hopSize = 125;
  final List<double> _samples = [];
  int? _lastSequence;
  int get length => _samples.length;
  bool get ready => length == windowSize;

  void clear() {
    _samples.clear();
    _lastSequence = null;
  }

  /// Returns true if continuity was lost and context had to be reset.
  bool append(List<double> samples, {required int sequence}) {
    if (samples.length != hopSize || samples.any((x) => !x.isFinite)) {
      clear();
      return true;
    }
    final previous = _lastSequence;
    final gap = previous != null && ((sequence - previous) & 0xffffffff) != 1;
    if (gap) clear();
    _lastSequence = sequence;
    _samples.addAll(samples);
    if (length > windowSize) {
      _samples.removeRange(0, length - windowSize);
    }
    return gap;
  }

  Float32List snapshot() {
    if (!ready) throw StateError('ECG context not ready');
    return Float32List.fromList(_samples);
  }
}
