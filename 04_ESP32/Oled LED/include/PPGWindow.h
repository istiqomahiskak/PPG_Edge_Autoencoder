
#pragma once

#include <Arduino.h>
#include "PPGCodecConfig.h"

struct PPGWindow {

    uint32_t sequence;

    uint32_t timestamp;

    float mean;

    float stdDev;

    int8_t samples[PPG_WINDOW];

};
