
#pragma once

#include <Arduino.h>

// =====================================
// RAW PPG DATA
// =====================================

struct RawPPGData {

    uint32_t timestamp;
    uint32_t sampleIndex;

    float ppg;

};

// =====================================
// MONITOR DATA
// =====================================

struct MonitorData {

    uint32_t timestamp;

    float ppg;
    float heartRate;
    float spo2;
    float phase;

};
