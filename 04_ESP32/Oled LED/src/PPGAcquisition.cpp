
#include <Arduino.h>
#include <atomic>

#include "PPGAcquisition.h"
#include "PPGFlashReader.h"
#include "PPGSensor.h"
#include "PPGVitals.h"

// =====================================
// PPG SOURCE OBJECTS
// =====================================

static PPGFlashReader flashReader;
static PPGSensor sensor;

static std::atomic<PPGMode> activeMode{
    DEFAULT_PPG_MODE
};

static bool initialized = false;

static constexpr bool INVERT_PPG = true;

// =====================================
// RESAMPLING VARIABLES
// 100 Hz -> 125 Hz
// =====================================

static bool previousValid = false;
static float previous = 0.0f;

static unsigned phase = 4;

static float pending[2];

static unsigned pendingIndex = 0;
static unsigned pendingCount = 0;

// =====================================
// RESET RESAMPLER
// =====================================

static void resetResampler() {

    previousValid = false;
    previous = 0.0f;

    phase = 4;

    pendingIndex = 0;
    pendingCount = 0;
}

// =====================================
// INITIALIZATION
// =====================================

bool initPPG() {

    return setPPGMode(DEFAULT_PPG_MODE);
}

// =====================================
// OPERATING MODE SELECTION
// =====================================


bool setPPGMode(PPGMode mode) {

    // =====================================
    // VALIDATE REQUESTED MODE
    // =====================================

    if (
        mode != PPGMode::DATASET &&
        mode != PPGMode::HARDWARE
    ) {
        return false;
    }

    const PPGMode previousMode =
        activeMode.load();

    // Ignore request if mode is already active
    if (initialized && mode == previousMode) {

        return true;
    }

    Serial.printf(
        "[PPG MODE] Requested: %s\n",
        mode == PPGMode::DATASET
            ? "DATASET"
            : "HARDWARE"
    );

    // =====================================
    // SWITCH TO HARDWARE
    // =====================================

    if (mode == PPGMode::HARDWARE) {

        // Initialize sensor before changing
        // the active acquisition mode.

        if (!sensor.begin()) {

            Serial.println(
                "[PPG MODE] Hardware initialization failed"
            );

            Serial.println(
                "[PPG MODE] Request rejected"
            );

            return false;
        }

        // Clear previous sensor samples
        sensor.reset();

        // Clear interpolation state
        resetResampler();

        Serial.println(
            "[PPG] Hardware Mode Active"
        );

        Serial.println(
            "[PPG] Source: MAX30102"
        );

        Serial.println(
            "[PPG] Resampling: 100 -> 125 Hz"
        );

    }

    // =====================================
    // SWITCH TO DATASET
    // =====================================

    else {

        // Stop hardware acquisition
        if (
            initialized &&
            previousMode == PPGMode::HARDWARE
        ) {

            sensor.stop();

            Serial.println(
                "[PPG MODE] MAX30102 stopped"
            );
        }

        // Clear interpolation state
        resetResampler();

        // Start dataset from sample index 0
        flashReader.begin();

        Serial.println(
            "[PPG] Dataset Mode Active"
        );
    }

    // =====================================
    // COMMIT ACTIVE MODE
    // =====================================

    activeMode.store(mode);

    initialized = true;

    Serial.printf(
        "[PPG MODE] Active: %s\n",
        mode == PPGMode::DATASET
            ? "DATASET"
            : "HARDWARE"
    );

    return true;
}


// =====================================
// GET ACTIVE MODE
// =====================================

PPGMode getPPGMode() {

    return activeMode.load();
}

// =====================================
// PPG SAMPLE ACQUISITION
// =====================================

bool readPPG(float &sample) {

    if (!initialized) {
        return false;
    }
    

    // =================================
    // DATASET MODE
    // =================================

    if (getPPGMode() == PPGMode::DATASET) {

        return flashReader.readSample(sample);
    }

    // =================================
    // HARDWARE MODE
    // =================================

    // Return pending resampled data
    if (pendingIndex < pendingCount) {

        sample = pending[pendingIndex++];

        return true;
    }

    // Read directly from MAX30102
    uint32_t red;
    uint32_t ir;

    if (!sensor.readSample(red, ir)) {

        return false;
    }

    // =================================
    // HR AND SPO2 PROCESSING
    // =================================

    pushPPGVitalsRaw(red, ir);

    // =================================
    // HARDWARE MONITORING
    // =================================

    static uint32_t lastPrint = 0;

    uint32_t now = millis();

    if (now - lastPrint >= 1000) {

        lastPrint = now;

        Serial.printf(
            "[HARDWARE] IR: %lu | RED: %lu\n",
            (unsigned long)ir,
            (unsigned long)red
        );
    }

    // =================================
    // POLARITY CORRECTION
    // =================================

    float current = static_cast<float>(ir);

    if (INVERT_PPG) {

        current = -current;
    }

    // =================================
    // INITIAL SAMPLE
    // =================================

    if (!previousValid) {

        previousValid = true;

        previous = current;

        phase = 4;

        sample = current;

        return true;
    }

    // =================================
    // LINEAR INTERPOLATION
    // =================================

    pendingIndex = 0;
    pendingCount = 0;

    while (phase <= 5) {

        float alpha = phase / 5.0f;

        pending[pendingCount++] =
            previous +
            alpha * (current - previous);

        phase += 4;
    }

    phase -= 5;

    previous = current;

    // Return resampled output
    sample = pending[pendingIndex++];

    return true;
}

// =====================================
// RESET ACQUISITION
// =====================================

void resetPPG() {

    if (getPPGMode() == PPGMode::DATASET) {

        flashReader.reset();

    } else {

        sensor.reset();

        resetResampler();
    }
}
