
#include "PPGPreprocessing.h"

#include <math.h>

// =====================================
// INITIALIZATION
// =====================================

void PPGPreprocessing::begin() {

    reset();

    Serial.println("PPG Preprocessing Ready");

    Serial.printf(
        "Window size: %d samples\n",
        PPG_WINDOW
    );

    Serial.println(
        "Normalization: Z-score"
    );

    Serial.println(
        "Quantization: INT8"
    );
}

// =====================================
// EXISTING DISPLAY PROCESSING
// =====================================

float PPGPreprocessing::process(
    float input
) {

    // Additional filtering is not
    // implemented yet.
    return input;
}

float PPGPreprocessing::normalizeForDisplay(
    float input
) {

    float normalized =

        (input - _minValue) /
        (_maxValue - _minValue);

    return constrain(
        normalized,
        0.0f,
        1.0f
    );
}

// =====================================
// RESET WINDOW BUFFER
// =====================================

void PPGPreprocessing::reset() {

    _index = 0;
    _sequence = 0;
}

// =====================================
// COLLECT PPG SAMPLES
// =====================================

bool PPGPreprocessing::addSample(
    float sample,
    uint32_t timestamp,
    PPGWindow &output
) {

    if (!isfinite(sample)) {

        _index = 0;

        return false;
    }

    _buffer[_index++] = sample;

    // Window is not complete
    if (_index < PPG_WINDOW) {

        return false;
    }

    output.timestamp = timestamp;

    // Calculate mean, std and INT8
    bool valid =
        normalizeAndQuantize(output);

    // Non-overlapping windows
    _index = 0;

    if (valid) {

        output.sequence = _sequence++;
    }

    return valid;
}

// =====================================
// Z-SCORE + INT8 QUANTIZATION
// =====================================

bool PPGPreprocessing::normalizeAndQuantize(
    PPGWindow &output
) {

    // 1. Calculate mean
    float sum = 0.0f;

    for (int i = 0; i < PPG_WINDOW; i++) {

        sum += _buffer[i];
    }

    float mean = sum / PPG_WINDOW;

    // 2. Calculate population variance
    float variance = 0.0f;

    for (int i = 0; i < PPG_WINDOW; i++) {

        float diff = _buffer[i] - mean;

        variance += diff * diff;
    }

    variance /= PPG_WINDOW;

    // 3. Standard deviation
    float stdDev = sqrtf(variance);

    stdDev = fmaxf(
        stdDev,
        PPG_STD_FLOOR
    );

    if (!isfinite(mean) ||
        !isfinite(stdDev)) {

        return false;
    }

    // Save normalization metadata
    output.mean = mean;
    output.stdDev = stdDev;

    // 4. Normalize and quantize
    for (int i = 0; i < PPG_WINDOW; i++) {

        float z =
            (_buffer[i] - mean) / stdDev;

        float q = nearbyintf(
            z / PPG_INPUT_SCALE
        ) + PPG_INPUT_ZERO_POINT;

        // Saturate to INT8 range
        q = fmaxf(
            -128.0f,
            fminf(127.0f, q)
        );

        output.samples[i] =
            static_cast<int8_t>(q);
    }

    return true;
}
