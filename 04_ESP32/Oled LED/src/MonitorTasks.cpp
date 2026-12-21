#include <Arduino.h>
#include <atomic>
#include <math.h>
#include <freertos/event_groups.h>

#include "MonitorTasks.h"
#include "MonitorData.h"

#include "PPGFlashReader.h"
#include "PPGPreprocessing.h"
#include "OLEDDisplay.h"
#include "BLECommunication.h"

#include "PPGWindow.h"
#include "PPGEncoder.h"
#include "PPGPacket.h"
#include "PPGAcquisition.h"
#include "PPGVitals.h"

// =====================================
// TASK FORWARD DECLARATIONS
// =====================================

static void TaskAcquisition(void* parameter);
static void TaskPreprocessing(void* parameter);
static void TaskEncoder(void* parameter);
static void TaskDisplay(void* parameter);
static void TaskBLE(void* parameter);

// =====================================
// CONFIGURATION
// =====================================

static constexpr uint32_t DISPLAY_INTERVAL = 100;
static constexpr uint32_t BLE_INTERVAL = 1000;

static constexpr size_t RAW_QUEUE_SIZE = 128;
static constexpr size_t DISPLAY_QUEUE_SIZE = 128;

static constexpr uint32_t DISPLAY_DECIMATION = 1;

static constexpr size_t ENCODER_QUEUE_SIZE = 2;
static constexpr size_t LATENT_QUEUE_SIZE = 4;

// =====================================
// MODULE OBJECTS
// =====================================

static bool oledReady = false;

static PPGPreprocessing preprocessing;

static OLEDDisplay oled;
static BLECommunication ble;
static PPGEncoder encoder;

// =====================================
// FREERTOS QUEUES
// =====================================

static QueueHandle_t rawQueue = nullptr;
static QueueHandle_t displayQueue = nullptr;
static QueueHandle_t bleQueue = nullptr;
static QueueHandle_t encoderQueue = nullptr;
static QueueHandle_t latentQueue = nullptr;

// Cooperative pause: one acknowledgement bit per worker.
static EventGroupHandle_t modeEvents = nullptr;
static constexpr EventBits_t PAUSE_ACQUISITION = BIT0;
static constexpr EventBits_t PAUSE_PREPROCESSING = BIT1;
static constexpr EventBits_t PAUSE_ENCODER = BIT2;
static constexpr EventBits_t PAUSE_DISPLAY = BIT3;
static constexpr EventBits_t ALL_TASKS_PAUSED =
    PAUSE_ACQUISITION | PAUSE_PREPROCESSING |
    PAUSE_ENCODER | PAUSE_DISPLAY;
static std::atomic<bool> pauseRequested{false};
static std::atomic<bool> switchingMode{false};
static constexpr int NO_MODE_REQUEST = -1;
static std::atomic<int> requestedMode{NO_MODE_REQUEST};
static std::atomic<bool> tasksReady{false};

// =====================================
// PERFORMANCE COUNTERS
// =====================================

static std::atomic<uint32_t> acquiredSamples{0};
static std::atomic<uint32_t> processedSamples{0};
static std::atomic<uint32_t> droppedSamples{0};

static std::atomic<uint32_t> displayDropped{0};

static std::atomic<uint32_t> encodedWindows{0};
static std::atomic<uint32_t> droppedWindows{0};
static std::atomic<uint32_t> failedInference{0};

static std::atomic<uint32_t> lastInferenceUs{0};
static std::atomic<uint32_t> maxInferenceUs{0};

static std::atomic<uint32_t> droppedLatent{0};

static std::atomic<uint32_t> validPackets{0};
static std::atomic<uint32_t> invalidPackets{0};

static std::atomic<uint32_t> ppgTxSuccess{0};
static std::atomic<uint32_t> ppgTxFailed{0};
static std::atomic<uint32_t> ppgTxSkipped{0};

bool requestPPGMode(PPGMode mode) {
    if (!tasksReady.load() || modeEvents == nullptr ||
        (mode != PPGMode::DATASET && mode != PPGMode::HARDWARE)) {
        return false;
    }
    bool expected = false;
    if (!switchingMode.compare_exchange_strong(expected, true)) {
        return false;
    }
    requestedMode.store(static_cast<int>(mode));
    return true;
}

bool isPPGModeSwitching() {
    return switchingMode.load();
}

