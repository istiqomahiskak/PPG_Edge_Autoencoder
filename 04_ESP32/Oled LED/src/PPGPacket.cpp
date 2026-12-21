
#include "PPGPacket.h"

#include <cstring>
#include <cmath>

static_assert(
    sizeof(float) == 4,
    "Float32 required"
);

static_assert(
    PPG_LATENT_SIZE == 32,
    "Invalid latent size"
);

static_assert(
    PPG_PACKET_BYTES == 52,
    "Invalid packet size"
);

// =====================================
// LITTLE-ENDIAN SERIALIZATION
// =====================================

void PPGPacket::writeUint32LE(
    uint8_t *destination,
    uint32_t value
) {

    destination[0] = value & 0xFF;

    destination[1] =
        (value >> 8) & 0xFF;

    destination[2] =
        (value >> 16) & 0xFF;

    destination[3] =
        (value >> 24) & 0xFF;
}

uint32_t PPGPacket::readUint32LE(
    const uint8_t *source
) {

    return
        static_cast<uint32_t>(source[0]) |
        (static_cast<uint32_t>(source[1]) << 8) |
        (static_cast<uint32_t>(source[2]) << 16) |
        (static_cast<uint32_t>(source[3]) << 24);
}

void PPGPacket::writeFloat32LE(
    uint8_t *destination,
    float value
) {

    uint32_t bits;

    memcpy(
        &bits,
        &value,
        sizeof(bits)
    );

    writeUint32LE(
        destination,
        bits
    );
}

// =====================================
// CRC32 — Compatible with Python zlib
// =====================================

uint32_t PPGPacket::crc32(
    const uint8_t *data,
    size_t length
) {

    uint32_t crc = 0xFFFFFFFF;

    for (size_t i = 0; i < length; i++) {

        crc ^= data[i];

        for (int bit = 0; bit < 8; bit++) {

            if (crc & 1) {

                crc =
                    (crc >> 1) ^
                    0xEDB88320;

            } else {

                crc >>= 1;
            }
        }
    }

    return crc ^ 0xFFFFFFFF;
}

// =====================================
// BUILD 52-BYTE PPG PACKET
// =====================================

bool PPGPacket::build(
    const PPGLatent &input,
    uint8_t *packet,
    size_t capacity
) {

    if (
        packet == nullptr ||
        capacity < PPG_PACKET_BYTES
    ) {
        return false;
    }

    if (
        !std::isfinite(input.mean) ||
        !std::isfinite(input.stdDev) ||
        input.stdDev <= 0.0f
    ) {
        return false;
    }

    // Bytes 0-3: Magic
    packet[0] = 'P';
    packet[1] = 'P';
    packet[2] = 'G';
    packet[3] = '2';

    // Bytes 4-7: Sequence
    writeUint32LE(
        packet + 4,
        input.sequence
    );

    // Bytes 8-11: Mean
    writeFloat32LE(
        packet + 8,
        input.mean
    );

    // Bytes 12-15: Standard deviation
    writeFloat32LE(
        packet + 12,
        input.stdDev
    );

    // Bytes 16-47: INT8 latent
    memcpy(
        packet + 16,
        input.latent,
        PPG_LATENT_SIZE
    );

    // Bytes 48-51: CRC32
    uint32_t checksum =
        crc32(packet, 48);

    writeUint32LE(
        packet + 48,
        checksum
    );

    return true;
}

// =====================================
// PACKET VALIDATION
// =====================================

bool PPGPacket::validate(
    const uint8_t *packet,
    size_t length
) {

    if (
        packet == nullptr ||
        length != PPG_PACKET_BYTES
    ) {
        return false;
    }

    if (
        memcmp(packet, "PPG2", 4) != 0
    ) {
        return false;
    }

    uint32_t meanBits =
        readUint32LE(packet + 8);

    uint32_t stdBits =
        readUint32LE(packet + 12);

    float mean;
    float stdDev;

    memcpy(&mean, &meanBits, 4);
    memcpy(&stdDev, &stdBits, 4);

    if (
        !std::isfinite(mean) ||
        !std::isfinite(stdDev) ||
        stdDev <= 0.0f
    ) {
        return false;
    }

    uint32_t receivedCRC =
        readUint32LE(packet + 48);

    uint32_t calculatedCRC =
        crc32(packet, 48);

    return receivedCRC ==
           calculatedCRC;
}
