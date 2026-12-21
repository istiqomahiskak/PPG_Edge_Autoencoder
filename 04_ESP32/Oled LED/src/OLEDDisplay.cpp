
#include "OLEDDisplay.h"
#include "PPGAcquisition.h"

#include <math.h>

// =====================================
// HARDWARE CONFIGURATION
// =====================================

#define SDA_PIN       17
#define SCL_PIN       18
#define OLED_ADDRESS  0x3C

// =====================================
// HEART BITMAP
// =====================================

static const uint8_t heartSmall[] PROGMEM = {

    0b00000000,
    0b01100110,
    0b11111111,
    0b11111111,
    0b01111110,
    0b00111100,
    0b00011000,
    0b00000000
};

static const uint8_t heartLarge[] PROGMEM = {

    0x00, 0x00,
    0x38, 0xE0,
    0x7D, 0xF0,
    0xFF, 0xF0,
    0xFF, 0xF0,
    0xFF, 0xF0,
    0x7F, 0xE0,
    0x3F, 0xC0,
    0x1F, 0x80,
    0x0F, 0x00,
    0x06, 0x00,
    0x00, 0x00
};

// =====================================
// CONSTRUCTOR
// =====================================

OLEDDisplay::OLEDDisplay()

    : display(
        WIDTH,
        HEIGHT,
        &Wire,
        -1,
        100000UL,
        100000UL
    ),

    ppgBuffer{} {

}

// =====================================
// INITIALIZATION
// =====================================

bool OLEDDisplay::begin() {

    if (
        !Wire.begin(
            SDA_PIN,
            SCL_PIN,
            100000
        )
    ) {

        return false;
    }

    Wire.beginTransmission(
        OLED_ADDRESS
    );

    if (
        Wire.endTransmission() != 0
    ) {

        return false;
    }

    if (
        !display.begin(
            SSD1306_SWITCHCAPVCC,
            OLED_ADDRESS,
            true,
            false
        )
    ) {

        return false;
    }

    display.clearDisplay();

    display.setTextColor(
        SSD1306_WHITE
    );

    display.setTextWrap(false);

    display.display();

    return true;
}

// =====================================
// ORIGINAL STARTUP SCREEN
// =====================================

void OLEDDisplay::startupScreen() {

    display.clearDisplay();

    display.setTextSize(2);

    display.setCursor(22, 5);

    display.print("PPG");

    display.setTextSize(1);

    display.setCursor(22, 25);

    display.print("SMART MONITOR");

    display.drawBitmap(
        58,
        36,
        heartLarge,
        12,
        12,
        SSD1306_WHITE
    );

    display.setCursor(19, 54);

    display.print("Initializing...");

    display.display();

    delay(1500);
}

// =====================================
// PPG RING BUFFER
// =====================================

void OLEDDisplay::pushPPG(float value) {

    if (!isfinite(value)) return;

    ppgBuffer[head] = value;

    head = (head + 1) % CAPACITY;

    if (count < CAPACITY) {

        count++;
    }
}

// =====================================
// HEADER
// =====================================

void OLEDDisplay::drawHeader() {

    display.setTextSize(1);

    display.setCursor(1, 2);

    display.print("PPG EDGE AI");

    display.drawFastHLine(
        0,
        12,
        WIDTH,
        SSD1306_WHITE
    );
}

// =====================================
// HEART ICON
// =====================================

void OLEDDisplay::drawHeart(float phase) {

    bool beating =

        phase >= 0.14f &&

        phase <= 0.34f;

    if (beating) {

        display.drawBitmap(
            72,
            0,
            heartLarge,
            12,
            12,
            SSD1306_WHITE
        );

    } else {

        display.drawBitmap(
            74,
            2,
            heartSmall,
            8,
            8,
            SSD1306_WHITE
        );
    }
}

// =====================================
// HEART RATE IN HEADER
// =====================================

void OLEDDisplay::drawHeartRate(float hr) {

    display.setTextSize(1);

    display.setCursor(86, 2);

    if (
        isfinite(hr) &&
        hr > 0
    ) {

        display.print(
            static_cast<int>(hr)
        );

    } else {

        display.print("--");
    }

    display.print(" BPM");
}

// =====================================
// SPO2 DISABLED
// =====================================

void OLEDDisplay::drawSpO2(float spo2) {

    // Retained for header compatibility
    (void)spo2;
}

// =====================================
// LARGE PPG WAVEFORM
// =====================================

void OLEDDisplay::drawWaveform() {

    constexpr int GRAPH_TOP = 15;

    constexpr int GRAPH_BOTTOM = 62;

    constexpr int GRAPH_HEIGHT =

        GRAPH_BOTTOM - GRAPH_TOP;

    if (count < 2) {

        display.setTextSize(1);

        display.setCursor(16, 35);

        display.print("Acquiring PPG...");

        return;
    }

    // Oldest available sample
    unsigned start =

        (head + CAPACITY - count) %
        CAPACITY;

    // =================================
    // DYNAMIC AUTOSCALING
    // =================================

    float minValue = ppgBuffer[start];

    float maxValue = minValue;

    for (
        unsigned i = 1;
        i < count;
        i++
    ) {

        float value =

            ppgBuffer[
                (start + i) %
                CAPACITY
            ];

        minValue = fminf(
            minValue,
            value
        );

        maxValue = fmaxf(
            maxValue,
            value
        );
    }

    float minRange =

        getPPGMode() ==
        PPGMode::HARDWARE

        ? 100.0f

        : 0.0001f;

    float range =
        maxValue - minValue;

    if (range < minRange) {

        float center =

            (minValue + maxValue) /
            2.0f;

        minValue =
            center - minRange / 2.0f;

        maxValue =
            center + minRange / 2.0f;

        range = minRange;
    }

    // =================================
    // DOTTED CENTER REFERENCE LINE
    // =================================

    int centerY =

        (GRAPH_TOP + GRAPH_BOTTOM) /
        2;

    for (int x = 0; x < WIDTH; x += 4) {

        display.drawPixel(
            x,
            centerY,
            SSD1306_WHITE
        );
    }

    // =================================
    // DRAW WAVEFORM
    // =================================

    int previousY = GRAPH_BOTTOM;

    for (
        int x = 0;
        x < WIDTH;
        x++
    ) {

        unsigned index =

            x * (count - 1) /
            (WIDTH - 1);

        float value =

            ppgBuffer[
                (start + index) %
                CAPACITY
            ];

        float normalized =

            (value - minValue) /
            range;

        int y =

            GRAPH_BOTTOM -

            static_cast<int>(
                normalized *
                GRAPH_HEIGHT
            );

        y = constrain(
            y,
            GRAPH_TOP,
            GRAPH_BOTTOM
        );

        if (x > 0) {

            display.drawLine(
                x - 1,
                previousY,
                x,
                y,
                SSD1306_WHITE
            );
        }

        previousY = y;
    }
}

// =====================================
// MAIN DISPLAY RENDERER
// =====================================

void OLEDDisplay::update(

    float heartRate,

    float spo2,

    float cardiacPhase

) {

    // SpO2 is no longer displayed
    (void)spo2;

    display.clearDisplay();

    // Single-line header
    drawHeader();

    drawHeart(

        heartRate > 0

        ? cardiacPhase

        : 0.0f
    );

    drawHeartRate(heartRate);

    // Full-height PPG waveform
    drawWaveform();

    display.display();
}
