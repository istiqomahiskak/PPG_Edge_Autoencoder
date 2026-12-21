
#ifndef OLED_DISPLAY_H
#define OLED_DISPLAY_H

#include <Arduino.h>
#include <Wire.h>
#include <Adafruit_GFX.h>
#include <Adafruit_SSD1306.h>

class OLEDDisplay {

public:
    OLEDDisplay();

    bool begin();
    void startupScreen();
    void pushPPG(float value);

    void resetWaveform() {

        head = 0;

        count = 0;
    }

    void update(
        float heartRate,
        float spo2,
        float cardiacPhase
    );

private:
    static constexpr int WIDTH = 128;
    static constexpr int HEIGHT = 64;

    Adafruit_SSD1306 display;

    static constexpr unsigned CAPACITY = 250;
    float ppgBuffer[CAPACITY];
    unsigned head = 0, count = 0;

    void drawHeader();
    void drawHeart(float phase);
    void drawHeartRate(float hr);
    void drawSpO2(float spo2);
    void drawWaveform();
};

#endif
