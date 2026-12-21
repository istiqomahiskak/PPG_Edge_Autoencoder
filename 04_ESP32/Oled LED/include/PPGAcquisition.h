
#pragma once

#include "Config.h"

// Initialize acquisition module
bool initPPG();


// Select acquisition mode.
// Runtime switching requires task synchronization.
bool setPPGMode(PPGMode mode);

// Get current active mode
PPGMode getPPGMode();

// Read one PPG sample
bool readPPG(float &sample);

// Reset acquisition
void resetPPG();
