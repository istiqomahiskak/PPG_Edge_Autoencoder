
#pragma once

#include <Arduino.h>
#include "PPGCodecConfig.h"
#include "PPGEncoder.h"

class PPGPacket {

public:

    static bool build(
        const PPGLatent &input,
        uint8_t *packet,
        size_t capacity
    );

    static bool validate(
        const uint8_t *packet,
        size_t length
    );

    static uint32_t crc32(
        const uint8_t *data,
        size_t length
    );

private:

    static void writeUint32LE(
        uint8_t *destination,
        uint32_t value
    );

    static void writeFloat32LE(
        uint8_t *destination,
        float value
    );

    static uint32_t readUint32LE(
        const uint8_t *source
    );

};
