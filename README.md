# PulseWear AI: PPG Edge Autoencoder

**An end-to-end edge–mobile AIoT research prototype for PPG compression, ECG generation, and arrhythmia classification.**

PulseWear AI acquires photoplethysmography (PPG) signals from a MAX30102 wearable sensor or replays recorded PPG from ESP32-S3 flash memory. A quantized autoencoder compresses each signal window on the microcontroller and sends the latent representation over Bluetooth Low Energy (BLE). A Flutter application reconstructs the PPG waveform, generates an estimated electrocardiogram (ECG), and analyzes saved recordings using PPG-only and PPG–ECG fusion classifiers.

Developed as a final project for **Frontiers of AIoT**, with an emphasis on embedded inference, real-time signal processing, and edge–mobile AI deployment.

## System architecture

```mermaid
flowchart TD
    A["MAX30102 PPG sensor"] --> C["ESP32-S3 acquisition"]
    B["Dataset replay from flash"] --> C
    C --> D["125 Hz PPG / 1-second windows"]
    D --> E["Z-score normalization + INT8 quantization"]
    E --> F["INT8 autoencoder encoder<br/>125 samples to 32 latent values"]
    F --> G["52-byte BLE packet"]
    G --> H["Flutter BLE receiver<br/>CRC and sequence validation"]
    H --> I["Float32 autoencoder decoder"]
    I --> J["Reconstructed PPG"]
    J --> K["CNN–Transformer<br/>PPG-to-ECG generation"]
    J --> L["Paired recording"]
    K --> L
    L --> M["PPG-only classification"]
    L --> N["PPG + generated ECG fusion"]
    M --> O["Analysis and export"]
    N --> O
    J --> Q["Live monitoring"]
    K --> Q
```

## Key features

- **Dual acquisition modes:** live MAX30102 sensor data and dataset replay from flash, with runtime source selection.
- **TinyML compression:** INT8 PPG encoder deployed on the ESP32-S3; Float32 decoder on the mobile device.
- **Concurrent firmware:** FreeRTOS tasks for acquisition, preprocessing, encoding, display, and BLE communication.
- **BLE streaming:** compressed PPG notifications, heart-rate notifications, and bidirectional source-mode control.
- **Mobile AI:** live reconstructed PPG and AI-generated ECG, local recording, playback, CSV export, and record management.
- **Record-based rhythm analysis:** PPG-only and PPG–ECG fusion inference, with exportable analysis reports.

## Technical specifications

| Component | Configuration |
| --- | --- |
| Edge hardware | ESP32-S3, MAX30102 PPG sensor, OLED display |
| Sampling rate | 125 Hz target |
| PPG compression window | 125 samples (1 s) |
| Latent representation | 32 INT8 values (8 × 4) |
| PPG decoder output | 125 reconstructed samples per window |
| Compressed PPG application packet | 52 bytes per window |
| ECG generation | Dual CNN–Transformer with cross-attention |
| ECG input/output window | 1,024 samples (8.192 s) |
| ECG inference hop | 125 samples (1 s) |
| Classifier crop | 2,048 samples (16.384 s) at 125 Hz |
| Mobile framework | Flutter and TensorFlow Lite |
| Wireless communication | BLE GATT |

### Communication efficiency

At 125 Hz, an uncompressed Float32 PPG stream requires 500 bytes/s. The implemented application packet contains 32 bytes of INT8 latent data plus 20 bytes of metadata and integrity fields.

| Transmission format | Nominal PPG payload |
| --- | ---: |
| Raw Float32 baseline | 500 B/s |
| Compressed packet | 52 B/s |
| Payload reduction | 89.6% |
| Raw-to-compressed ratio | 9.62× |

These figures describe nominal **PPG application payload**, not measured radio throughput or total BLE traffic. BLE protocol overhead, heart-rate notifications, and control messages are excluded.

### Neural models

**1. PPG autoencoder**

The encoder normalizes and compresses a 125-sample PPG window into 32 quantized latent values. The mobile decoder reconstructs 125 samples and restores amplitude using the transmitted mean and standard deviation. The training objective combines mean squared error and a derivative Huber term to preserve waveform changes.

**2. ECG generation**

The mobile model combines a local residual CNN branch and a global Transformer branch using cross-attention. The reconstruction objective uses reference-amplitude-weighted Huber error and a derivative consistency term. ECG generation is an AI estimate from reconstructed PPG; no ECG electrodes are used for live generation.

**3. Arrhythmia classification**

The arrhythmia classification models were developed by **Cheryl Angelica** and integrated into PulseWear AI for analysis of saved recordings. Two inference workflows are supported:

- PPG-only inference from reconstructed PPG.
- Late-fusion inference from reconstructed PPG and AI-generated ECG.

