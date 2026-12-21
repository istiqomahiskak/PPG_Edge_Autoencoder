
#pragma once

#include <Arduino.h>

class PPGFlashReader {

public:

    void begin();

    bool readSample(float &sample);

    void reset();

    void printInfo() const;

    void testRead(size_t count) const;

    size_t getSampleCount() const;

    uint32_t getSampleRate() const;

    size_t getIndex() const;

private:

    size_t _index = 0;

};
