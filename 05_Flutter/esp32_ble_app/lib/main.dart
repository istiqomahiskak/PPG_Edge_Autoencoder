import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import 'config/ble_config.dart';
import 'services/ppg_mode_controller.dart';
import 'widgets/ppg_source_selector.dart';
import 'services/ppg_packet.dart';
import 'services/ppg_statistics.dart';
import 'services/ppg_decoder.dart';
import 'services/ecg_generator.dart';
import 'services/ecg_inference_buffer.dart';
import 'services/ecg_buffer.dart';
import 'services/ecg_recording.dart';
import 'widgets/generated_ecg.dart';
import 'services/ppg_buffer.dart';
import 'widgets/reconstructed_ppg.dart';
import 'services/ppg_recorder.dart';
import 'services/ppg_storage.dart';
import 'services/ppg_storage_reader.dart';
import 'services/ppg_storage_verifier.dart';
import 'screens/ppg_records_screen.dart';
import 'services/ppg_recording_catalog.dart';
import 'widgets/pulsewear_brand.dart';

const navy = Color(0xFF0B192C);
const foreground = Color(0xFFF1F5FF);
const surface = Color(0xFF142B48);
const accent = Color(0xFF60A5FA);
const actionBlue = Color(0xFF2563EB);
const muted = Color(0xFFB0C4DE);
const border = Color(0xFF29415F);
const background = navy;
const windowSeconds = 5.0;

String bleDeviceName(ScanResult result) {
  final name = result.advertisementData.advName;
  return name.isEmpty ? result.device.remoteId.str : name;
}

int? decodeHeartRate(List<int> bytes) {
  if (bytes.length < 2) return null;
  final isUint16 = (bytes[0] & 0x01) != 0;
  if (!isUint16) return bytes[1];
  if (bytes.length < 3) return null;
  return bytes[1] | (bytes[2] << 8);
}

// Persistent decoder instance
final PPGDecoder ppgDecoder = PPGDecoder();
final ECGGenerator ecgGenerator = ECGGenerator();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  try {
    await ppgDecoder.initialize();

    debugPrint('[SYSTEM] Decoder ready: ${ppgDecoder.isReady}');
  } catch (error) {
    debugPrint('[SYSTEM] Decoder initialization failed: $error');
  }

  try {
    await ecgGenerator.initialize();
    await ecgGenerator.smokeTest();
  } catch (error) {
    debugPrint('[ECG TEST] FAIL: $error');
  }

  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return const CupertinoApp(
      title: 'PulseWear AI',
      debugShowCheckedModeBanner: false,
      theme: CupertinoThemeData(
        brightness: Brightness.dark,
        primaryColor: accent,
        primaryContrastingColor: foreground,
        barBackgroundColor: surface,
        scaffoldBackgroundColor: background,
      ),
      home: MonitorScreen(),
    );
  }
}

class MonitorScreen extends StatefulWidget {
  const MonitorScreen({super.key});

  @override
  State<MonitorScreen> createState() => _MonitorScreenState();
}

class _MonitorScreenState extends State<MonitorScreen> {
  final PPGBuffer _ppgBuffer = PPGBuffer();
  final ECGInferenceBuffer _ecgInput = ECGInferenceBuffer();
  final ECGBuffer _ecgOutput = ECGBuffer();
  final ECGRecording _ecgRecording = ECGRecording();
  final ValueNotifier<List<double>> _ecgSamples = ValueNotifier(<double>[]);
  int _ecgGeneration = 0;
  String _ecgStatus = 'Connect BLE to collect PPG';

  void _resetECG() {
    _ecgGeneration++;
    _ecgInput.clear();
    _ecgOutput.clear();
    _ecgSamples.value = <double>[];
    _ecgStatus = 'Collecting PPG context (0/1024)';
  }

  Future<void> _processECG(
    List<double> ppg,
    int sequence, {
    int? recordingGeneration,
  }) async {
    if (!mounted || !_modeController.ready) return;
    final gap = _ecgInput.append(ppg, sequence: sequence);
    if (gap) {
      _ecgGeneration++;
      _ecgOutput.clear();
      _ecgSamples.value = <double>[];
      debugPrint('[ECG BUFFER] Discontinuity: rebuilding context');
    }
    if (!ecgGenerator.isReady) {
      setState(() => _ecgStatus = 'ECG model unavailable');
      return;
    }
    if (!_ecgInput.ready) {
      setState(
        () => _ecgStatus = 'Collecting PPG context (${_ecgInput.length}/1024)',
      );
      debugPrint('[ECG BUFFER] ${_ecgInput.length}/1024');
      return;
    }
    if (ecgGenerator.isBusy) {
      setState(() => _ecgStatus = 'ECG inference busy; window skipped');
      debugPrint('[ECG] Busy; skipped sequence $sequence');
      return;
    }
    final generation = _ecgGeneration;
    final input = _ecgInput.snapshot();
    try {
      final prediction = await ecgGenerator.generate(input);
      if (!mounted || generation != _ecgGeneration || !_modeController.ready) {
        return;
      }
      final hop = prediction.sublist(
        ECGGenerator.windowSize - ECGGenerator.hopSize,
      );

      // Store only ECG corresponding to a PPG window accepted by this session.
      // In-flight predictions from a previous/stopped session are not saved.
      if (recordingGeneration != null &&
          recordingGeneration == _recordingGeneration &&
          _ppgRecorder.isRecording) {
        try {
          _ecgRecording.append(sequence, hop);
          debugPrint('[ECG RECORDING] Seq: $sequence | Samples: ${hop.length}');
        } catch (error) {
          debugPrint('[ECG RECORDING ERROR] $error');
        }
      }

      _ecgOutput.append(hop, sequence: sequence);
      _ecgSamples.value = _ecgOutput.snapshot();
      final ms = ecgGenerator.lastInferenceTimeMs.toStringAsFixed(3);
      setState(() => _ecgStatus = 'Streaming · $ms ms inference');
      debugPrint(
        '[ECG LIVE] Seq: $sequence | Input: ${input.length} | Output: ${hop.length} | Inference: $ms ms',
      );
    } catch (error) {
      if (!mounted || generation != _ecgGeneration) return;
      setState(() => _ecgStatus = 'ECG inference failed; awaiting next window');
      debugPrint('[ECG LIVE ERROR] $error');
    }
  }

  final PPGModeController _modeController = PPGModeController();
  int _waveformGeneration = 0;
  PPGMode? _lastConfirmedMode;
  bool _wasModeReady = false;

