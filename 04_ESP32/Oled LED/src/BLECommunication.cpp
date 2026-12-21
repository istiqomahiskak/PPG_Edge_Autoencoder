
#include "BLECommunication.h"
#include "PPGCodecConfig.h"
#include "MonitorTasks.h"
#include "PPGAcquisition.h"

#include <Arduino.h>
#include <BLE.h>
#include <atomic>

// =====================================
// BLE CONFIGURATION
// =====================================

static const BLEUUID SERVICE_UUID(
    "0000180d-0000-1000-8000-00805f9b34fb"
);

static const BLEUUID CHARACTERISTIC_UUID(
    "00002a37-0000-1000-8000-00805f9b34fb"
);

static const BLEUUID PPG_SERVICE_UUID(
    "8a7e0003-7b42-4c31-9a20-123456789abc"
);

static const BLEUUID PPG_CHAR_UUID(
    "8a7e0004-7b42-4c31-9a20-123456789abc"
);

static constexpr char DEVICE_NAME[] =
    "ESP32S3-BLE-DEMO";

// =====================================
// BLE OBJECTS
// =====================================

static BLECharacteristic measurement;



static std::atomic<bool> connected{false};

static std::atomic<bool> initialized{false};

static std::atomic<bool> restartAdvertising{false};

static BLECharacteristic ppgCharacteristic;
static const BLEUUID MODE_CHAR_UUID("8a7e0005-7b42-4c31-9a20-123456789abc");
static BLECharacteristic modeCharacteristic;
// Byte 0 = active source, byte 1 = operation status.
static std::atomic<uint16_t> modeState{0};

static void readModeState(uint8_t (&payload)[2]) {
    const uint16_t state = modeState.load();
    payload[0] = static_cast<uint8_t>(state & 0xff);
    payload[1] = static_cast<uint8_t>(state >> 8);
}


// =====================================
// INITIALIZATION
// =====================================

void BLECommunication::begin() {

    Serial.println("Initializing BLE...");

    // Initialize BLE
    BTStatus status = BLE.begin(DEVICE_NAME);

    if (!status) {

        Serial.printf(
            "BLE initialization failed: %s\n",
            status.toString()
        );

        return;
    }

    // Create server
    BLEServer server = BLE.createServer();

    if (!server) {

        Serial.println("BLE server failed!");
        return;
    }

    // =================================
    // CONNECTION CALLBACK
    // =================================

    server.onConnect(
        [](BLEServer s, const BLEConnInfo &conn) {

            connected.store(true);

            Serial.println("BLE Client Connected");

            Serial.printf(
                "Client: %s\n",
                conn.getAddress()
                    .toString().c_str()
            );
        }
    );

    // =================================
    // DISCONNECTION CALLBACK
    // =================================

    server.onDisconnect(
        [](BLEServer s,
           const BLEConnInfo &conn,
           uint8_t reason) {

            connected.store(false);

            restartAdvertising.store(true);

            Serial.printf(
                "BLE Disconnected: 0x%02X\n",
                reason
            );
        }
    );

    // =================================
    // CREATE HEART RATE SERVICE
    // =================================

    BLEService service =
        server.createService(SERVICE_UUID);

    if (!service) {

        Serial.println("BLE service failed!");
        return;
    }

    // =================================
    // CREATE CHARACTERISTIC
    // =================================

    measurement = service.createCharacteristic(

        CHARACTERISTIC_UUID,

        BLEProperty::Read |
        BLEProperty::Notify,

        BLEPermission::ReadOpen
    );

    if (!measurement) {

        Serial.println("Characteristic failed!");
        return;
    }

    // Initial heart rate: unavailable
    uint8_t payload[2] = {

        0x00,
        0

    };

    measurement.setValue(
        payload,
        sizeof(payload)
    );


    // =====================================
    // COMPRESSED PPG SERVICE
    // =====================================

    BLEService ppgService =
        server.createService(
            PPG_SERVICE_UUID
        );

    if (!ppgService) {
        Serial.println("PPG service failed!");
        return;
    }

    ppgCharacteristic =
        ppgService.createCharacteristic(

            PPG_CHAR_UUID,

            BLEProperty::Read |
            BLEProperty::Notify,

            BLEPermission::ReadOpen
        );

    if (!ppgCharacteristic) {
        Serial.println("PPG characteristic failed!");
        return;
    }

    modeCharacteristic = ppgService.createCharacteristic(
        MODE_CHAR_UUID,
        BLEProperty::Read | BLEProperty::Write | BLEProperty::Notify,
        BLEPermission::ReadWriteOpen
    );
    if (!modeCharacteristic) {
        Serial.println("Mode characteristic failed!");
        return;
    }

    modeState.store(static_cast<uint16_t>(getPPGMode()));
    uint8_t initialMode[2];
    readModeState(initialMode);
    modeCharacteristic.setValue(initialMode, sizeof(initialMode));

    modeCharacteristic.onRead([](BLECharacteristic &chr, const BLEConnInfo &conn) {
        uint8_t payload[2];
        readModeState(payload);
        chr.setValue(payload, sizeof(payload));
    });

    // Only submit a request here; TaskBLE owns the actual source switch.
    modeCharacteristic.onWrite([](BLECharacteristic &chr, const BLEConnInfo &conn) {
        size_t length = 0;
        const uint8_t* data = chr.getValue(&length);
        if (!data || length != 1) {
            Serial.println("[BLE MODE] Invalid command length");
            return;
        }
        const uint8_t command = data[0];
        if (command > 1) {
            Serial.println("[BLE MODE] Invalid command value");
            return;
        }
        if (!requestPPGMode(static_cast<PPGMode>(command))) {
            Serial.println("[BLE MODE] Request rejected (busy/not ready)");
            return;
        }
        Serial.printf("[BLE MODE] Request: %s\n", command == 0 ? "DATASET" : "HARDWARE");
    });
    Serial.println("[BLE MODE] Characteristic ready: 8a7e0005-7b42-4c31-9a20-123456789abc");

    Serial.println(
        "Compressed PPG Service Created"
    );

    Serial.println(
        "PPG Service: "
        "8a7e0003-7b42-4c31-9a20-123456789abc"
    );

    Serial.println(
        "PPG Characteristic: "
        "8a7e0004-7b42-4c31-9a20-123456789abc"
    );


    // =================================
    // START SERVER
    // =================================

    status = server.start();

    if (!status) {

        Serial.printf(
            "Server failed: %s\n",
            status.toString()
        );

        return;
    }

    // =================================
    // START ADVERTISING
    // =================================

    BLEAdvertising advertising =
        BLE.getAdvertising();

    advertising.addServiceUUID(SERVICE_UUID);

    status = advertising.start();

    if (!status) {

        Serial.printf(
            "Advertising failed: %s\n",
            status.toString()
        );

        return;
    }

    initialized.store(true);

    Serial.println("------------------------");
    Serial.println("BLE Server Ready");
    Serial.println("Device: ESP32S3-BLE-DEMO");
    Serial.println("Service: 180D");
    Serial.println("Characteristic: 2A37");
    Serial.println("------------------------");
}

