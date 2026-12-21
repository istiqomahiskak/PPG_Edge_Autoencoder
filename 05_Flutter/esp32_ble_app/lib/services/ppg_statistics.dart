class PPGStatistics {
  int? _lastSequence;

  int receivedPackets = 0;
  int missingPackets = 0;
  int duplicatePackets = 0;
  int oldPackets = 0;

  int? get lastSequence => _lastSequence;

  // =====================================
  // PACKET LOSS RATE
  // =====================================

  double get packetLossRate {
    final total = receivedPackets + missingPackets;

    if (total == 0) {
      return 0.0;
    }

    return (missingPackets / total) * 100.0;
  }

  // =====================================
  // UPDATE SEQUENCE STATISTICS
  // =====================================

  bool update(int sequence) {
    final previous = _lastSequence;

    // First received packet
    if (previous == null) {
      _lastSequence = sequence;
      receivedPackets++;

      return true;
    }

    // Support uint32 sequence rollover
    final difference = (sequence - previous) & 0xFFFFFFFF;

    // Duplicate packet
    if (difference == 0) {
      duplicatePackets++;

      return false;
    }

    // Old or out-of-order packet
    if (difference >= 0x80000000) {
      oldPackets++;

      return false;
    }

    // Detect missing packets
    if (difference > 1) {
      missingPackets += difference - 1;
    }

    // Accept new packet
    _lastSequence = sequence;
    receivedPackets++;

    return true;
  }

  // =====================================
  // RESET STATISTICS
  // =====================================

  void reset() {
    _lastSequence = null;

    receivedPackets = 0;
    missingPackets = 0;
    duplicatePackets = 0;
    oldPackets = 0;
  }
}