The four deployed rhythm categories are sinus-origin rhythm (SR), atrial fibrillation (AF), atrial flutter (AFLT), and supraventricular tachycardia (SVT). Model outputs are experimental class predictions, not clinical diagnoses.

## Repository structure

| Path | Purpose |
| --- | --- |
| [02_Training/](02_Training/) | Training, preprocessing, and evaluation notebooks |
| [03_Models/](03_Models/) | Model artifacts and deployment exports |
| [04_ESP32/](04_ESP32/) | ESP32-S3 embedded firmware |
| [05_Flutter/](05_Flutter/) | PulseWear AI mobile application |
| [06_Experiments/golden_vectors/baseline_int8_32/](06_Experiments/golden_vectors/baseline_int8_32/) | Baseline codec verification vectors |
| [07_Results/](07_Results/) | Experimental outputs and results |
| [requirements.txt](requirements.txt) | Python dependencies |

Dataset files may be maintained separately from the repository. See the individual notebooks and firmware configuration for their expected input paths.

## Getting started

### 1. Clone the repository

```bash
git clone https://github.com/istiqomahiskak/PPG_Edge_Autoencoder.git
cd PPG_Edge_Autoencoder
```

### 2. Python training environment

Use a Python version compatible with the project dependencies and create a virtual environment:

```bash
python3 -m venv .venv
source .venv/bin/activate
python -m pip install -r requirements.txt
```

Open the relevant notebooks in `02_Training/`. Adjust local dataset paths before running preprocessing, training, evaluation, or model export. Obtain any restricted source datasets through their authorized access procedures.

### 3. ESP32-S3 firmware

Requirements:

- VS Code with PlatformIO, or PlatformIO Core.
- A compatible ESP32-S3 development board.
- MAX30102 and OLED hardware for live acquisition and local display.

Open the intended PlatformIO project under `04_ESP32/` (the directory containing `platformio.ini`). Verify the board, serial port, I2C pin assignments, and sensor configuration before uploading. From that project directory, run:

```bash
pio run
pio run --target upload
pio device monitor --baud 115200
```

Dataset mode enables testing without acquiring a new sensor waveform. Hardware mode uses the MAX30102 sensor. The firmware provides runtime source control, and the mobile app can request a source change through BLE.

### 4. Flutter mobile application

Install Flutter and the platform-specific build tools. For iPhone or iPad deployment, configure Xcode and code signing on macOS. Use a real BLE-capable device for end-to-end testing.

```bash
cd 05_Flutter/esp32_ble_app
flutter pub get
flutter analyze
flutter devices
flutter run
```

If the app directory is reorganized, run these commands from the directory containing `pubspec.yaml`. Verify that all required TensorFlow Lite model assets are present and registered in that file. Connect to the ESP32-S3 from the app, select the desired acquisition mode, and start a recording.

## End-to-end evaluation

The evaluation replays reference PPG through the **actual embedded encoder, BLE connection, and mobile decoder** rather than bypassing the edge device.

1. Select a paired PPG/ECG recording from the appropriate rhythm class and subject directory.
2. Export the subject's PPG to the firmware dataset header (e.g., `PPGDataset.h`) and retain corresponding PPG and ECG CSV files locally.
3. Replace the firmware dataset header, compile, and reflash the ESP32-S3 for each selected record.
4. Replay PPG at 125 Hz. The ESP32 compresses and transmits the latent representation.
5. Record reconstructed PPG and generated ECG in PulseWear AI.
6. Compare mobile recordings with their original references, and evaluate both classification workflows.

Only PPG is replayed through the ESP32. The original ECG is retained for offline evaluation.

Evaluation covers PPG reconstruction fidelity (Pearson correlation, MAE, RMSE), ECG waveform agreement and alignment, record-level classification, class-wise recall, and inference latency. Results from dataset replay should be distinguished from live wearable validation. Reference alignment, class imbalance, and patient-level data splitting affect the interpretation of metrics.

## Privacy, reproducibility, and research limitations

- Use only recordings and model artifacts that you are authorized to access and redistribute.
- Keep restricted datasets, subject-level exports, private reports, credentials, and unpublished findings outside public Git history.
- A generated ECG is an approximation of cardiac electrical activity inferred from PPG; its accuracy and clinical utility require independent validation.
- This project is a research and educational prototype. It is not intended for clinical diagnosis, treatment decisions, or emergency monitoring.

## Contributors

**Istiqomah, S.T., M.Sc.**  
PPG autoencoder, edge firmware, ECG generation, mobile application, and end-to-end system integration.  
GitHub: [@istiqomahiskak](https://github.com/istiqomahiskak)

**Cheryl Angelica**  
Arrhythmia classification model development (PPG-only and PPG–ECG fusion).

Frontiers of AIoT – Final Project

