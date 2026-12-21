
#pragma once

#include <stdint.h>

// Sampling configuration
constexpr int PPG_FS = 125;
constexpr int PPG_WINDOW = 125;

// Encoder configuration
constexpr int PPG_LATENT_LENGTH = 8;
constexpr int PPG_LATENT_CHANNELS = 4;
constexpr int PPG_LATENT_SIZE = 32;

// Input quantization
constexpr float PPG_INPUT_SCALE =
    0.021571366116404533f;

constexpr int PPG_INPUT_ZERO_POINT = -14;

// Output quantization
constexpr float PPG_OUTPUT_SCALE =
    0.0078125f;

constexpr int PPG_OUTPUT_ZERO_POINT = 0;

// Normalization
constexpr float PPG_STD_FLOOR = 1e-4f;

// BLE packet configuration
constexpr int PPG_PACKET_BYTES = 52;
