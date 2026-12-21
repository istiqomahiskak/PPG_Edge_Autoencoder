class CRC32 {
  static const int polynomial = 0xEDB88320;
  static const int initialValue = 0xFFFFFFFF;
  static const int finalXor = 0xFFFFFFFF;

  static int calculate(List<int> bytes) {
    int crc = initialValue;

    for (final byte in bytes) {
      crc ^= byte;

      for (int bit = 0; bit < 8; bit++) {
        if ((crc & 1) != 0) {
          crc = (crc >> 1) ^ polynomial;
        } else {
          crc = crc >> 1;
        }
      }
    }

    return (crc ^ finalXor) & 0xFFFFFFFF;
  }
}
