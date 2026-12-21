
#include "PPGSimulator.h"
#include <math.h>

// =================================
// CONSTRUCTOR
// =================================

PPGSimulator::PPGSimulator()
    : heartRate(78.0f),
      spo2(98.0f),
      phase(0.0f),
      ppg(0.0f),
      lastSample(0) {
}

// =================================
// INITIALIZATION
// =================================

void PPGSimulator::begin() {

    lastSample = millis();
    phase = 0.0f;
    ppg = 0.0f;
}

// =================================
// GAUSSIAN FUNCTION
// =================================

float PPGSimulator::gaussian(
    float x,
    float mean,
    float sigma
) {

    float z = (x - mean) / sigma;

    return expf(-z * z);
}

// =================================
// PPG GENERATION
// =================================

float PPGSimulator::generatePPG(float p) {

    float systolic =
        0.85f * gaussian(p, 0.24f, 0.085f);

    float diastolic =
        0.23f * gaussian(p, 0.49f, 0.095f);

    float decay =
        0.12f * gaussian(p, 0.65f, 0.18f);

    return constrain(
        systolic + diastolic + decay,
        0.0f,
        1.0f
    );
}

// =================================
// UPDATE SIMULATION
// =================================

bool PPGSimulator::update() {

    unsigned long now = millis();

    if (now - lastSample < SAMPLE_INTERVAL) {
        return false;
    }

    float dt =
        (now - lastSample) / 1000.0f;

    lastSample = now;

    phase += dt * heartRate / 60.0f;
    phase = fmodf(phase, 1.0f);

    ppg = generatePPG(phase);

    return true;
}

// =================================
// GETTERS
// =================================

float PPGSimulator::getPPG() const {
    return ppg;
}

float PPGSimulator::getHeartRate() const {
    return heartRate;
}

float PPGSimulator::getSpO2() const {
    return spo2;
}

float PPGSimulator::getPhase() const {
    return phase;
}

// =================================
// SETTERS
// =================================

void PPGSimulator::setHeartRate(float bpm) {

    heartRate = constrain(
        bpm, 30.0f, 220.0f
    );
}

void PPGSimulator::setSpO2(float value) {

    spo2 = constrain(
        value, 0.0f, 100.0f
    );
}
