#include "AITracker.h"

#if defined(MS_AI_ONNX)
#include <algorithm>
#include <array>
#include <memory>
#include <onnxruntime/onnxruntime_cxx_api.h>

namespace {
constexpr int64_t frames = 16;
constexpr int64_t points = 9;
constexpr int64_t edge = 256;

Ort::Env &environment() {
    static Ort::Env env(ORT_LOGGING_LEVEL_WARNING, "MotionStudio");
    return env;
}

Ort::SessionOptions options() {
    Ort::SessionOptions options;
    options.SetIntraOpNumThreads(2);
    options.SetInterOpNumThreads(1);
    options.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_EXTENDED);
    options.DisableCpuMemArena();
    return options;
}
}

struct MSAITracker {
    explicit MSAITracker(const char *path) : session(environment(), path, options()) { }
    Ort::Session session;
    Ort::RunOptions run;
};

MSAITracker *ms_ai_open(const char *path) {
    if (!path) return nullptr;
    try { return new MSAITracker(path); }
    catch (...) { return nullptr; }
}

void ms_ai_close(MSAITracker *tracker) { delete tracker; }

void ms_ai_stop(MSAITracker *tracker) {
    if (tracker) {
        try { tracker->run.SetTerminate(); }
        catch (...) { }
    }
}

int32_t ms_ai_run(MSAITracker *tracker, float *video, float *queries, float *coordinates, float *confidence) {
    if (!tracker || !video || !queries || !coordinates || !confidence) return 0;
    try {
        const auto cpu = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
        constexpr std::array<int64_t, 5> videoShape{1, frames, 3, edge, edge};
        constexpr std::array<int64_t, 3> queryShape{1, points, 3};
        const std::array<Ort::Value, 2> inputs{
            Ort::Value::CreateTensor<float>(cpu, video, frames * 3 * edge * edge, videoShape.data(), videoShape.size()),
            Ort::Value::CreateTensor<float>(cpu, queries, points * 3, queryShape.data(), queryShape.size()),
        };
        constexpr std::array<const char *, 2> inputNames{"video", "queries"};
        constexpr std::array<const char *, 2> outputNames{"tracks", "confidence"};
        const auto outputs = tracker->session.Run(tracker->run, inputNames.data(), inputs.data(), inputs.size(),
                                                   outputNames.data(), outputNames.size());
        if (outputs[0].GetTensorTypeAndShapeInfo().GetShape() != std::vector<int64_t>{1, frames, points, 2} ||
            outputs[1].GetTensorTypeAndShapeInfo().GetShape() != std::vector<int64_t>{1, frames, points}) return 0;
        std::copy_n(outputs[0].GetTensorData<float>(), frames * points * 2, coordinates);
        std::copy_n(outputs[1].GetTensorData<float>(), frames * points, confidence);
        return 1;
    } catch (...) { return 0; }
}
#else
MSAITracker *ms_ai_open(const char *) { return nullptr; }
void ms_ai_close(MSAITracker *) { }
void ms_ai_stop(MSAITracker *) { }
int32_t ms_ai_run(MSAITracker *, float *, float *, float *, float *) { return 0; }
#endif