  void _onModeChanged() {
    if (!mounted) return;
    final ready = _modeController.ready;
    final mode = _modeController.activeMode;
    if (!ready || !_wasModeReady || mode != _lastConfirmedMode) {
      _ppgConnectionGeneration++;
      _waveformGeneration++;
      _ppgStatistics.reset();
      _ppgBuffer.clear();
      _resetECG();
      _ppgSamples.value = <double>[];
      _heartRateTimeout?.cancel();
      _heartRate = null;
      _fingerPresent = null;
    }
    _wasModeReady = ready;
    _lastConfirmedMode = mode;
    setState(() {});
    if (!ready && _ppgRecorder.isRecording) {
      unawaited(_autoStopRecording(reason: 'PPG source changed or uncertain'));
    }
  }

  bool get _canSwitchMode =>
      _deviceName != null &&
      !_connectingDevice &&
      !_disconnecting &&
      !_isSavingRecording &&
      _ppgRecorder.state == PPGRecordingState.idle;

  Future<void> _switchMode(PPGMode mode) async {
    if (!_canSwitchMode || !_modeController.ready) return;
    await _modeController.switchTo(mode);
  }

  final PPGRecorder _ppgRecorder = PPGRecorder();
  final PPGStorage _ppgStorage = PPGStorage();

  final PPGRecordingCatalog _recordingCatalog = PPGRecordingCatalog();

  int _savedRecordingCount = 0;

  final PPGStorageReader _ppgStorageReader = PPGStorageReader();
  final PPGStorageVerifier _ppgStorageVerifier = PPGStorageVerifier();

  bool _isSavingRecording = false;
  PPGSavedRecording? _pendingSavedRecording;

  int _recordingGeneration = 0;
  // =====================================
  // RECORDING CAPACITY CONFIGURATION
  // =====================================

  static const bool _testRecordingCapacity = false;

  static const int _testMaxRecordingWindows = 10;

  int get _recordingWindowLimit => _testRecordingCapacity
      ? _testMaxRecordingWindows
      : PPGRecorder.maxWindows;

  final ValueNotifier<List<double>> _ppgSamples = ValueNotifier<List<double>>(
    <double>[],
  );
  int _ppgConnectionGeneration = 0;
  bool _decoderBusy = false;
  int _decoderDropped = 0;
  final PPGStatistics _ppgStatistics = PPGStatistics();
  final _elapsed = ValueNotifier<double>(0);
  final _clock = Stopwatch();
  Timer? _timer;
  BluetoothDevice? _device;
  String? _deviceName;
  int? _heartRate;

  // Compressed PPG subscription
  StreamSubscription<List<int>>? _ppgSubscription;

  // PPG reception counters
  int _ppgReceivedPackets = 0;
  int _ppgInvalidLength = 0;
  int _ppgCRCFailed = 0;

  bool? _fingerPresent;
  Timer? _heartRateTimeout;
  bool _connectingDevice = false;
  bool _disconnecting = false;
  StreamSubscription<BluetoothConnectionState>? _connectionSubscription;
  StreamSubscription<List<int>>? _heartRateSubscription;

  double get _signalTime =>
      windowSeconds +
      _clock.elapsedMicroseconds / Duration.microsecondsPerSecond;

  @override
  void initState() {
    super.initState();
    _modeController.addListener(_onModeChanged);
    _clock.start();
    _startPreview();

    unawaited(_refreshRecordingCount());
  }

  void _startPreview() {
    _timer?.cancel();
    _elapsed.value = _signalTime - windowSeconds;
    _timer = Timer.periodic(const Duration(milliseconds: 50), (_) {
      _elapsed.value = _signalTime - windowSeconds;
    });
  }

  @override
  void dispose() {
    _modeController.removeListener(_onModeChanged);
    _modeController.dispose();
    _timer?.cancel();
    _clock.stop();
    _elapsed.dispose();
    _ecgGeneration++;
    _ecgSamples.dispose();
    _ppgSamples.dispose();
    _cancelBleSubscriptions();
    final device = _device;
    if (device != null) {
      unawaited(device.disconnect().catchError((Object _) {}));
    }
    super.dispose();
  }

  Future<void> _chooseDevice() async {
    _timer?.cancel();
    await Navigator.of(context).push<void>(
      CupertinoPageRoute<void>(
        builder: (_) => BluetoothScreen(connect: _connect),
      ),
    );
    if (mounted) _startPreview();
  }

