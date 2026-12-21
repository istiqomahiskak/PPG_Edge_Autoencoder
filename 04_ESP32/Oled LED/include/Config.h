
#pragma once

#include <stdint.h>

// ==============================
// PPG OPERATING MODE
// ==============================

enum class PPGMode : uint8_t {

    DATASET  = 0,
    HARDWARE = 1

};

// ==============================
// DEFAULT OPERATING MODE
// ==============================

static constexpr PPGMode DEFAULT_PPG_MODE =
    PPGMode::DATASET;



// ==============================
// MAX30102 HARDWARE CONFIGURATION
// ==============================

static constexpr uint8_t PPG_SDA_PIN = 8;
static constexpr uint8_t PPG_SCL_PIN = 9;

static constexpr uint32_t PPG_I2C_CLOCK = 100000;

static constexpr uint16_t HARDWARE_SAMPLE_RATE = 100;

static constexpr uint16_t TARGET_SAMPLE_RATE = 125;

static constexpr uint8_t PPG_SENSOR_ADDRESS = 0x57;