static bool waitIfPaused(EventBits_t taskBit) {
    if (!pauseRequested.load()) return false;
    xEventGroupSetBits(modeEvents, taskBit);
    while (pauseRequested.load()) vTaskDelay(1);
    xEventGroupClearBits(modeEvents, taskBit);
    return true;
}

static bool waitForWorkersToResume() {
    const TickType_t start = xTaskGetTickCount();
    while (xEventGroupGetBits(modeEvents) & ALL_TASKS_PAUSED) {
        if (xTaskGetTickCount() - start >= pdMS_TO_TICKS(2000)) {
            Serial.println("[MODE SWITCH] Resume acknowledgement timeout");
            return false;
        }
        vTaskDelay(1);
    }
    return true;
}

// Called exclusively by TaskBLE, not by the request producer.
static bool performModeSwitch(PPGMode newMode) {
    if (newMode == getPPGMode()) {
        Serial.println("[MODE SWITCH] Already active");
        return true;
    }
    if (!waitForWorkersToResume()) return false;

    Serial.println("[MODE SWITCH] Pausing pipeline...");
    pauseRequested.store(true);
    const EventBits_t bits = xEventGroupWaitBits(
        modeEvents, ALL_TASKS_PAUSED, pdFALSE, pdTRUE,
        pdMS_TO_TICKS(2000));
    if ((bits & ALL_TASKS_PAUSED) != ALL_TASKS_PAUSED) {
        Serial.println("[MODE SWITCH] Pause timeout");
        pauseRequested.store(false);
        waitForWorkersToResume();
        return false;
    }
    Serial.println("[MODE SWITCH] All workers paused");
    const bool success = setPPGMode(newMode);
    if (success) {
        xQueueReset(rawQueue);
        xQueueReset(displayQueue);
        xQueueReset(bleQueue);
        xQueueReset(encoderQueue);
        xQueueReset(latentQueue);
        preprocessing.discardPartialWindow();
        resetPPGVitals();
        oled.resetWaveform();
        Serial.println("[MODE SWITCH] Pipeline reset completed");
    } else {
        Serial.println("[MODE SWITCH] Source change failed; keeping previous source");
    }
    pauseRequested.store(false);
    const bool resumed = waitForWorkersToResume();
    if (resumed) Serial.println("[MODE SWITCH] Pipeline resumed");
    Serial.printf("[MODE SWITCH] Active: %s\n",
        getPPGMode() == PPGMode::DATASET ? "DATASET" : "HARDWARE");
    return success && resumed;
}

// =====================================
// TASK 1 — PPG ACQUISITION
// =====================================

static void TaskAcquisition(void* parameter) {

    Serial.printf(
        "[Acquisition] Core: %d\n",
        xPortGetCoreID()
    );

    const uint32_t fs = TARGET_SAMPLE_RATE;

    configASSERT(fs > 0);

    const TickType_t samplingPeriod =
        pdMS_TO_TICKS(1000 / fs);

    configASSERT(samplingPeriod > 0);

    TickType_t lastWakeTime =
        xTaskGetTickCount();

    uint32_t sampleIndex = 0;

    for (;;) {
        if (waitIfPaused(PAUSE_ACQUISITION)) {
            lastWakeTime = xTaskGetTickCount();
        }

        float sample = 0.0f;

        const bool hardware =
            getPPGMode() == PPGMode::HARDWARE;

        while (!pauseRequested.load() && readPPG(sample)) {

            RawPPGData data{};

            data.timestamp = micros();

            data.sampleIndex = sampleIndex++;

            data.ppg = sample;

            acquiredSamples.fetch_add(1);

            if (
                xQueueSend(
                    rawQueue,
                    &data,
                    0
                ) != pdTRUE
            ) {

                droppedSamples.fetch_add(1);
            }

            // Dataset mode: one sample per interval
            if (!hardware) {
                break;
            }
        }

        if (hardware) {

            vTaskDelay(1);

        } else {

            vTaskDelayUntil(
                &lastWakeTime,
                samplingPeriod
            );
        }
    }
}

// =====================================
// TASK 2 — PPG PREPROCESSING
// =====================================