  Future<void> _onPPGReceived(List<int> bytes) async {
    if (!_modeController.ready || _connectingDevice || _disconnecting) return;
    // 1. Verify packet length
    if (bytes.length != PPGPacket.packetSize) {
      _ppgInvalidLength++;

      debugPrint('[PPG RX] Invalid length: ${bytes.length}');

      return;
    }

    try {
      // 2. Parse binary packet
      final packet = PPGPacket.fromBytes(bytes);

      // 3. Validate CRC32
      if (!packet.isCRCValid) {
        _ppgCRCFailed++;

        debugPrint(
          '[PPG CRC ERROR] '
          'Seq: ${packet.sequence} | '
          'CRC failed: $_ppgCRCFailed',
        );

        return;
      }

      // 4. Update sequence statistics
      final accepted = _ppgStatistics.update(packet.sequence);

      // Reject duplicate or old packets
      if (!accepted) {
        debugPrint(
          '[PPG SEQUENCE ERROR] '
          'Seq: ${packet.sequence} | '
          'Duplicate: ${_ppgStatistics.duplicatePackets} | '
          'Old: ${_ppgStatistics.oldPackets}',
        );

        return;
      }

      // 5. Accept valid packet
      _ppgReceivedPackets++;

      debugPrint(
        '[PPG RX] '
        'Count: $_ppgReceivedPackets | '
        'Size: ${bytes.length} B | '
        'Invalid length: $_ppgInvalidLength | '
        'CRC failed: $_ppgCRCFailed',
      );

      // 6. Display parsed packet
      debugPrint(
        '[PPG PARSED] '
        'Seq: ${packet.sequence} | '
        'Mean: ${packet.mean.toStringAsFixed(4)} | '
        'Std: ${packet.stdDev.toStringAsFixed(4)}',
      );

      debugPrint('Latent: ${packet.latent.join(' ')}');

      // =====================================
      // LATENT DEQUANTIZATION
      // =====================================

      final dequantizedLatent = PPGDecoder.dequantize(packet.latent);

      debugPrint(
        '[DEQUANTIZATION] '
        'Input: ${packet.latent.length} INT8 | '
        'Output: ${dequantizedLatent.length} Float32',
      );

      debugPrint(
        '[DEQUANTIZED] '
        '${dequantizedLatent.map((value) => value.toStringAsFixed(7)).join(' ')}',
      );

      // =====================================
      // MOBILE DECODER INFERENCE
      // =====================================

      // =====================================
      // ASYNCHRONOUS DECODER INFERENCE
      // =====================================

      if (!ppgDecoder.isReady) {
        debugPrint('[DECODER] Model is not ready');
      } else if (_decoderBusy) {
        _decoderDropped++;

        debugPrint(
          '[DECODER] Busy | '
          'Dropped: $_decoderDropped',
        );
      } else {
        _decoderBusy = true;

        // Remember the current connection
        final activeDevice = _device;
        final connectionGeneration = _ppgConnectionGeneration;

        try {
          final recordingGeneration = _recordingGeneration;

          final wasRecording = _ppgRecorder.isRecording;

          final packetReceivedAt = DateTime.now().toUtc();

          final reconstructedPPG = await ppgDecoder.decode(
            dequantizedLatent,
            mean: packet.mean,
            stdDev: packet.stdDev,
          );

          if (!mounted ||
              _device != activeDevice ||
              connectionGeneration != _ppgConnectionGeneration) {
            return;
          }

          // =====================================
          // RECORD RECONSTRUCTED PPG
          // =====================================

          int? acceptedRecordingGeneration;
          if (wasRecording &&
              _ppgRecorder.isRecording &&
              recordingGeneration == _recordingGeneration) {
            try {
              final accepted = _ppgRecorder.appendWindow(
                sequence: packet.sequence,
                samples: reconstructedPPG,
                receivedAt: packetReceivedAt,
              );

              if (accepted) {
                acceptedRecordingGeneration = recordingGeneration;
                debugPrint(
                  '[PPG RECORDING] '
                  'Seq: ${packet.sequence} | '
                  'Windows: ${_ppgRecorder.recordedWindows} | '
                  'Valid: ${_ppgRecorder.validSamples} | '
                  'Missing: ${_ppgRecorder.missingWindows} | '
                  'Duration: '
                  '${_ppgRecorder.durationSeconds.toStringAsFixed(2)} s',
                );
                _checkRecordingCapacity();
              }
            } catch (error) {
              debugPrint('[PPG RECORDING ERROR] $error');
            }
          }

          // =====================================
          // RECONSTRUCTED PPG BUFFER
          // =====================================

          _ppgBuffer.append(reconstructedPPG, sequence: packet.sequence);
          _ppgSamples.value = _ppgBuffer.snapshot();
          unawaited(
            _processECG(
              reconstructedPPG,
              packet.sequence,
              recordingGeneration: acceptedRecordingGeneration,
            ),
          );

          debugPrint(
            '[PPG TIMELINE] '
            'Seq: ${packet.sequence} | '
            'Total: ${_ppgBuffer.totalTimelineSamples} | '
            'Valid: ${_ppgBuffer.validSamples} | '
            'Invalid: ${_ppgBuffer.invalidSamples} | '
            'Missing windows: ${_ppgBuffer.missingWindows}',
          );

          debugPrint(
            '[PPG BUFFER] '
            'Samples: ${_ppgBuffer.length}/${PPGBuffer.capacity} | '
            'Duration: '
            '${_ppgBuffer.durationSeconds.toStringAsFixed(2)} s | '
            'Full: ${_ppgBuffer.isFull}',
          );

          debugPrint(
            '[ASYNC DECODER] '
            'Seq: ${packet.sequence} | '
            'Time: '
            '${ppgDecoder.lastInferenceTimeMs.toStringAsFixed(3)} ms | '
            'Output: ${reconstructedPPG.length} samples',
          );

          debugPrint(
            '[RECONSTRUCTED PPG] '
            '${reconstructedPPG.take(10).map((value) => value.toStringAsFixed(3)).join(' ')}',
          );

          final minimum = reconstructedPPG.reduce((a, b) => a < b ? a : b);

          final maximum = reconstructedPPG.reduce((a, b) => a > b ? a : b);

          debugPrint(
            '[PPG RANGE] '
            'Min: ${minimum.toStringAsFixed(3)} | '
            'Max: ${maximum.toStringAsFixed(3)}',
          );

          debugPrint(
            '[DECODER STATS] '
            'Dropped: $_decoderDropped',
          );
        } catch (error) {
          debugPrint('[DECODER ERROR] $error');
        } finally {
          _decoderBusy = false;
        }
      }

      debugPrint('[PPG CRC] CRC: OK');

      // 7. Display packet statistics
      debugPrint(
        '[PPG STATS] '
        'RX: ${_ppgStatistics.receivedPackets} | '
        'Missing: ${_ppgStatistics.missingPackets} | '
        'Duplicate: ${_ppgStatistics.duplicatePackets} | '
        'Old: ${_ppgStatistics.oldPackets} | '
        'Loss: ${_ppgStatistics.packetLossRate.toStringAsFixed(2)}%',
      );
    } on FormatException catch (error) {
      debugPrint('[PPG PARSER ERROR] $error');
    }
  }

