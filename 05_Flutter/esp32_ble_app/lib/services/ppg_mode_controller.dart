import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

final Guid ppgModeCharacteristicId = Guid(
  '8a7e0005-7b42-4c31-9a20-123456789abc',
);

enum PPGMode { dataset, hardware }

class PPGModeController extends ChangeNotifier {
  BluetoothCharacteristic? _characteristic;
  StreamSubscription<List<int>>? _subscription;
  PPGMode? activeMode;
  PPGMode? _target;
  bool switching = false;
  bool _confirmed = false;
  bool _disposed = false;
  int _generation = 0;
  Timer? _timeout;
  String? error;

  bool get ready => _confirmed && !switching && activeMode != null;
  bool get attached => _characteristic != null;

  void _emit() {
    if (!_disposed) notifyListeners();
  }

  Future<void> attach(BluetoothCharacteristic characteristic) async {
    detach();
    final generation = _generation;
    _characteristic = characteristic;
    _subscription = characteristic.onValueReceived.listen(
      (bytes) {
        if (generation == _generation) _receive(bytes);
      },
      onError: (Object e) {
        if (generation == _generation)
          _uncertain('Mode notification error: $e');
      },
    );
    await characteristic.setNotifyValue(true);
    final bytes = await characteristic.read();
    if (generation != _generation) return;
    _receive(bytes);
    if (!ready && !switching) throw StateError('Invalid PPG mode response');
  }

  void _receive(List<int> bytes) {
    if (bytes.length != 2 ||
        bytes[0] < 0 ||
        bytes[0] > 1 ||
        bytes[1] < 0 ||
        bytes[1] > 2)
      return;
    final mode = PPGMode.values[bytes[0]];
    final status = bytes[1];
    debugPrint('[PPG MODE] ${mode.name} status=$status');
    if (status == 1) {
      activeMode = mode;
      switching = true;
      _confirmed = false;
      error = null;
      _armTimeout();
      _emit();
      return;
    }
    // Ignore a stale idle response while a local request is pending.
    if (_target != null && status == 0 && mode != _target) return;
    _timeout?.cancel();
    activeMode = mode;
    switching = false;
    _confirmed = true;
    error = status == 2
        ? 'Source switch failed. Previous source retained.'
        : null;
    _target = null;
    _emit();
  }

  Future<void> switchTo(PPGMode mode) async {
    final characteristic = _characteristic;
    if (characteristic == null || !ready || mode == activeMode) return;
    final generation = _generation;
    _target = mode;
    switching = true;
    _confirmed = false;
    error = null;
    _armTimeout();
    _emit();
    try {
      await characteristic.write([mode.index], withoutResponse: false);
    } catch (e) {
      if (generation == _generation && switching) {
        _uncertain('Mode command failed: $e. Refresh source status.');
      }
    }
  }

  void _armTimeout() {
    _timeout?.cancel();
    _timeout = Timer(const Duration(seconds: 10), () {
      _uncertain('Mode confirmation timed out. Refresh source status.');
    });
  }

  void _uncertain(String message) {
    _timeout?.cancel();
    _target = null;
    switching = false;
    _confirmed = false;
    error = message;
    _emit();
  }

  Future<void> refresh() async {
    final characteristic = _characteristic;
    if (characteristic == null || switching) return;
    final generation = _generation;
    _confirmed = false;
    _emit();
    try {
      final bytes = await characteristic.read();
      if (generation != _generation) return;
      _receive(bytes);
      if (!ready && !switching) _uncertain('Invalid mode status. Try again.');
    } catch (e) {
      if (generation == _generation) _uncertain('Mode read failed: $e');
    }
  }

  void detach() {
    _generation++;
    _timeout?.cancel();
    unawaited(_subscription?.cancel());
    _subscription = null;
    _characteristic = null;
    activeMode = null;
    _target = null;
    switching = false;
    _confirmed = false;
    error = null;
    _emit();
  }

  @override
  void dispose() {
    _disposed = true;
    detach();
    super.dispose();
  }
}