static void TaskPreprocessing(void* parameter) {

    Serial.printf(
        "[Preprocessing] Core: %d\n",
        xPortGetCoreID()
    );

    RawPPGData rawData{};

    MonitorData data{};

    PPGWindow encoderWindow{};

    uint32_t displayCounter = 0;

    uint32_t expectedIndex = 0;

    for (;;) {
        if (waitIfPaused(PAUSE_PREPROCESSING)) {
            displayCounter = 0;
        }

        if (
            xQueueReceive(
                rawQueue,
                &rawData,
                pdMS_TO_TICKS(20)
            ) != pdTRUE
        ) {

            continue;
        }

        // =================================
        // SAMPLE CONTINUITY
        // =================================

        if (
            rawData.sampleIndex != expectedIndex
        ) {

            preprocessing.discardPartialWindow();
        }

        expectedIndex =
            rawData.sampleIndex + 1;

        // =================================
        // PPG PREPROCESSING
        // =================================

        float processedPPG =
            preprocessing.process(rawData.ppg);

        // =================================
        // AUTOENCODER INPUT PREPARATION
        // =================================

        if (
            preprocessing.addSample(
                processedPPG,
                rawData.timestamp,
                encoderWindow
            )
        ) {

            if (
                xQueueSend(
                    encoderQueue,
                    &encoderWindow,
                    0
                ) != pdTRUE
            ) {

                droppedWindows.fetch_add(1);
            }
        }

        // =================================
        // DATASET HEART RATE INPUT
        // =================================

        // Common HR estimation input
        // Used for dataset and hardware modes

        pushPPGVitalsDataset(rawData.ppg);

        // =================================
        // GET ACTUAL VITAL SIGNS
        // =================================

        PPGVitalsReading vitals =
            getPPGVitals();

        // =================================
        // PREPARE MONITOR DATA
        // =================================

        data.timestamp = rawData.timestamp;

        // Preserve original corrected waveform
        data.ppg = rawData.ppg;

        data.heartRate = vitals.hr;

        data.spo2 = 0;

        // =================================
        // HEART ANIMATION
        // =================================

        if (vitals.hr > 0) {

            float beatPeriod =
                60000.0f / vitals.hr;

            data.phase =
                fmodf(
                    static_cast<float>(millis()),
                    beatPeriod
                ) / beatPeriod;

        } else {

            data.phase = 0.0f;
        }

        // =================================
        // OLED DOWNSAMPLING
        // =================================

        displayCounter++;

        if (
            displayCounter >= DISPLAY_DECIMATION
        ) {

            displayCounter = 0;

            if (
                oledReady &&
                xQueueSend(
                    displayQueue,
                    &data,
                    0
                ) != pdTRUE
            ) {

                displayDropped.fetch_add(1);
            }
        }

        // =================================
        // BLE LATEST DATA
        // =================================

        xQueueOverwrite(
            bleQueue,
            &data
        );

        processedSamples.fetch_add(1);
    }
}

// =====================================
// TASK 3 — OLED DISPLAY
// =====================================

static void TaskDisplay(void* parameter) {

    Serial.printf(
        "[Display] Core: %d\n",
        xPortGetCoreID()
    );

    MonitorData data{};

    TickType_t lastWakeTime =
        xTaskGetTickCount();

    for (;;) {
        if (waitIfPaused(PAUSE_DISPLAY)) {
            lastWakeTime = xTaskGetTickCount();
        }

        bool received = false;

        for (
            size_t i = 0;
            i < DISPLAY_QUEUE_SIZE;
            i++
        ) {

            if (
                xQueueReceive(
                    displayQueue,
                    &data,
                    0
                ) != pdTRUE
            ) {

                break;
            }

            oled.pushPPG(data.ppg);

            received = true;
        }

        if (received && oledReady) {

            oled.update(
                data.heartRate,
                data.spo2,
                data.phase
            );
        }

        vTaskDelayUntil(
            &lastWakeTime,
            pdMS_TO_TICKS(DISPLAY_INTERVAL)
        );
    }
}

// =====================================
// TASK 4 — BLE COMMUNICATION
// =====================================

