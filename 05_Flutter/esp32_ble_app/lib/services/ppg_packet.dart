import 'dart:typed_data';

import 'crc32.dart';

class PPGPacket {
  // Packet configuration
  static const int packetSize = 52;
  static const int latentSize = 32;

  // Packet fields
  final String magic;
  final int sequence;
  final double mean;
  final double stdDev;
  final Int8List latent;
  final int crc32;
  final int calculatedCRC32;

  bool get isCRCValid => crc32 == calculatedCRC32;

  PPGPacket({
    required this.magic,
    required this.sequence,
    required this.mean,
    required this.stdDev,
    required this.latent,
    required this.crc32,
    required this.calculatedCRC32,
  });

  // =====================================
  // BINARY PACKET PARSER
  // =====================================

  factory PPGPacket.fromBytes(List<int> bytes) {
    // 1. Check packet length
    if (bytes.length != packetSize) {
      throw FormatException('Invalid PPG packet size: ${bytes.length}');
    }

    // 2. Create binary data buffer
    final buffer = Uint8List.fromList(bytes);

    final data = ByteData.sublistView(buffer);

    // 3. Read magic header
    final magic = String.fromCharCodes(buffer.sublist(0, 4));

    if (magic != 'PPG2') {
      throw FormatException('Invalid PPG magic header: $magic');
    }

    // 4. Read sequence number
    final sequence = data.getUint32(4, Endian.little);

    // 5. Read normalization metadata
    final mean = data.getFloat32(8, Endian.little);

    final stdDev = data.getFloat32(12, Endian.little);

    if (!mean.isFinite || !stdDev.isFinite || stdDev <= 0) {
      throw const FormatException('Invalid normalization metadata');
    }

    // 6. Read signed INT8 latent values
    final latent = Int8List(latentSize);

    for (int i = 0; i < latentSize; i++) {
      latent[i] = data.getInt8(16 + i);
    }

    // 7. Read CRC32
    final crc32 = data.getUint32(48, Endian.little);
    // Calculate CRC32 from the first 48 bytes
    final calculatedCRC32 = CRC32.calculate(buffer.sublist(0, 48));

    // 8. Return parsed packet

    return PPGPacket(
      magic: magic,
      sequence: sequence,
      mean: mean,
      stdDev: stdDev,
      latent: latent,
      crc32: crc32,
      calculatedCRC32: calculatedCRC32,
    );
  }
}
