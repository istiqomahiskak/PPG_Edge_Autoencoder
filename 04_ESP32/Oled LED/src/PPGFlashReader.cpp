
#include "PPGFlashReader.h"
#include "PPGDataset.h"

void PPGFlashReader::begin() {

    _index = 0;

    printInfo();

}

bool PPGFlashReader::readSample(float &sample) {

    if (PPG_DATASET_SIZE == 0) {
        return false;
    }

    // Read float from flash memory
    sample = pgm_read_float(
        &PPG_DATASET[_index]
    );

    _index++;

    // Circular dataset playback
    if (_index >= PPG_DATASET_SIZE) {
        _index = 0;
    }

    return true;

}

void PPGFlashReader::reset() {

    _index = 0;

}

size_t PPGFlashReader::getSampleCount() const {

    return PPG_DATASET_SIZE;

}

uint32_t PPGFlashReader::getSampleRate() const {

    return PPG_SAMPLE_RATE;

}

size_t PPGFlashReader::getIndex() const {

    return _index;

}

void PPGFlashReader::printInfo() const {

    Serial.println();
    Serial.println("===== PPG DATASET =====");

    Serial.printf(
        "Total samples : %u\n",
        (unsigned int)PPG_DATASET_SIZE
    );

    Serial.printf(
        "Sampling rate : %u Hz\n",
        (unsigned int)PPG_SAMPLE_RATE
    );

    Serial.printf(
        "Dataset size  : %u bytes\n",
        (unsigned int)sizeof(PPG_DATASET)
    );

    Serial.printf(
        "Duration      : %.3f seconds\n",
        (float)PPG_DATASET_SIZE /
        PPG_SAMPLE_RATE
    );

    Serial.println("=======================");

}

void PPGFlashReader::testRead(size_t count) const {

    if (count > PPG_DATASET_SIZE) {
        count = PPG_DATASET_SIZE;
    }

    Serial.println();
    Serial.println("===== FLASH READ TEST =====");

    for (size_t i = 0; i < count; i++) {

        float sample = pgm_read_float(
            &PPG_DATASET[i]
        );

        Serial.printf(
            "Sample[%u] = %.6f\n",
            (unsigned int)i,
            sample
        );

    }

    Serial.println("===========================");

}