static void TaskBLE(void* parameter) {

    Serial.printf(
        "[BLE] Core: %d\n",
        xPortGetCoreID()
    );

    PPGLatent latentData{};

    uint8_t packet[PPG_PACKET_BYTES];

    uint32_t lastSend = millis();

    uint32_t lastAcquired = 0;

    uint32_t lastProcessed = 0;

    for (;;) {

        // =================================
        // BLE CONNECTION MANAGEMENT
        // =================================

        ble.update();

        const int modeRequest = requestedMode.exchange(NO_MODE_REQUEST);
        if (modeRequest != NO_MODE_REQUEST) {
            // Notify the old active source before pausing workers.
            ble.publishModeStatus(getPPGMode(), 1);
            const PPGMode target = static_cast<PPGMode>(modeRequest);
            const bool success = performModeSwitch(target);
            Serial.printf("[MODE SWITCH RESULT] %s\n", success ? "SUCCESS" : "FAILED");
            // Publish the actual source before sending any more PPG packets.
            ble.publishModeStatus(getPPGMode(), success ? 0 : 2);
            switchingMode.store(false);
            lastSend = millis();
            lastAcquired = acquiredSamples.load();
            lastProcessed = processedSamples.load();
        }

        // =================================
        // VITAL SIGNS PROCESSING
        // =================================

        updatePPGVitals();

        // =================================
        // COMPRESSED PPG PACKET PROCESSING
        // =================================

        if (
            xQueueReceive(
                latentQueue,
                &latentData,
                0
            ) == pdTRUE
        ) {

            bool built = PPGPacket::build(
                latentData,
                packet,
                sizeof(packet)
            );

            if (
                built &&
                PPGPacket::validate(
                    packet,
                    sizeof(packet)
                )
            ) {

                validPackets.fetch_add(1);

                Serial.printf(

                    "[PPG PACKET] Seq: %lu | "
                    "Size: %u B | CRC: OK\n",

                    (unsigned long)
                        latentData.sequence,

                    (unsigned int)
                        sizeof(packet)
                );

                // =============================
                // BLE PACKET TRANSMISSION
                // =============================

                if (
                    ble.isConnected() &&
                    ble.isPPGSubscribed()
                ) {

                    if (
                        ble.sendPPGPacket(
                            packet,
                            sizeof(packet)
                        )
                    ) {

                        ppgTxSuccess.fetch_add(1);

                    } else {

                        ppgTxFailed.fetch_add(1);
                    }

                } else {

                    ppgTxSkipped.fetch_add(1);
                }

            } else {

                invalidPackets.fetch_add(1);

                Serial.println(
                    "PPG packet validation failed!"
                );
            }
        }

        // =================================
        // PERIODIC MONITORING
        // =================================

        uint32_t now = millis();

        if (now - lastSend >= BLE_INTERVAL) {

            lastSend = now;

            // =============================
            // GET LATEST VITAL SIGNS
            // =============================

            PPGVitalsReading vitals =
                getPPGVitals();

            // =============================
            // HARDWARE MODE
            // =============================

            // Send heart rate in both modes
            if (
                ble.isConnected() &&
                vitals.hr > 0
            ) {

                ble.sendHeartRate(vitals.hr);
            }

            // DATASET MODE:
            // HR is displayed on OLED.
            // Independent BLE HR transmission
            // will be integrated separately.

            // =============================
            // ACQUISITION PERFORMANCE
            // =============================

            uint32_t acquired =
                acquiredSamples.load();

            uint32_t processed =
                processedSamples.load();

            Serial.printf(

                "ACQ: %lu | "
                "PROC: %lu | "
                "DROP: %lu | "
                "OLED_DROP: %lu | "
                "QUEUE: %u\n",

                (unsigned long)
                    (acquired - lastAcquired),

                (unsigned long)
                    (processed - lastProcessed),

                (unsigned long)
                    droppedSamples.load(),

                (unsigned long)
                    displayDropped.load(),

                (unsigned int)
                    uxQueueMessagesWaiting(rawQueue)
            );

            // =============================
            // ENCODER PERFORMANCE
            // =============================

            Serial.printf(

                "ENC: %lu | "
                "ENC_DROP: %lu | "
                "ENC_FAIL: %lu | "
                "INF_LAST: %.3f ms | "
                "INF_MAX: %.3f ms | "
                "ENC_QUEUE: %u\n",

                (unsigned long)
                    encodedWindows.load(),

                (unsigned long)
                    droppedWindows.load(),

                (unsigned long)
                    failedInference.load(),

                lastInferenceUs.load() /
                    1000.0f,

                maxInferenceUs.load() /
                    1000.0f,

                (unsigned int)
                    uxQueueMessagesWaiting(
                        encoderQueue
                    )
            );

            // =============================
            // PACKET PERFORMANCE
            // =============================

            Serial.printf(

                "PKT_OK: %lu | "
                "PKT_FAIL: %lu | "
                "LATENT_DROP: %lu | "
                "LATENT_QUEUE: %u\n",

                (unsigned long)
                    validPackets.load(),

                (unsigned long)
                    invalidPackets.load(),

                (unsigned long)
                    droppedLatent.load(),

                (unsigned int)
                    uxQueueMessagesWaiting(
                        latentQueue
                    )
            );

            // =============================
            // BLE PERFORMANCE
            // =============================

            Serial.printf(

                "PPG_TX: %lu | "
                "PPG_FAIL: %lu | "
                "PPG_SKIP: %lu | "
                "PPG_SUB: %d\n",

                (unsigned long)
                    ppgTxSuccess.load(),

                (unsigned long)
                    ppgTxFailed.load(),

                (unsigned long)
                    ppgTxSkipped.load(),

                ble.isPPGSubscribed() ? 1 : 0
            );

            // =============================
            // VITAL SIGNS MONITORING
            // =============================

            Serial.print("[MONITOR] MODE: ");

            if (
                getPPGMode() ==
                PPGMode::HARDWARE
            ) {

                Serial.print("HARDWARE");

            } else {

                Serial.print("DATASET");
            }

            Serial.print(" | HR: ");

            if (vitals.hr > 0) {

                Serial.print(vitals.hr);
                Serial.print(" BPM");

            } else {

                Serial.print("--");
            }

            Serial.println();

            lastAcquired = acquired;

            lastProcessed = processed;
        }

        vTaskDelay(pdMS_TO_TICKS(20));
    }
}

