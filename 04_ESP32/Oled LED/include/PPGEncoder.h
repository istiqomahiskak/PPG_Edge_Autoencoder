
#pragma once

#include <Arduino.h>

#include "PPGCodecConfig.h"
#include "PPGWindow.h"

struct PPGLatent {

    uint32_t sequence;
    uint32_t timestamp;

    float mean;
    float stdDev;

    uint32_t inferenceTimeUs;

    int8_t latent[PPG_LATENT_SIZE];

};

class PPGEncoder {

public:

    bool begin();

    bool encode(
        const PPGWindow &input,
        PPGLatent &output
    );

    bool isReady() const;

    size_t getArenaUsedBytes() const;

private:

    bool _ready = false;

};
