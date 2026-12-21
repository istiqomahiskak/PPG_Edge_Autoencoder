
#pragma once

#include <stdint.h>

class PPGSensor {

public:

    bool begin();

    bool readSample(
        uint32_t &red,
        uint32_t &ir
    );

    void reset();

    void stop();

};
