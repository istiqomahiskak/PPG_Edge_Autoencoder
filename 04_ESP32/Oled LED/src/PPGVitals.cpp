
#include <Arduino.h>
#include <atomic>
#include <math.h>
#include <string.h>
#include <algorithm>

#include "Config.h"
#include "PPGAcquisition.h"
#include "PPGVitals.h"

// =====================================
// CONFIGURATION
// =====================================

static constexpr unsigned INPUT_FS = 125;
static constexpr unsigned HR_FS = 25;
static constexpr unsigned DECIMATION = 5;

// 8-second analysis window
static constexpr unsigned N = 200;

// Update every 1 second
static constexpr unsigned HOP = 25;

static constexpr uint32_t FINGER_ON = 20000;
static constexpr uint32_t FINGER_OFF = 15000;
static constexpr uint32_t ADC_CLIP = 260000;

static_assert(
    TARGET_SAMPLE_RATE == INPUT_FS,
    "HR estimation requires 125 Hz"
);

// =====================================
// DATA STRUCTURE
// =====================================

struct HRSample {

    float value;
    uint32_t sequence;
    bool valid;
};

// =====================================
// GLOBAL VARIABLES
// =====================================

static QueueHandle_t hrQueue = nullptr;

static std::atomic<uint32_t> latestHR{0};

static std::atomic<bool> fingerDetected{false};

// HR processing buffer
static float hrBuffer[N];

static unsigned count = 0;

// Downsampling variables
static float sampleSum = 0.0f;

static unsigned sampleCount = 0;

static bool groupValid = true;

static uint32_t sequence = 0;
static uint32_t expectedSequence = 0;

static bool sequenceValid = false;

static uint32_t lastDataTime = 0;

// =====================================
// INITIALIZATION
// =====================================

bool initPPGVitals() {

    if (hrQueue == nullptr) {

        hrQueue = xQueueCreate(
            64,
            sizeof(HRSample)
        );
    }

    if (hrQueue == nullptr) {

        return false;
    }

    resetPPGVitals();

    return true;
}

// =====================================
// RESET VITAL SIGNS
// =====================================

void resetPPGVitals() {

    // Clear existing HR queue
    if (hrQueue != nullptr) {

        xQueueReset(hrQueue);
    }

    // Reset latest results
    latestHR.store(0);

    fingerDetected.store(false);

    // Reset HR analysis buffer
    count = 0;

    // Reset downsampling variables
    sampleSum = 0.0f;

    sampleCount = 0;

    groupValid = true;

    // Reset sequence tracking
    sequence = 0;

    expectedSequence = 0;

    sequenceValid = false;

    // Reset timing
    lastDataTime = 0;

    // Clear analysis buffer
    for (unsigned i = 0; i < N; i++) {

        hrBuffer[i] = 0.0f;
    }

    Serial.println("[VITALS] Reset completed");
}

// =====================================
// HARDWARE FINGER DETECTION
// =====================================

void pushPPGVitalsRaw(
    uint32_t red,
    uint32_t ir
) {

    // RED is no longer used
    (void)red;

    bool finger = fingerDetected.load();

    if (
        ir >= ADC_CLIP ||
        ir < FINGER_OFF
    ) {

        finger = false;

    } else if (ir >= FINGER_ON) {

        finger = true;
    }

    fingerDetected.store(finger);

    if (!finger) {
        latestHR.store(0);
    }
}

// =====================================
// COMMON PPG INPUT
// DATASET AND HARDWARE
// 125 Hz -> 25 Hz
// =====================================

void pushPPGVitalsDataset(float ppg) {

    if (!hrQueue) return;

    bool valid = isfinite(ppg);

    if (
        getPPGMode() ==
        PPGMode::HARDWARE
    ) {

        valid =
            valid &&
            fingerDetected.load();
    }

    groupValid &= valid;

    if (valid) {
        sampleSum += ppg;
    }

    sampleCount++;

    if (sampleCount >= DECIMATION) {

        HRSample sample{

            sampleSum / DECIMATION,
            sequence++,
            groupValid
        };

        xQueueSend(
            hrQueue,
            &sample,
            0
        );

        sampleSum = 0.0f;
        sampleCount = 0;
        groupValid = true;
    }
}

// =====================================
// HR ESTIMATION
// ADAPTIVE PEAK DETECTION
// =====================================

