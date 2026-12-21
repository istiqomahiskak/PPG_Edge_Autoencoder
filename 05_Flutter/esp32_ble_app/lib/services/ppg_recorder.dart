import 'dart:typed_data';

// =====================================
// RECORDING STATE
// =====================================

enum PPGRecordingState { idle, recording, completed }

// =====================================
// DATA SOURCE
// =====================================

enum PPGDataSource { simulation, realSensor }

// =====================================
// RECORDED PPG WINDOW
// =====================================

class PPGRecordedWindow {
  PPGRecordedWindow({
    required this.sequence,
    required this.startSampleIndex,
    required this.receivedAt,
    required Float32List samples,
  }) : _samples = Float32List.fromList(samples);

  final int sequence;

  final int startSampleIndex;

  final DateTime receivedAt;

  final Float32List _samples;

  Float32List get samples => Float32List.fromList(_samples);

  int get sampleCount => _samples.length;
}

// =====================================
// RECORDING SERVICE
// =====================================

class PPGRecorder {
  // =====================================
  // CONFIGURATION
  // =====================================

  static const int sampleRate = 125;

  static const int samplesPerWindow = 125;

  // Temporary limit for in-memory testing
  static const int maxWindows = 3600;

  // =====================================
  // RECORDING STATE
  // =====================================

  PPGRecordingState _state = PPGRecordingState.idle;

  PPGDataSource _source = PPGDataSource.simulation;

  DateTime? _startedAt;

  DateTime? _stoppedAt;

  int? _firstSequence;

  int? _lastSequence;

  // =====================================
  // RECORDING DATA
  // =====================================

  final List<PPGRecordedWindow> _windows = [];

  int _validSamples = 0;

  int _missingWindows = 0;

  int _duplicateWindows = 0;

  int _oldWindows = 0;

  // =====================================
  // STATE INFORMATION
  // =====================================

  PPGRecordingState get state => _state;

  bool get isRecording => _state == PPGRecordingState.recording;

  PPGDataSource get source => _source;

  DateTime? get startedAt => _startedAt;

  DateTime? get stoppedAt => _stoppedAt;

  int? get firstSequence => _firstSequence;

  int? get lastSequence => _lastSequence;

  // =====================================
  // RECORDING STATISTICS
  // =====================================

  int get recordedWindows => _windows.length;

  int get validSamples => _validSamples;

  int get missingWindows => _missingWindows;

  int get duplicateWindows => _duplicateWindows;

  int get oldWindows => _oldWindows;

  int get missingSamples => _missingWindows * samplesPerWindow;

  int get totalTimelineSamples => validSamples + missingSamples;

  double get durationSeconds => totalTimelineSamples / sampleRate;

  double get validDurationSeconds => validSamples / sampleRate;

  double get missingRate {
    final totalWindows = recordedWindows + missingWindows;

    if (totalWindows == 0) return 0.0;

    return missingWindows / totalWindows * 100;
  }

  List<PPGRecordedWindow> get windows =>
      List<PPGRecordedWindow>.unmodifiable(_windows);

  // =====================================
  // START RECORDING
  // =====================================

  void start({PPGDataSource source = PPGDataSource.simulation}) {
    if (_state != PPGRecordingState.idle) {
      throw StateError('Recorder must be idle before starting');
    }

    reset();

    _source = source;

    _startedAt = DateTime.now().toUtc();

    _state = PPGRecordingState.recording;
  }

  // =====================================
  // APPEND RECONSTRUCTED WINDOW
  // =====================================

  bool appendWindow({
    required int sequence,
    required Float32List samples,
    DateTime? receivedAt,
  }) {
    // Ignore data outside recording session
    if (!isRecording) return false;

    // Validate sequence number
    if (sequence < 0 || sequence > 0xFFFFFFFF) {
      throw ArgumentError('Invalid sequence number: $sequence');
    }

    // Validate window size
    if (samples.length != samplesPerWindow) {
      throw ArgumentError('Invalid window size: ${samples.length}');
    }

    // Validate reconstructed samples
    if (samples.any((value) => !value.isFinite)) {
      throw ArgumentError('Invalid reconstructed PPG samples');
    }

    int missing = 0;

    final previous = _lastSequence;

    if (previous != null) {
      final delta = (sequence - previous) & 0xFFFFFFFF;

      // Duplicate window
      if (delta == 0) {
        _duplicateWindows++;
        return false;
      }

      // Old or out-of-order window
      if (delta >= 0x80000000) {
        _oldWindows++;
        return false;
      }

      // Missing windows
      missing = delta - 1;
    }

    // Protect memory during preliminary testing
    if (_windows.length >= maxWindows) {
      throw StateError('Recording memory limit reached');
    }

    _firstSequence ??= sequence;

    _missingWindows += missing;

    // Preserve sample positions across gaps
    final startIndex = totalTimelineSamples;

    // Store independent copy of decoder output
    final window = PPGRecordedWindow(
      sequence: sequence,
      startSampleIndex: startIndex,
      receivedAt: (receivedAt ?? DateTime.now()).toUtc(),
      samples: samples,
    );

    _windows.add(window);

    _validSamples += samples.length;

    _lastSequence = sequence;

    return true;
  }

  // =====================================
  // STOP RECORDING
  // =====================================

  void stop() {
    if (!isRecording) return;

    _stoppedAt = DateTime.now().toUtc();

    _state = PPGRecordingState.completed;
  }

  // =====================================
  // RESET RECORDING
  // =====================================

  void reset() {
    if (isRecording) {
      throw StateError('Stop recording before resetting');
    }

    _windows.clear();

    _validSamples = 0;

    _missingWindows = 0;

    _duplicateWindows = 0;

    _oldWindows = 0;

    _firstSequence = null;

    _lastSequence = null;

    _startedAt = null;

    _stoppedAt = null;

    _source = PPGDataSource.simulation;

    _state = PPGRecordingState.idle;
  }
}
