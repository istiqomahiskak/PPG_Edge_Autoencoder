#pragma once

#include <stdint.h>

struct PPGVitalsReading {

    uint8_t hr;
    uint8_t spo2;

};

// Initialization
bool initPPGVitals();

// Reset vital signs during source switching
void resetPPGVitals();

// Dataset mode
void pushPPGVitalsDataset(float ppg);

// Hardware mode
void pushPPGVitalsRaw(
    uint32_t red,
    uint32_t ir
);

// Vital signs processing
void updatePPGVitals();

// Get latest results
PPGVitalsReading getPPGVitals();