  Future<void> _connect(ScanResult result) async {
    if (_isSavingRecording || _ppgRecorder.state != PPGRecordingState.idle) {
      throw StateError(
        'Finish saving the previous recording '
        'before connecting to another device.',
      );
    }
    if (_connectingDevice || _device != null) {
      throw StateError('A Bluetooth connection is already active or pending.');
    }
    final device = result.device;
    setState(() {
      _connectingDevice = true;
      _device = device;
    });

    try {
      await device.connect(
        license: License.nonprofit,
        timeout: const Duration(seconds: 15),
      );
      if (!mounted) {
        await device.disconnect();
        return;
      }

      _connectionSubscription = device.connectionState.listen((state) {
        if (state == BluetoothConnectionState.disconnected &&
            mounted &&
            _device == device) {
          _clearConnection();
        }
      });

      final services = await device.discoverServices();
      final service = services.firstWhere(
        (item) => item.uuid == heartRateServiceId,
        orElse: () => throw StateError('Heart Rate service 180D is missing.'),
      );
      final measurement = service.characteristics.firstWhere(
        (item) => item.uuid == heartRateMeasurementId && item.properties.notify,
        orElse: () =>
            throw StateError('Heart Rate notifications are unavailable.'),
      );
      if (!mounted || _device != device) {
        throw StateError('The device disconnected during setup.');
      }

      _heartRateSubscription = measurement.onValueReceived.listen((bytes) {
        final bpm = decodeHeartRate(bytes);
        if (!mounted ||
            _device != device ||
            bpm == null ||
            !_modeController.ready)
          return;

        final supportsContact = (bytes[0] & 0x04) != 0;
        final fingerPresent = (bytes[0] & 0x02) != 0;
        _heartRateTimeout?.cancel();
        setState(() {
          _fingerPresent = supportsContact ? fingerPresent : null;
          _heartRate = (supportsContact && !fingerPresent) || bpm == 0
              ? null
              : bpm;
        });
        _heartRateTimeout = Timer(const Duration(seconds: 4), () {
          if (mounted && _device == device) {
            setState(() {
              _fingerPresent = null;
              _heartRate = null;
            });
          }
        });
      });
      await measurement.setNotifyValue(true);

      if (!mounted || _device != device || !device.isConnected) {
        throw StateError('The device disconnected during setup.');
      }

      // =====================================
      // COMPRESSED PPG SERVICE DISCOVERY
      // =====================================

      final ppgService = services.firstWhere(
        (item) => item.uuid == ppgServiceId,
        orElse: () => throw StateError('Compressed PPG service is missing.'),
      );

      final ppgMeasurement = ppgService.characteristics.firstWhere(
        (item) => item.uuid == ppgMeasurementId && item.properties.notify,
        orElse: () => throw StateError('PPG notifications are unavailable.'),
      );

      final modeCharacteristic = ppgService.characteristics.firstWhere(
        (item) =>
            item.uuid == ppgModeCharacteristicId &&
            item.properties.read &&
            item.properties.write &&
            item.properties.notify,
        orElse: () => throw StateError(
          'PPG mode characteristic is missing. Update ESP32 firmware.',
        ),
      );
      await _modeController.attach(modeCharacteristic);
      if (!mounted || _device != device || !device.isConnected) {
        throw StateError('Device disconnected during mode setup.');
      }

      // Reset counters for new connection
      _ppgReceivedPackets = 0;
      _ppgInvalidLength = 0;
      _ppgCRCFailed = 0;

      _ppgConnectionGeneration++;
      _ppgStatistics.reset();
      _ppgBuffer.clear();
      _resetECG();
      _ppgSamples.value = <double>[];
      _decoderDropped = 0;

      // =====================================
      // COMPRESSED PPG SUBSCRIPTION
      // =====================================

      _ppgSubscription = ppgMeasurement.onValueReceived.listen((bytes) {
        if (!mounted || _device != device) {
          return;
        }

        unawaited(_onPPGReceived(bytes));
      });

      await ppgMeasurement.setNotifyValue(true);

      if (!mounted || _device != device || !device.isConnected) {
        throw StateError('Device disconnected during PPG setup.');
      }

      debugPrint('PPG notification enabled');

      setState(() => _deviceName = bleDeviceName(result));
    } catch (_) {
      if (mounted && _device == device) _clearConnection();
      await device.disconnect().catchError((Object _) {});
      rethrow;
    } finally {
      if (mounted) setState(() => _connectingDevice = false);
    }
  }

  void _cancelBleSubscriptions() {
    // Compressed PPG
    unawaited(_ppgSubscription?.cancel());
    _ppgSubscription = null;

    // Heart Rate
    _heartRateTimeout?.cancel();
    _heartRateTimeout = null;

    unawaited(_heartRateSubscription?.cancel());
    _heartRateSubscription = null;

    // BLE Connection
    unawaited(_connectionSubscription?.cancel());
    _connectionSubscription = null;
  }

  void _clearConnection() {
    _ppgConnectionGeneration++;
    final wasRecording = _ppgRecorder.isRecording;

    debugPrint(
      '[BLE DISCONNECTED] '
      'Recording active: $wasRecording',
    );
    _modeController.detach();
    _cancelBleSubscriptions();
    _ppgBuffer.clear();
    _resetECG();
    _ppgSamples.value = <double>[];
    setState(() {
      _device = null;
      _deviceName = null;
      _fingerPresent = null;
      _heartRate = null;
    });

    if (wasRecording && mounted) {
      unawaited(_autoStopRecording(reason: 'BLE disconnected'));
    }
  }