// =====================================
// TASK 5 — PPG AUTOENCODER
// =====================================

static void TaskEncoder(void* parameter) {

    Serial.printf(
        "[Encoder] Core: %d\n",
        xPortGetCoreID()
    );

    PPGWindow inputWindow{};

    PPGLatent outputLatent{};

    for (;;) {
        waitIfPaused(PAUSE_ENCODER);

        if (
            xQueueReceive(
                encoderQueue,
                &inputWindow,
                pdMS_TO_TICKS(20)
            ) != pdTRUE
        ) {

            continue;
        }

        // =================================
        // RUN INT8 ENCODER
        // =================================

        if (
            !encoder.encode(
                inputWindow,
                outputLatent
            )
        ) {

            failedInference.fetch_add(1);

            continue;
        }

        // =================================
        // PERFORMANCE MONITORING
        // =================================

        encodedWindows.fetch_add(1);

        uint32_t inferenceUs =
            outputLatent.inferenceTimeUs;

        lastInferenceUs.store(inferenceUs);

        if (
            inferenceUs >
            maxInferenceUs.load()
        ) {

            maxInferenceUs.store(
                inferenceUs
            );
        }

        uint32_t processingLatencyUs =
            micros() - inputWindow.timestamp;

        // =================================
        // SEND LATENT TO BLE TASK
        // =================================

        if (
            xQueueSend(
                latentQueue,
                &outputLatent,
                0
            ) != pdTRUE
        ) {

            droppedLatent.fetch_add(1);
        }

        Serial.printf(

            "[ENCODER] Seq: %lu | "
            "Inference: %.3f ms | "
            "Latency: %.3f ms\n",

            (unsigned long)
                outputLatent.sequence,

            inferenceUs / 1000.0f,

            processingLatencyUs / 1000.0f
        );
    }
}

// =====================================
// START FREERTOS TASKS
// =====================================

