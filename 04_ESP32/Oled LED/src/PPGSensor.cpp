
#include <Arduino.h>
#include <Wire.h>
#include <MAX30105.h>

#include "Config.h"
#include "PPGSensor.h"

// =====================================
// SENSOR OBJECT
// =====================================

static MAX30105 sensor;

static bool sensorReady = false;

// =====================================
// INITIALIZATION
// =====================================

bool PPGSensor::begin() {

    sensorReady = false;

    if (!Wire1.begin(PPG_SDA_PIN, PPG_SCL_PIN, PPG_I2C_CLOCK)) return false;

    Wire1.setClock(PPG_I2C_CLOCK);
    delay(200);

    Serial.println("===== I2C SCANNER =====");

    int devices = 0;

    for (uint8_t address = 1; address < 127; address++) {

        Wire1.beginTransmission(address);

        uint8_t error = Wire1.endTransmission();

        if (error == 0) {

            Serial.printf(
                "Device found: 0x%02X\n",
                address
            );

            devices++;
        }
    }

    Serial.printf("Total devices: %d\n", devices);

    Serial.printf(
        "SDA: %d | SCL: %d\n",
        digitalRead(PPG_SDA_PIN),
        digitalRead(PPG_SCL_PIN)
    );

    Serial.println("=======================");

    if (!sensor.begin(
        Wire1,
        PPG_I2C_CLOCK,
        PPG_SENSOR_ADDRESS
    )) {

        Serial.println(
            "[MAX30102] Sensor Not Found"
        );

        return false;
    }

    sensor.setup(
        60,                    // LED power
        1,                     // Sample averaging
        2,                     // RED + IR
        HARDWARE_SAMPLE_RATE,  // 100 Hz
        411,                   // Pulse width
        4096                   // ADC range
    );

    sensor.setPulseAmplitudeRed(25);
    sensor.setPulseAmplitudeIR(30);

    sensor.clearFIFO();
    sensorReady = true;

    Serial.println();
    Serial.println("===== MAX30102 =====");

    Serial.println(
        "Sensor Initialization: OK"
    );

    Serial.print("Sampling Rate: ");
    Serial.print(HARDWARE_SAMPLE_RATE);
    Serial.println(" Hz");

    Serial.println("Channels: RED + IR");
    Serial.println("I2C: Wire1");
    Serial.println("====================");

    return true;
}

// =====================================
// RAW SAMPLE ACQUISITION
// =====================================

bool PPGSensor::readSample(
    uint32_t &red,
    uint32_t &ir
) {

    if (!sensorReady) {

        return false;

    }

    if (!sensor.available()) {

        sensor.check();

    }

    if (!sensor.available()) {

        return false;

    }

    red = sensor.getFIFORed();
    ir  = sensor.getFIFOIR();

    sensor.nextSample();

    return true;
}

// =====================================
// RESET SENSOR
// =====================================

void PPGSensor::reset() {

    if (sensorReady) {

        while (sensor.available()) {
            sensor.nextSample();
        }

        sensor.clearFIFO();

    }

}

// =====================================
// STOP ACQUISITION
// =====================================

void PPGSensor::stop() {

    if (sensorReady) {

        sensor.shutDown();

        sensorReady = false;

    }

}
