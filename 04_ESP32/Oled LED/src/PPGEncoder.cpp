
#include "PPGEncoder.h"
#include "PPGEncoderModel.h"

#include <Chirale_TensorFlowLite.h>

#include "tensorflow/lite/micro/micro_interpreter.h"
#include "tensorflow/lite/micro/micro_mutable_op_resolver.h"
#include "tensorflow/lite/schema/schema_generated.h"

#include <cstring>
#include <cmath>

// =====================================
// TENSOR ARENA
// =====================================

static constexpr size_t TENSOR_ARENA_SIZE =
    64 * 1024;

alignas(16) static uint8_t
    tensorArena[TENSOR_ARENA_SIZE];

// =====================================
// TFLITE OBJECTS
// =====================================

static const tflite::Model* model = nullptr;

static tflite::MicroInterpreter*
    interpreter = nullptr;

static TfLiteTensor* inputTensor = nullptr;

static TfLiteTensor* outputTensor = nullptr;

static tflite::MicroMutableOpResolver<5>
    resolver;

// =====================================
// INITIALIZATION
// =====================================

bool PPGEncoder::begin() {

    _ready = false;

    Serial.println();
    Serial.println("===== PPG ENCODER =====");

    // Load model from flash
    model = tflite::GetModel(
        PPG_ENCODER_MODEL
    );

    if (
        model->version() !=
        TFLITE_SCHEMA_VERSION
    ) {

        Serial.println("Model schema mismatch!");

        return false;
    }

    // Register model operators
    if (
        resolver.AddPad() != kTfLiteOk ||
        resolver.AddExpandDims() != kTfLiteOk ||
        resolver.AddConv2D() != kTfLiteOk ||
        resolver.AddReshape() != kTfLiteOk ||
        resolver.AddTanh() != kTfLiteOk
    ) {

        Serial.println("Operator registration failed!");

        return false;
    }

    // Create interpreter
    static tflite::MicroInterpreter
        staticInterpreter(

            model,
            resolver,
            tensorArena,
            TENSOR_ARENA_SIZE

        );

    interpreter = &staticInterpreter;

    // Allocate tensors
    if (
        interpreter->AllocateTensors()
        != kTfLiteOk
    ) {

        Serial.println("Tensor allocation failed!");

        return false;
    }

    inputTensor =
        interpreter->input(0);

    outputTensor =
        interpreter->output(0);

    // =================================
    // VERIFY TENSOR TYPE
    // =================================

    if (
        inputTensor->type != kTfLiteInt8 ||
        outputTensor->type != kTfLiteInt8
    ) {

        Serial.println("Tensor datatype mismatch!");

        return false;
    }

    // =================================
    // VERIFY TENSOR SIZE
    // =================================

    if (
        inputTensor->bytes != PPG_WINDOW ||
        outputTensor->bytes != PPG_LATENT_SIZE
    ) {

        Serial.println("Tensor size mismatch!");

        return false;
    }

    // =================================
    // VERIFY QUANTIZATION
    // =================================

    if (
        fabsf(
            inputTensor->params.scale -
            PPG_INPUT_SCALE
        ) > 1e-7f ||

        inputTensor->params.zero_point !=
            PPG_INPUT_ZERO_POINT ||

        fabsf(
            outputTensor->params.scale -
            PPG_OUTPUT_SCALE
        ) > 1e-7f ||

        outputTensor->params.zero_point !=
            PPG_OUTPUT_ZERO_POINT
    ) {

        Serial.println("Quantization mismatch!");

        return false;
    }

    // =================================
    // PRINT MODEL INFORMATION
    // =================================

    Serial.printf(
        "Model size: %u bytes\n",
        (unsigned int)PPG_ENCODER_MODEL_LEN
    );

    Serial.printf(
        "Tensor arena allocated: %u bytes\n",
        (unsigned int)TENSOR_ARENA_SIZE
    );

    Serial.printf(
        "Tensor arena used: %u bytes\n",
        (unsigned int)
            interpreter->arena_used_bytes()
    );

    Serial.printf(
        "Input bytes: %u\n",
        (unsigned int)inputTensor->bytes
    );

    Serial.printf(
        "Output bytes: %u\n",
        (unsigned int)outputTensor->bytes
    );

    Serial.printf(
        "Input scale: %.10f\n",
        inputTensor->params.scale
    );

   Serial.printf(
        "Input zero point: %ld\n",
        static_cast<long>(
            inputTensor->params.zero_point
        )
    );

    Serial.printf(
        "Output scale: %.10f\n",
        outputTensor->params.scale
    );

    Serial.printf(
        "Output zero point: %ld\n",
        static_cast<long>(
            outputTensor->params.zero_point
        )
    );

    _ready = true;

    Serial.println("PPG Encoder Ready");
    Serial.println("=======================");

    return true;
}

// =====================================
// ENCODER INFERENCE
// =====================================

bool PPGEncoder::encode(
    const PPGWindow &input,
    PPGLatent &output
) {

    if (!_ready) {
        return false;
    }

    // Copy quantized input
    memcpy(
        inputTensor->data.int8,
        input.samples,
        PPG_WINDOW
    );

    // Measure inference execution time
    uint32_t startTime = micros();

    TfLiteStatus status =
        interpreter->Invoke();

    uint32_t endTime = micros();

    if (status != kTfLiteOk) {

        Serial.println("Encoder inference failed!");

        return false;
    }

    // Preserve window metadata
    output.sequence = input.sequence;
    output.timestamp = input.timestamp;

    output.mean = input.mean;
    output.stdDev = input.stdDev;

    output.inferenceTimeUs =
        endTime - startTime;

    // Copy latent representation
    memcpy(
        output.latent,
        outputTensor->data.int8,
        PPG_LATENT_SIZE
    );

    return true;
}

// =====================================
// STATUS
// =====================================

bool PPGEncoder::isReady() const {

    return _ready;
}

size_t PPGEncoder::getArenaUsedBytes() const {

    if (!_ready || interpreter == nullptr) {
        return 0;
    }

    return interpreter->arena_used_bytes();
}
