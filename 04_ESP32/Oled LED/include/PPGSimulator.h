
#ifndef PPG_SIMULATOR_H
#define PPG_SIMULATOR_H

#include <Arduino.h>

class PPGSimulator {

public:
    PPGSimulator();

    void begin();
    bool update();

    float getPPG() const;
    float getHeartRate() const;
    float getSpO2() const;
    float getPhase() const;

    void setHeartRate(float bpm);
    void setSpO2(float value);

private:
    float heartRate;
    float spo2;
    float phase;
    float ppg;

    unsigned long lastSample;

    static constexpr unsigned long
        SAMPLE_INTERVAL = 30;

    float gaussian(
        float x,
        float mean,
        float sigma
    );

    float generatePPG(float phase);
};

#endif
