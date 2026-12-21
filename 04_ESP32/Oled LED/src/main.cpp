
#include <Arduino.h>
#include "MonitorTasks.h"
#include "Config.h"
void setup() {

    Serial.begin(115200);

    delay(1000);

    Serial.println();
    Serial.println("========================");
    Serial.println("PPG EDGE AI SYSTEM");
    Serial.println("Multithreaded Processing");
    Serial.println("========================");

    Serial.print("Default PPG Mode: ");

    if (DEFAULT_PPG_MODE == PPGMode::DATASET) {
        Serial.println("DATASET");
    } else {
        Serial.println("HARDWARE");
    }


    if (!startMonitorTasks()) {

        Serial.println("ERROR: System initialization failed!");

    } else {

        Serial.println("System initialization successful!");
        Serial.println("PPG MODE CONTROL: BLE");

    }
}

void loop() {
    vTaskDelay(pdMS_TO_TICKS(1000));
}