bool startMonitorTasks() {

    // =================================
    // PPG INITIALIZATION
    // =================================

    if (!initPPG()) {

        Serial.println(
            "[ERROR] PPG Initialization Failed"
        );

        return false;
    }

    // =================================
    // PREPROCESSING INITIALIZATION
    // =================================

    preprocessing.begin();

    // =================================
    // VITAL SIGNS INITIALIZATION
    // =================================

    if (!initPPGVitals()) {

        Serial.println(
            "[ERROR] Vitals initialization failed"
        );

        return false;
    }

    Serial.println(
        "[VITALS] Module initialized"
    );

    // =================================
    // ENCODER INITIALIZATION
    // =================================

    if (!encoder.begin()) {

        Serial.println(
            "Encoder initialization failed!"
        );

        return false;
    }

    // =================================
    // ENCODER SINGLE INFERENCE TEST
    // =================================

    PPGWindow testWindow{};

    PPGLatent testLatent{};

    testWindow.sequence = 0;

    testWindow.mean = 0.0f;

    testWindow.stdDev = 1.0f;

    for (
        int i = 0;
        i < PPG_WINDOW;
        i++
    ) {

        testWindow.samples[i] =
            PPG_INPUT_ZERO_POINT;
    }

    if (
        !encoder.encode(
            testWindow,
            testLatent
        )
    ) {

        Serial.println(
            "Encoder test failed!"
        );

        return false;
    }

    Serial.println(
        "===== ENCODER TEST ====="
    );

    Serial.printf(

        "Inference time: %.3f ms\n",

        testLatent.inferenceTimeUs /
            1000.0f
    );

    Serial.print("Latent: ");

    for (
        int i = 0;
        i < PPG_LATENT_SIZE;
        i++
    ) {

        Serial.printf(
            "%d ",
            (int)testLatent.latent[i]
        );
    }

    Serial.println();

    Serial.println(
        "========================"
    );

    // =================================
    // OLED INITIALIZATION
    // =================================

    oledReady = oled.begin();

    Serial.println(

        oledReady
        ? "[OLED] OK"
        : "[OLED] FAILED"
    );

    if (oledReady) {

        oled.startupScreen();
    }

    // =================================
    // BLE INITIALIZATION
    // =================================

    ble.begin();

    // =================================
    // CREATE FREERTOS QUEUES
    // =================================

    rawQueue = xQueueCreate(

        RAW_QUEUE_SIZE,

        sizeof(RawPPGData)
    );

    displayQueue = xQueueCreate(

        DISPLAY_QUEUE_SIZE,

        sizeof(MonitorData)
    );

    bleQueue = xQueueCreate(

        1,

        sizeof(MonitorData)
    );

    encoderQueue = xQueueCreate(

        ENCODER_QUEUE_SIZE,

        sizeof(PPGWindow)
    );

    latentQueue = xQueueCreate(

        LATENT_QUEUE_SIZE,

        sizeof(PPGLatent)
    );

    // =================================
    // VERIFY QUEUES
    // =================================

    if (

        rawQueue == nullptr ||

        displayQueue == nullptr ||

        bleQueue == nullptr ||

        encoderQueue == nullptr ||

        latentQueue == nullptr

    ) {

        Serial.println(
            "Queue creation failed!"
        );

        return false;
    }

    // =================================
    // RESET PPG SOURCE
    // =================================

    resetPPG();

    modeEvents = xEventGroupCreate();
    if (modeEvents == nullptr) {
        Serial.println("[ERROR] Mode Event Group creation failed");
        return false;
    }
    Serial.println("[MODE CONTROL] Event Group ready");

    // =================================
    // TASK 1 — ACQUISITION
    // =================================

    BaseType_t acqResult =
        xTaskCreatePinnedToCore(

            TaskAcquisition,

            "Acquisition",

            4096,

            nullptr,

            5,

            nullptr,

            1
        );

    // =================================
    // TASK 2 — PREPROCESSING
    // =================================

    BaseType_t procResult =
        xTaskCreatePinnedToCore(

            TaskPreprocessing,

            "Preprocessing",

            4096,

            nullptr,

            4,

            nullptr,

            1
        );

    // =================================
    // TASK 5 — AUTOENCODER
    // =================================

    BaseType_t encoderResult =
        xTaskCreatePinnedToCore(

            TaskEncoder,

            "Encoder",

            8192,

            nullptr,

            2,

            nullptr,

            1
        );

    // =================================
    // TASK 3 — OLED DISPLAY
    // =================================

    BaseType_t displayResult =
        xTaskCreatePinnedToCore(

            TaskDisplay,

            "Display",

            4096,

            nullptr,

            1,

            nullptr,

            0
        );

    // =================================
    // TASK 4 — BLE + VITAL SIGNS
    // =================================

    BaseType_t bleResult =
        xTaskCreatePinnedToCore(

            TaskBLE,

            "BLE",

            8192,

            nullptr,

            1,

            nullptr,

            0
        );

    // =================================
    // VERIFY ALL TASKS
    // =================================

    if (

        acqResult == pdPASS &&

        procResult == pdPASS &&

        encoderResult == pdPASS &&

        displayResult == pdPASS &&

        bleResult == pdPASS

    ) {

        tasksReady.store(true);
        Serial.println(
            "All 5 Tasks Started!"
        );

        return true;

    } else {

        Serial.println(
            "Task creation failed!"
        );

        return false;
    }
}