static uint8_t estimateHeartRate() {

    float filtered[N];

    // =================================
    // LIGHT FILTERING FOR HR ONLY
    // =================================

    constexpr float HP_ALPHA = 0.93f;
    constexpr float LP_ALPHA = 0.55f;

    float previousInput = hrBuffer[0];
    float hp = 0.0f;
    float lp = 0.0f;

    for (unsigned i = 0; i < N; i++) {

        float input = hrBuffer[i];

        hp = HP_ALPHA * (
            hp +
            input -
            previousInput
        );

        previousInput = input;

        lp += LP_ALPHA * (hp - lp);

        filtered[i] = lp;
    }

    // Ignore filter startup transient
    constexpr unsigned START = 25;

    float mean = 0.0f;
    float variance = 0.0f;

    float maxValue = filtered[START];
    float minValue = filtered[START];

    for (unsigned i = START; i < N; i++) {

        mean += filtered[i];

        maxValue = fmaxf(
            maxValue,
            filtered[i]
        );

        minValue = fminf(
            minValue,
            filtered[i]
        );
    }

    mean /= (N - START);

    for (unsigned i = START; i < N; i++) {

        float diff = filtered[i] - mean;

        variance += diff * diff;
    }

    float rms = sqrtf(
        variance / (N - START)
    );

    if (
        !isfinite(rms) ||
        rms < 0.000001f
    ) {

        return 0;
    }

    // =================================
    // ADAPTIVE THRESHOLD
    // =================================

    float threshold = mean + 0.5f * rms;

    // Maximum supported HR: ~214 BPM
    constexpr unsigned MIN_INTERVAL = 7;

    // Minimum supported HR: 30 BPM
    constexpr unsigned MAX_INTERVAL = 50;

    unsigned peaks[32];

    unsigned peakCount = 0;

    // =================================
    // PEAK DETECTION
    // =================================

    for (
        unsigned i = START + 1;
        i < N - 1;
        i++
    ) {

        bool localMaximum =

            filtered[i] > filtered[i - 1] &&

            filtered[i] >= filtered[i + 1];

        if (
            !localMaximum ||
            filtered[i] < threshold
        ) {

            continue;
        }

        if (peakCount == 0) {

            peaks[peakCount++] = i;

            continue;
        }

        unsigned previousPeak =
            peaks[peakCount - 1];

        unsigned distance =
            i - previousPeak;

        // Reject nearby secondary peaks
        if (distance < MIN_INTERVAL) {

            if (
                filtered[i] >
                filtered[previousPeak]
            ) {

                peaks[peakCount - 1] = i;
            }

            continue;
        }

        if (peakCount < 32) {

            peaks[peakCount++] = i;
        }
    }

    // At least three detected pulses
    if (peakCount < 3) {

        return 0;
    }

    // =================================
    // INTER-BEAT INTERVAL
    // =================================

    float intervals[31];

    unsigned intervalCount = 0;

    for (
        unsigned i = 1;
        i < peakCount;
        i++
    ) {

        unsigned distance =
            peaks[i] - peaks[i - 1];

        if (
            distance >= MIN_INTERVAL &&
            distance <= MAX_INTERVAL
        ) {

            intervals[intervalCount++] =
                static_cast<float>(distance);
        }
    }

    if (intervalCount < 2) {

        return 0;
    }

    // =================================
    // MEDIAN INTER-BEAT INTERVAL
    // =================================

    std::sort(
        intervals,
        intervals + intervalCount
    );

    float medianInterval;

    if (intervalCount % 2 == 0) {

        medianInterval =

            (
                intervals[intervalCount / 2 - 1] +
                intervals[intervalCount / 2]
            ) / 2.0f;

    } else {

        medianInterval =
            intervals[intervalCount / 2];
    }

    if (medianInterval <= 0.0f) {

        return 0;
    }

    float bpm =
        60.0f * HR_FS /
        medianInterval;

    Serial.printf(
        "[HR DEBUG] Peaks=%u | "
        "RMS=%.3f | IBI=%.1f ms | "
        "BPM=%.2f\n",

        peakCount,
        rms,

        medianInterval *
            1000.0f / HR_FS,

        bpm
    );

    if (
        bpm < 30.0f ||
        bpm > 220.0f
    ) {

        return 0;
    }

    return static_cast<uint8_t>(
        lroundf(bpm)
    );
}

// =====================================
// HR PROCESSING TASK
// =====================================

void updatePPGVitals() {

    if (!hrQueue) return;

    HRSample sample{};

    while (
        xQueueReceive(
            hrQueue,
            &sample,
            0
        ) == pdTRUE
    ) {

        lastDataTime = millis();

        // Detect missing samples
        if (
            sequenceValid &&
            sample.sequence != expectedSequence
        ) {

            count = 0;

            latestHR.store(0);
        }

        sequenceValid = true;

        expectedSequence =
            sample.sequence + 1;

        // Reject invalid samples
        if (
            !sample.valid ||
            !isfinite(sample.value)
        ) {

            count = 0;

            latestHR.store(0);

            continue;
        }

        hrBuffer[count++] =
            sample.value;

        // =================================
        // ESTIMATE HEART RATE
        // =================================

        if (count == N) {

            uint8_t hr =
                estimateHeartRate();

            latestHR.store(hr);

            Serial.printf(
                "[HEART RATE] HR=%u BPM\n",
                unsigned(hr)
            );

            memmove(
                hrBuffer,
                hrBuffer + HOP,
                (N - HOP) *
                sizeof(float)
            );

            count = N - HOP;
        }
    }

    // No finger in hardware mode
    if (
        getPPGMode() ==
        PPGMode::HARDWARE &&
        !fingerDetected.load()
    ) {

        count = 0;

        latestHR.store(0);
    }

    // Invalidate stale measurement
    if (
        sequenceValid &&
        millis() - lastDataTime > 500
    ) {

        count = 0;

        sequenceValid = false;

        latestHR.store(0);
    }
}

// =====================================
// GET LATEST HEART RATE
// =====================================

PPGVitalsReading getPPGVitals() {

    return {

        static_cast<uint8_t>(
            latestHR.load()
        ),

        0  // SpO2 disabled
    };
}