  Future<void> _disconnect() async {
    final device = _device;
    if (device == null) return;
    setState(() => _disconnecting = true);
    try {
      await device.disconnect();
      if (mounted && _device == device) _clearConnection();
    } catch (error) {
      if (mounted) {
        await showCupertinoDialog<void>(
          context: context,
          builder: (dialogContext) => CupertinoAlertDialog(
            title: const Text('Could not disconnect'),
            content: Text('$error'),
            actions: [
              CupertinoDialogAction(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('OK'),
              ),
            ],
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _disconnecting = false);
    }
  }

  Future<void> _refreshRecordingCount() async {
    try {
      final recordings = await _recordingCatalog.listRecordings();

      if (!mounted) return;

      setState(() {
        _savedRecordingCount = recordings.length;
      });

      debugPrint('[RECORDING COUNT] $_savedRecordingCount');
    } catch (error) {
      debugPrint('[RECORDING COUNT ERROR] $error');
    }
  }

  Future<void> _showRecords() async {
    if (!mounted ||
        _isSavingRecording ||
        _ppgRecorder.state != PPGRecordingState.idle) {
      return;
    }

    _timer?.cancel();

    try {
      await Navigator.of(context).push<void>(
        CupertinoPageRoute<void>(builder: (_) => const PPGRecordsScreen()),
      );
    } finally {
      if (mounted) {
        _startPreview();

        // Refresh count after returning from
        // the recording list.
        await _refreshRecordingCount();
      }
    }
  }

  void _checkRecordingCapacity() {
    if (!mounted || !_ppgRecorder.isRecording || _isSavingRecording) {
      return;
    }

    final recordedWindows = _ppgRecorder.recordedWindows;

    final maximumWindows = _recordingWindowLimit;

    if (recordedWindows < maximumWindows) {
      return;
    }

    debugPrint(
      '[RECORDING CAPACITY REACHED] '
      'Windows: $recordedWindows/$maximumWindows | '
      'Valid samples: ${_ppgRecorder.validSamples} | '
      'Duration: '
      '${_ppgRecorder.durationSeconds.toStringAsFixed(2)} s | '
      'Test mode: $_testRecordingCapacity',
    );

    unawaited(_autoStopRecording(reason: 'Recording capacity reached'));
  }

  Future<void> _autoStopRecording({required String reason}) async {
    if (!mounted || !_ppgRecorder.isRecording || _isSavingRecording) {
      return;
    }

    debugPrint(
      '[AUTO RECORDING STOP] '
      'Reason: $reason | '
      'Windows: ${_ppgRecorder.recordedWindows} | '
      'Valid samples: ${_ppgRecorder.validSamples}',
    );

    try {
      await _toggleRecording();

      if (_ppgRecorder.state == PPGRecordingState.idle) {
        debugPrint('[AUTO RECORDING STOP] Completed');
      } else {
        debugPrint(
          '[AUTO RECORDING STOP] '
          'Recording retained in RAM. Retry Save.',
        );
      }
    } catch (error) {
      debugPrint('[AUTO RECORDING STOP ERROR] $error');
    }
  }

  Future<void> _toggleRecording() async {
    // Prevent concurrent recording actions
    if (_isSavingRecording) return;

    // =====================================
    // STOP RECORDING
    // =====================================

    if (_ppgRecorder.isRecording) {
      _recordingGeneration++;

      _ppgRecorder.stop();

      debugPrint(
        '[RECORDING STOPPED] '
        'Windows: ${_ppgRecorder.recordedWindows} | '
        'Valid samples: ${_ppgRecorder.validSamples} | '
        'Missing samples: ${_ppgRecorder.missingSamples} | '
        'Duration: '
        '${_ppgRecorder.durationSeconds.toStringAsFixed(2)} s',
      );

      // Prevent saving empty recordings
      if (_ppgRecorder.recordedWindows == 0) {
        _ppgRecorder.reset();
        _ecgRecording.clear();

        setState(() {});

        debugPrint('[RECORDING] Empty session discarded');

        return;
      }
    }

    // =====================================
    // SAVE COMPLETED RECORDING
    // =====================================

    // Also allows retry after a storage error
    if (_ppgRecorder.state == PPGRecordingState.completed) {
      setState(() {
        _isSavingRecording = true;
      });

      final saveTimer = Stopwatch()..start();

      try {
        debugPrint('[RECORDING SAVE] Saving files...');

        final isVerificationRetry = _pendingSavedRecording != null;

        final saved =
            _pendingSavedRecording ??
            await _ppgStorage.saveRecording(_ppgRecorder);

        // Remember the successfully saved session.
        _pendingSavedRecording = saved;

        if (isVerificationRetry) {
          debugPrint(
            '[RECORDING RETRY] '
            'Reusing existing session: '
            '${saved.sessionId}',
          );
        } else {
          debugPrint(
            '[RECORDING COMMITTED] '
            'Session: ${saved.sessionId}',
          );
        }

        saveTimer.stop();

        debugPrint(
          '[RECORDING SAVED] '
          'Session: ${saved.sessionId}',
        );

        debugPrint('[RECORDING FILE] CSV: ${saved.csvPath}');

        debugPrint('[RECORDING FILE] JSON: ${saved.metadataPath}');

        debugPrint(
          '[RECORDING SUMMARY] '
          'Valid samples: ${saved.validSamples} | '
          'Missing samples: ${saved.missingSamples} | '
          'Duration: '
          '${saved.durationSeconds.toStringAsFixed(2)} s',
        );

        debugPrint(
          '[RECORDING SAVE TIME] '
          '${saveTimer.elapsedMilliseconds} ms',
        );

        // =====================================
        // READ-BACK VERIFICATION
        // =====================================

        final verificationTimer = Stopwatch()..start();

        try {
          debugPrint('[READBACK START] Loading saved recording...');

          final loaded = await _ppgStorageReader.loadRecording(
            directoryPath: saved.directoryPath,
          );

          debugPrint(
            '[READBACK LOADED] '
            'Session: ${loaded.sessionId} | '
            'Samples: ${loaded.validSamples} | '
            'Windows: ${loaded.recordedWindows} | '
            'Duration: '
            '${loaded.durationSeconds.toStringAsFixed(2)} s',
          );

          debugPrint(
            '[READBACK TIMELINE] '
            'First sequence: ${loaded.firstSequence} | '
            'Last sequence: ${loaded.lastSequence} | '
            'First timestamp: '
            '${loaded.firstTimestamp.toStringAsFixed(3)} s | '
            'Last timestamp: '
            '${loaded.lastTimestamp.toStringAsFixed(3)} s',
          );

          debugPrint(
            '[READBACK RANGE] '
            'Min: '
            '${loaded.minAmplitude.toStringAsFixed(3)} | '
            'Max: '
            '${loaded.maxAmplitude.toStringAsFixed(3)}',
          );

          final verification = _ppgStorageVerifier.verify(
            recorder: _ppgRecorder,
            loaded: loaded,
          );

          debugPrint(
            '[READBACK VERIFICATION] '
            'Compared samples: '
            '${verification.comparedSamples} | '
            'Amplitude mismatches: '
            '${verification.amplitudeMismatches} | '
            'Index mismatches: '
            '${verification.indexMismatches} | '
            'Metadata matches: '
            '${verification.metadataMatches}',
          );

          debugPrint(
            '[READBACK ERROR METRICS] '
            'MAE: ${verification.mae} | '
            'RMSE: ${verification.rmse} | '
            'Max error: '
            '${verification.maxAbsoluteError}',
          );

          if (!verification.passed || loaded.sessionId != saved.sessionId) {
            throw StateError('Recording verification failed');
          }

          verificationTimer.stop();

          debugPrint('[READBACK RESULT] PASS');
        } catch (error) {
          debugPrint('[READBACK RESULT] FAIL: $error');

          // Preserve original recording in RAM.
          return;
        } finally {
          verificationTimer.stop();

          debugPrint(
            '[READBACK TIME] '
            '${verificationTimer.elapsedMilliseconds} ms',
          );
        }

        // PPG readback passed. Save the sequence-aligned ECG files
        // before releasing either recording buffer.
        debugPrint('[ECG RECORDING SAVE] Saving paired CSV and metadata...');
        await _ecgRecording.save(
          directoryPath: saved.directoryPath,
          ppgCsvPath: saved.csvPath,
        );
        debugPrint('[ECG RECORDING] Paired CSV and metadata saved');
        debugPrint(
          '[ECG RECORDING FILE] CSV: ${saved.directoryPath}/ppg_ecg.csv',
        );
        debugPrint(
          '[ECG RECORDING FILE] JSON: ${saved.directoryPath}/ecg_metadata.json',
        );

        // Preserve both recordings and the session path on save failure,
        // so the existing Retry Save path can retry without a duplicate session.
        _ppgRecorder.reset();
        _ecgRecording.clear();

        _pendingSavedRecording = null;

        debugPrint(
          '[RECORDING FINALIZED] '
          'RAM cleared and session released',
        );
        await _refreshRecordingCount();
      } catch (error) {
        debugPrint('[RECORDING SAVE ERROR] $error');

        // Keep recording in RAM for retry
      } finally {
        saveTimer.stop();

        if (mounted) {
          setState(() {
            _isSavingRecording = false;
          });
        } else {
          _isSavingRecording = false;
        }
      }

      return;
    }

    // =====================================
    // CHECK BLE CONNECTION
    // =====================================

    if (_device == null ||
        _deviceName == null ||
        _connectingDevice ||
        _disconnecting ||
        !_modeController.ready) {
      debugPrint('[RECORDING ERROR] BLE or PPG mode is not ready');

      return;
    }

    // =====================================
    // START RECORDING
    // =====================================

    _recordingGeneration++;

    if (_pendingSavedRecording != null) {
      debugPrint(
        '[RECORDING ERROR] '
        'Previous recording verification '
        'is still pending',
      );

      return;
    }

    _ecgRecording.clear();
    _ppgRecorder.start(
      source: _modeController.activeMode == PPGMode.hardware
          ? PPGDataSource.realSensor
          : PPGDataSource.simulation,
    );

    setState(() {});

    debugPrint(
      '[RECORDING STARTED] '
      'Source: ${_ppgRecorder.source.name} | '
      'Sample rate: ${PPGRecorder.sampleRate} Hz | '
      'Generation: $_recordingGeneration',
    );
    debugPrint(
      '[RECORDING CAPACITY] '
      'Limit: $_recordingWindowLimit windows | '
      'Max valid samples: '
      '${_recordingWindowLimit * PPGRecorder.samplesPerWindow} | '
      'Test mode: $_testRecordingCapacity',
    );
  }

  @override
  Widget build(BuildContext context) {
    final connected = _deviceName != null;
    final recording = _ppgRecorder.isRecording;
    final heartRateStatus = switch (_fingerPresent) {
      false => 'Place a finger on the sensor',
      true when _heartRate == null => 'Acquiring pulse…',
      _ =>
        _heartRate == null
            ? 'Waiting for BLE data…'
            : 'Heart rate received via BLE',
    };
    final connectionStatus = _connectingDevice
        ? 'Connecting…'
        : (connected ? 'Connected' : 'Disconnected');
    final connectionAction = _disconnecting
        ? 'Disconnecting…'
        : (connected ? 'Disconnect' : 'Connect BLE');

    return CupertinoPageScaffold(
      navigationBar: const CupertinoNavigationBar(
        backgroundColor: surface,
        middle: Text('PulseWear AI', style: TextStyle(color: foreground)),
      ),
      child: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 900;
            final maxContentWidth = wide ? 1440.0 : 760.0;
            final contentWidth = math.min(
              math.max(0.0, constraints.maxWidth - 32.0),
              maxContentWidth,
            );
            final horizontalPadding = (constraints.maxWidth - contentWidth) / 2;
            const columnGap = 16.0;
            final controlsWidth = wide ? 320.0 : contentWidth;
            final signalsWidth = wide
                ? contentWidth - controlsWidth - columnGap
                : contentWidth;

            return ListView(
              padding: EdgeInsets.fromLTRB(
                horizontalPadding,
                18,
                horizontalPadding,
                24,
              ),
              children: [
                // NEW: Application branding
                const PulseWearBrand(),

                const SizedBox(height: 24),
                const Text(
                  'Signal Monitor',
                  style: TextStyle(
                    color: foreground,
                    fontSize: 30,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Reconstructed PPG & AI-generated ECG · 5-second window',
                  style: TextStyle(color: muted, fontSize: 14),
                ),
                const SizedBox(height: 16),
                // Keep the same widget tree when the screen rotates.
                // BLE, recording and decoder state remain in MonitorScreen.
                Flex(
                  direction: wide ? Axis.horizontal : Axis.vertical,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: controlsWidth,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Container(
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: surface,
                              border: Border.all(color: border),
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Text(
                                  connectionStatus,
                                  style: TextStyle(
                                    color: connected
                                        ? const Color(0xFF34D399)
                                        : muted,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  _deviceName ??
                                      'Connect to PulseWear wearable device',
                                  style: const TextStyle(
                                    color: foreground,
                                    fontSize: 14,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                CupertinoButton(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                  ),
                                  color: actionBlue,
                                  onPressed:
                                      _connectingDevice ||
                                          _disconnecting ||
                                          recording ||
                                          _isSavingRecording ||
                                          _ppgRecorder.state ==
                                              PPGRecordingState.completed
                                      ? null
                                      : connected
                                      ? _disconnect
                                      : _chooseDevice,
                                  child: Text(
                                    connectionAction,
                                    style: TextStyle(
                                      color: recording ? muted : foreground,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),
                          PPGSourceSelector(
                            controller: _modeController,
                            enabled: _canSwitchMode,
                            onSelected: _switchMode,
                          ),
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: surface,
                              border: Border.all(color: border),
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    'Heart Rate\n$heartRateStatus',
                                    style: const TextStyle(
                                      color: foreground,
                                      fontSize: 14,
                                    ),
                                  ),
                                ),
                                Text(
                                  '${_heartRate ?? '—'} BPM',
                                  style: const TextStyle(
                                    color: foreground,
                                    fontSize: 26,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),
                          CupertinoButton.filled(
                            onPressed: _isSavingRecording
                                ? null
                                : recording ||
                                      _ppgRecorder.state ==
                                          PPGRecordingState.completed ||
                                      (connected &&
                                          !_connectingDevice &&
                                          !_disconnecting &&
                                          _modeController.ready)
                                ? _toggleRecording
                                : null,
                            child: _isSavingRecording
                                ? const CupertinoActivityIndicator()
                                : Text(
                                    recording
                                        ? 'Stop & Save'
                                        : _ppgRecorder.state ==
                                              PPGRecordingState.completed
                                        ? _pendingSavedRecording != null
                                              ? 'Retry Verification'
                                              : 'Retry Save'
                                        : 'Record',
                                  ),
                          ),

                          if (recording ||
                              _isSavingRecording ||
                              _ppgRecorder.state == PPGRecordingState.completed)
                            Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Text(
                                _isSavingRecording
                                    ? 'Saving PPG & generated ECG…'
                                    : recording
                                    ? 'Recording PPG & generated ECG…'
                                    : 'Recording not saved. Retry Save.',
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  color: foreground,
                                  fontSize: 13,
                                ),
                              ),
                            ),

                          CupertinoButton(
                            onPressed:
                                _isSavingRecording ||
                                    _ppgRecorder.state != PPGRecordingState.idle
                                ? null
                                : _showRecords,
                            child: Text('View Records ($_savedRecordingCount)'),
                          ),
                        ],
                      ),
                    ),
                    SizedBox(width: wide ? columnGap : 0),
                    SizedBox(
                      width: signalsWidth,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          ReconstructedPPG(
                            key: ValueKey(_waveformGeneration),
                            samples: _ppgSamples,
                            totalTimelineSamples: () =>
                                _ppgBuffer.totalTimelineSamples,
                          ),
                          const SizedBox(height: 12),
                          GeneratedECG(
                            samples: _ecgSamples,
                            totalTimelineSamples: () =>
                                _ecgOutput.totalTimelineSamples,
                            status: _deviceName == null
                                ? 'Connect BLE to collect PPG'
                                : !_modeController.ready
                                ? 'Waiting for confirmed PPG source'
                                : _ecgStatus,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class BluetoothScreen extends StatefulWidget {
  const BluetoothScreen({super.key, required this.connect});

  final Future<void> Function(ScanResult result) connect;

  @override
  State<BluetoothScreen> createState() => _BluetoothScreenState();
}

class _BluetoothScreenState extends State<BluetoothScreen> {
  StreamSubscription<List<ScanResult>>? _resultsSubscription;
  StreamSubscription<bool>? _scanningSubscription;
  List<ScanResult> _results = [];
  bool _scanning = false;
  bool _startingScan = false;
  bool _connecting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _resultsSubscription = FlutterBluePlus.onScanResults.listen(
      (results) {
        if (mounted) setState(() => _results = results);
      },
      onError: (Object error) {
        if (mounted) setState(() => _error = 'Scan failed: $error');
      },
    );
    _scanningSubscription = FlutterBluePlus.isScanning.listen((isScanning) {
      if (mounted) setState(() => _scanning = isScanning);
    });
    unawaited(_scan());
  }

  Future<void> _scan() async {
    setState(() {
      _startingScan = true;
      _results = [];
      _error = null;
    });
    try {
      await FlutterBluePlus.adapterState
          .firstWhere((state) => state == BluetoothAdapterState.on)
          .timeout(const Duration(seconds: 10));
      if (!mounted) return;

      await FlutterBluePlus.startScan(timeout: const Duration(seconds: 8));
    } on TimeoutException {
      if (mounted) {
        setState(
          () => _error = 'Turn on Bluetooth and allow access in Settings.',
        );
      }
    } catch (error) {
      if (mounted) setState(() => _error = 'Scan failed: $error');
    } finally {
      if (mounted) setState(() => _startingScan = false);
    }
  }

  Future<void> _select(ScanResult result) async {
    setState(() {
      _connecting = true;
      _error = null;
    });
    try {
      await FlutterBluePlus.stopScan();
      if (!mounted) return;
      await widget.connect(result);
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop();
      }
    } catch (error) {
      if (mounted) setState(() => _error = 'Connection failed: $error');
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  @override
  void dispose() {
    unawaited(_resultsSubscription?.cancel());
    unawaited(_scanningSubscription?.cancel());
    unawaited(FlutterBluePlus.stopScan().catchError((Object _) {}));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scanning = _startingScan || _scanning;
    final status = _connecting
        ? 'Connecting…'
        : scanning
        ? 'Scanning for Bluetooth LE devices…'
        : _results.isEmpty
        ? 'No Bluetooth LE devices found.'
        : 'Select ESP32S3-BLE-DEMO to connect.';

    return CupertinoPageScaffold(
      navigationBar: CupertinoNavigationBar(
        backgroundColor: surface,
        middle: const Text('Bluetooth'),
        trailing: CupertinoButton(
          padding: EdgeInsets.zero,
          onPressed: scanning || _connecting ? null : _scan,
          child: const Text('Scan'),
        ),
      ),
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 24),
          children: [
            const Text(
              'Available Devices',
              style: TextStyle(
                color: foreground,
                fontSize: 28,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            Text(_error ?? status, style: const TextStyle(color: muted)),
            if (scanning || _connecting)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 14),
                child: CupertinoActivityIndicator(),
              ),
            if (_results.isNotEmpty) ...[
              const SizedBox(height: 16),
              CupertinoListSection.insetGrouped(
                backgroundColor: background,
                decoration: const BoxDecoration(color: surface),
                margin: EdgeInsets.zero,
                children: [
                  for (final result in _results)
                    CupertinoListTile(
                      title: Text(bleDeviceName(result)),
                      subtitle: Text('${result.rssi} dBm'),
                      trailing: const CupertinoListTileChevron(),
                      onTap: _connecting ? null : () => _select(result),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class SignalRecord {
  const SignalRecord({
    required this.number,
    required this.savedAt,
    required this.startSeconds,
    required this.durationSeconds,
  });

  final int number;
  final DateTime savedAt;
  final double startSeconds;
  final double durationSeconds;

  String get label => 'Record $number';
}

class RecordsScreen extends StatefulWidget {
  const RecordsScreen({super.key, required this.records});

  final List<SignalRecord> records;

  @override
  State<RecordsScreen> createState() => _RecordsScreenState();
}

class _RecordsScreenState extends State<RecordsScreen> {
  SignalRecord? _selected;
  double _offsetSeconds = 0;

  @override
  Widget build(BuildContext context) {
    final record = _selected;
    final duration = record?.durationSeconds ?? 0.0;
    final visibleSeconds = math.min(windowSeconds, duration);
    final maxOffset = duration - visibleSeconds;

    return CupertinoPageScaffold(
      navigationBar: const CupertinoNavigationBar(
        backgroundColor: surface,
        middle: Text('Records'),
      ),
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 24),
          children: [
            const Text(
              'Saved Recordings',
              style: TextStyle(
                color: foreground,
                fontSize: 28,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'Simulated ECG only · Saved for this app session',
              style: TextStyle(color: muted, fontSize: 14),
            ),
            const SizedBox(height: 14),
            if (widget.records.isEmpty)
              const Text(
                'No recordings yet. Start a recording from Home.',
                style: TextStyle(color: muted, fontSize: 15),
              )
            else
              CupertinoListSection.insetGrouped(
                backgroundColor: background,
                decoration: const BoxDecoration(color: surface),
                margin: EdgeInsets.zero,
                children: [
                  for (final item in widget.records)
                    CupertinoListTile(
                      title: Text(
                        item.label,
                        style: const TextStyle(color: foreground),
                      ),
                      subtitle: Text(
                        '${_formatDate(item.savedAt)} · '
                        '${item.durationSeconds.toStringAsFixed(1)} s',
                      ),
                      trailing: const Text(
                        'View',
                        style: TextStyle(
                          color: foreground,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      onTap: () => setState(() {
                        _selected = item;
                        _offsetSeconds = 0;
                      }),
                    ),
                ],
              ),
            if (record != null) ...[
              const SizedBox(height: 20),
              Text(
                '${record.label} · Signal Preview',
                style: const TextStyle(
                  color: foreground,
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (maxOffset > 0)
                CupertinoSlider(
                  value: _offsetSeconds,
                  max: maxOffset,
                  onChanged: (value) => setState(() => _offsetSeconds = value),
                )
              else
                const SizedBox(height: 10),
              SignalPlots(
                startSeconds: record.startSeconds + _offsetSeconds,
                durationSeconds: visibleSeconds,
                axisStartSeconds: _offsetSeconds,
              ),
            ],
          ],
        ),
      ),
    );
  }

  String _formatDate(DateTime value) {
    final month = value.month.toString().padLeft(2, '0');
    final day = value.day.toString().padLeft(2, '0');
    final hour = value.hour.toString().padLeft(2, '0');
    final minute = value.minute.toString().padLeft(2, '0');
    return '${value.year}-$month-$day $hour:$minute';
  }
}

class SignalPlots extends StatelessWidget {
  const SignalPlots({
    super.key,
    this.elapsedSeconds,
    this.startSeconds = 0,
    this.durationSeconds = windowSeconds,
    this.axisStartSeconds = 0,
  });

  final ValueNotifier<double>? elapsedSeconds;
  final double startSeconds;
  final double durationSeconds;
  final double axisStartSeconds;

  @override
  Widget build(BuildContext context) {
    return SignalCard(
      title: 'ECG',
      subtitle: 'Simulated ECG waveform',
      color: const Color(0xFF34D399),
      signal: Signal.ecg,
      elapsedSeconds: elapsedSeconds,
      startSeconds: startSeconds,
      durationSeconds: durationSeconds,
      axisStartSeconds: axisStartSeconds,
    );
  }
}

enum Signal { ir, red, ecg }

class SignalCard extends StatelessWidget {
  const SignalCard({
    super.key,
    required this.title,
    required this.subtitle,
    required this.color,
    required this.signal,
    required this.elapsedSeconds,
    required this.startSeconds,
    required this.durationSeconds,
    required this.axisStartSeconds,
  });

  final String title;
  final String subtitle;
  final Color color;
  final Signal signal;
  final ValueNotifier<double>? elapsedSeconds;
  final double startSeconds;
  final double durationSeconds;
  final double axisStartSeconds;

  @override
  Widget build(BuildContext context) {
    final isLive = elapsedSeconds != null;
    const axisStyle = TextStyle(color: muted, fontSize: 11);

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
      decoration: BoxDecoration(
        color: surface,
        border: Border.all(color: border),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              color: foreground,
              fontSize: 18,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 2),
          Text(subtitle, style: const TextStyle(color: muted, fontSize: 12)),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            height: 84,
            child: RepaintBoundary(
              child: CustomPaint(
                painter: WaveformPainter(
                  signal,
                  color,
                  elapsedSeconds,
                  startSeconds,
                  durationSeconds,
                ),
              ),
            ),
          ),
          const SizedBox(height: 5),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(isLive ? '−5 s' : _axisLabel(0), style: axisStyle),
              Text(isLive ? '−2.5 s' : _axisLabel(0.5), style: axisStyle),
              Text(isLive ? 'Now' : _axisLabel(1), style: axisStyle),
            ],
          ),
        ],
      ),
    );
  }

  String _axisLabel(double position) {
    final time = axisStartSeconds + durationSeconds * position;
    return '${time.toStringAsFixed(1)} s';
  }
}

class WaveformPainter extends CustomPainter {
  WaveformPainter(
    this.signal,
    this.color,
    this.elapsedSeconds,
    this.startSeconds,
    this.durationSeconds,
  ) : super(repaint: elapsedSeconds);

  final Signal signal;
  final Color color;
  final ValueNotifier<double>? elapsedSeconds;
  final double startSeconds;
  final double durationSeconds;

  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()
      ..color = const Color(0xFF29415F)
      ..strokeWidth = 1;

    for (var i = 0; i <= 10; i++) {
      final x = size.width * i / 10;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), grid);
    }
    for (var i = 0; i <= 4; i++) {
      final y = size.height * i / 4;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }

    const samples = 500;
    final path = Path();
    final windowStart = elapsedSeconds?.value ?? startSeconds;
    for (var i = 0; i <= samples; i++) {
      final position = i / samples;
      final value = _amplitude(windowStart + position * durationSeconds);
      final y = size.height * (0.92 - 0.84 * value);
      final x = size.width * position;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }

    final line = Paint()
      ..color = color
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(path, line);
  }

  double _amplitude(double seconds) {
    const beatSeconds = 0.84;
    final phase = (seconds % beatSeconds) / beatSeconds;

    if (signal == Signal.ecg) {
      return 0.34 +
          0.09 * _peak(phase, 0.16, 0.038) -
          0.08 * _peak(phase, 0.30, 0.014) +
          0.62 * _peak(phase, 0.33, 0.013) -
          0.16 * _peak(phase, 0.37, 0.018) +
          0.17 * _peak(phase, 0.58, 0.071);
    }

    final isIr = signal == Signal.ir;
    final pulsePhase = (phase + 1 - (isIr ? 0.31 : 0.34)) % 1.0;
    final pulse = _peak(pulsePhase, 0.22, 0.09);
    final reflectedPulse = _peak(pulsePhase, 0.46, 0.14);
    final drift = 0.025 * math.sin(2 * math.pi * seconds * 0.35);
    return 0.15 +
        (isIr ? 0.65 : 0.55) * pulse +
        (isIr ? 0.18 : 0.22) * reflectedPulse +
        drift;
  }

  double _peak(double phase, double center, double width) {
    final distance = (phase - center) / width;
    return math.exp(-0.5 * distance * distance);
  }

  @override
  bool shouldRepaint(covariant WaveformPainter oldDelegate) {
    return signal != oldDelegate.signal ||
        color != oldDelegate.color ||
        elapsedSeconds != oldDelegate.elapsedSeconds ||
        startSeconds != oldDelegate.startSeconds ||
        durationSeconds != oldDelegate.durationSeconds;
  }
}
