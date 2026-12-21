#pragma once
#include <Arduino.h>
#include "Config.h"

class BLECommunication {
public:
    void begin();
    void update();
    bool sendHeartRate(uint8_t bpm);
    bool sendPPGPacket(const uint8_t* packet, size_t length);
    bool isPPGSubscribed() const;
    bool isConnected() const;
    bool isSubscribed() const;
    void publishModeStatus(PPGMode mode, uint8_t status);
};
