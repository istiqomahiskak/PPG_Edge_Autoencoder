import 'dart:math' as math;
import 'dart:typed_data';

class PPGBuffer {
  // =====================================
  // CONFIGURATION
  // =====================================

  static const int sampleRate = 125;
  static const int windowSeconds = 5;
  static const int samplesPerPacket = 125;

  static const int capacity = sampleRate * windowSeconds;

  // =====================================
  // BUFFER AND TIMELINE STATE
  // =====================================

  final List<double> _samples = [];

  int? _lastSequence;

  int _missingWindows = 0;

  int _totalTimelineSamples = 0;

  // =====================================
  // BUFFER INFORMATION
  // =====================================

  int get length => _samples.length;

  bool get isFull => length == capacity;

  int? get lastSequence => _lastSequence;

  int get missingWindows => _missingWindows;

  int get totalTimelineSamples => _totalTimelineSamples;

  int get missingSamples => _missingWindows * samplesPerPacket;

  int get invalidSamples => _samples.where((value) => !value.isFinite).length;

  int get validSamples => length - invalidSamples;

  double get durationSeconds => length / sampleRate;

  // =====================================
  // APPEND PPG WINDOW
  // =====================================

  void append(Float32List samples, {int? sequence}) {
    // 1. Validate reconstructed window
    if (samples.length != samplesPerPacket) {
      throw ArgumentError('Invalid PPG window: ${samples.length}');
    }

    if (samples.any((value) => !value.isFinite)) {
      throw ArgumentError('Non-finite reconstructed PPG samples');
    }

    // 2. Sequence validation
    if (sequence != null) {
      final previous = _lastSequence;

      if (previous != null) {
        final delta = (sequence - previous) & 0xFFFFFFFF;

        // Reject duplicate or old sequence
        if (delta == 0 || delta >= 0x80000000) {
          return;
        }

        // 3. Detect missing windows
        if (delta > 1) {
          final missing = delta - 1;

          _missingWindows += missing;

          _totalTimelineSamples += missing * samplesPerPacket;

          _appendMissingWindows(missing);
        }
      }

      _lastSequence = sequence;
    }

    // 4. Add valid reconstructed samples
    _samples.addAll(samples);

    _totalTimelineSamples += samples.length;

    // 5. Maintain rolling buffer capacity
    _trimBuffer();
  }

  // =====================================
  // MISSING WINDOW INSERTION
  // =====================================

  void _appendMissingWindows(int count) {
    final requestedSamples = count * samplesPerPacket;

    // Prevent excessive memory allocation
    final paddingSamples = math.min(requestedSamples, capacity);

    if (requestedSamples >= capacity) {
      _samples.clear();
    }

    _samples.addAll(List<double>.filled(paddingSamples, double.nan));

    _trimBuffer();
  }

  // =====================================
  // MAINTAIN BUFFER CAPACITY
  // =====================================

  void _trimBuffer() {
    final overflow = _samples.length - capacity;

    if (overflow > 0) {
      _samples.removeRange(0, overflow);
    }
  }

  // =====================================
  // BUFFER SNAPSHOT
  // =====================================

  Float32List snapshot() {
    return Float32List.fromList(_samples);
  }

  // =====================================
  // RESET BUFFER
  // =====================================

  void clear() {
    _samples.clear();

    _lastSequence = null;

    _missingWindows = 0;

    _totalTimelineSamples = 0;
  }
}