// =====================================
// CONNECTION MANAGEMENT
// =====================================

void BLECommunication::update() {

    if (!initialized.load()) {
        return;
    }

    if (restartAdvertising.exchange(false)) {

        BLE.startAdvertising();

        Serial.println(
            "BLE Advertising Restarted"
        );
    }
}

// =====================================
// SEND HEART RATE
// =====================================

bool BLECommunication::sendHeartRate(
    uint8_t bpm
) {

    if (!initialized.load()) {
        return false;
    }

    if (!measurement) {
        return false;
    }

    uint8_t payload[2] = {

        0x00,
        bpm

    };

    // Update characteristic value
    measurement.setValue(
        payload,
        sizeof(payload)
    );

    if (!connected.load()) {
        return false;
    }

    if (measurement.getSubscribedCount() == 0) {
        return false;
    }

    // Send notification
    measurement.notify();

    Serial.printf(
        "BLE TX: %u BPM\n",
        bpm
    );

    return true;
}

// =====================================
// CONNECTION STATUS
// =====================================

bool BLECommunication::isConnected() const {

    return connected.load();
}

bool BLECommunication::isSubscribed() const {

    if (!initialized.load() || !measurement) {
        return false;
    }

    return connected.load() &&
           measurement.getSubscribedCount() > 0;
}

bool BLECommunication::isPPGSubscribed() const {

    if (!initialized.load() || !ppgCharacteristic || !isConnected()) {
        return false;
    }

    return
        ppgCharacteristic.getSubscribedCount()
        > 0;
}

// =====================================
// SEND COMPRESSED PPG PACKET
// =====================================

bool BLECommunication::sendPPGPacket(
    const uint8_t* packet,
    size_t length
) {

    if (!isConnected()) {
        return false;
    }

    if (!isPPGSubscribed()) {
        return false;
    }

    if (
        packet == nullptr ||
        length != PPG_PACKET_BYTES
    ) {

        Serial.println(
            "Invalid PPG packet size"
        );

        return false;
    }

    ppgCharacteristic.setValue(
        packet,
        length
    );

    BTStatus status =
        ppgCharacteristic.notify();

    if (status != BTStatus::OK) {

        Serial.println(
            "BLE PPG notification failed"
        );

        return false;
    }

    Serial.printf(
        "BLE TX PPG: %u bytes\n",
        (unsigned int)length
    );

    return true;
}

// TaskBLE is the only publisher of mode status.
void BLECommunication::publishModeStatus(PPGMode mode, uint8_t status) {
    const uint8_t payload[2] = {static_cast<uint8_t>(mode), status};
    modeState.store(static_cast<uint16_t>(payload[0]) |
                    (static_cast<uint16_t>(status) << 8));
    if (!initialized.load() || !modeCharacteristic) return;
    modeCharacteristic.setValue(payload, sizeof(payload));
    Serial.printf("[BLE MODE] Status: %02X %02X\n", payload[0], payload[1]);
    if (connected.load() && modeCharacteristic.getSubscribedCount() > 0) {
        if (modeCharacteristic.notify(payload, sizeof(payload)) != BTStatus::OK) {
            Serial.println("[BLE MODE] Status notification failed; read characteristic to recover");
        }
    }
}
