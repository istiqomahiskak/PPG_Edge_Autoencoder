
#pragma once

#include <Arduino.h>
#include "Config.h"

bool startMonitorTasks();

// Request runtime PPG source switching
bool requestPPGMode(PPGMode mode);

// Check switching status
bool isPPGModeSwitching();
