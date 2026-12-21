
#pragma once

#include <Arduino.h>

#include "PPGCodecConfig.h"
#include "PPGWindow.h"

class PPGPreprocessing {

public:

    void begin();

    // Existing functions
    float process(float input);

    float normalizeForDisplay(float input);

    // Autoencoder preprocessing
    bool addSample(
        float sample,
        uint32_t timestamp,
        PPGWindow &output
    );

    void reset();
    void discardPartialWindow() { _index = 0; }

private:

    // Existing OLED configuration
    float _minValue = 500.0f;
    float _maxValue = 3200.0f;

    // Autoencoder window buffer
    float _buffer[PPG_WINDOW];

    size_t _index = 0;

    uint32_t _sequence = 0;

    bool normalizeAndQuantize(
        PPGWindow &output
    );

};
