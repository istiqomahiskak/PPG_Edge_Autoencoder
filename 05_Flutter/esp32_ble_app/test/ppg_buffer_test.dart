import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:esp32_ble_app/services/ppg_buffer.dart';

void main() {
  late PPGBuffer buffer;

  setUp(() {
    buffer = PPGBuffer();
  });

  Float32List createWindow(double value) {
    return Float32List.fromList(List<double>.filled(125, value));
  }

  test('Normal sequential windows', () {
    buffer.append(createWindow(100), sequence: 1);

    buffer.append(createWindow(200), sequence: 2);

    expect(buffer.length, 250);
    expect(buffer.missingWindows, 0);
    expect(buffer.validSamples, 250);
  });

  test('Detect one missing window', () {
    buffer.append(createWindow(100), sequence: 1);

    buffer.append(createWindow(300), sequence: 3);

    final data = buffer.snapshot();

    expect(buffer.length, 375);
    expect(buffer.missingWindows, 1);
    expect(buffer.invalidSamples, 125);
    expect(buffer.validSamples, 250);

    expect(data.sublist(125, 250).every((value) => value.isNaN), isTrue);
  });

  test('Reject duplicate sequence', () {
    buffer.append(createWindow(100), sequence: 1);

    buffer.append(createWindow(200), sequence: 1);

    expect(buffer.length, 125);
    expect(buffer.missingWindows, 0);
  });

  test('Maintain maximum buffer capacity', () {
    for (int i = 0; i < 10; i++) {
      buffer.append(createWindow(i.toDouble()), sequence: i);
    }

    expect(buffer.length, 625);
    expect(buffer.isFull, isTrue);
  });

  test('Large sequence gap', () {
    buffer.append(createWindow(100), sequence: 1);

    buffer.append(createWindow(200), sequence: 100);

    expect(buffer.length, 625);
    expect(buffer.missingWindows, 98);
    expect(buffer.invalidSamples, 500);
    expect(buffer.validSamples, 125);
  });

  test('Sequence rollover', () {
    buffer.append(createWindow(100), sequence: 0xFFFFFFFF);

    buffer.append(createWindow(200), sequence: 0);

    expect(buffer.length, 250);
    expect(buffer.missingWindows, 0);
  });

  test('Reset buffer', () {
    buffer.append(createWindow(100), sequence: 1);

    buffer.clear();

    expect(buffer.length, 0);
    expect(buffer.missingWindows, 0);
    expect(buffer.lastSequence, isNull);
  });
}
