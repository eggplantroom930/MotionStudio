#include "AITracker.h"

#if defined(MS_AI_ONNX)
#include <algorithm>
#include <array>
#include <memory>
#include <onnxruntime/onnxruntime_cxx_api.h>

namespace {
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
    MSAITracker(const char *path, int64_t frames) : session(environment(), path, options()), frames(frames) {}
    Ort::Session session;
    Ort::RunOptions run;
    int64_t frames;
};

MSAITracker *ms_ai_open(const char *path, int32_t frames) {
    if (!path || (frames != 16 && frames != 32)) return nullptr;
    try {
        auto tracker = std::make_unique<MSAITracker>(path, frames);
        const auto input = tracker->session.GetInputTypeInfo(0);
        const auto tensor = input.GetTensorTypeAndShapeInfo();
        if (tensor.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT ||
            tensor.GetShape() != std::vector<int64_t>{1, frames, 3, edge, edge}) return nullptr;
        return tracker.release();
    }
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
        const auto frames = tracker->frames;
        const std::array<int64_t, 5> videoShape{1, frames, 3, edge, edge};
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

struct MSOpticalFlow {
    explicit MSOpticalFlow(const char *path) : session(environment(), path, options()) {}
    Ort::Session session;
    Ort::RunOptions run;
};

MSOpticalFlow *ms_flow_open(const char *path) {
    if (!path) return nullptr;
    try { return new MSOpticalFlow(path); }
    catch (...) { return nullptr; }
}

void ms_flow_close(MSOpticalFlow *flow) { delete flow; }

void ms_flow_stop(MSOpticalFlow *flow) {
    if (flow) {
        try { flow->run.SetTerminate(); }
        catch (...) { }
    }
}

int32_t ms_flow_run(MSOpticalFlow *flow, float *first, float *second, float *vectors) {
    if (!flow || !first || !second || !vectors) return 0;
    try {
        const auto cpu = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
        constexpr std::array<int64_t, 4> inputShape{1, 3, edge, edge};
        const std::array<Ort::Value, 2> inputs{
            Ort::Value::CreateTensor<float>(cpu, first, 3 * edge * edge, inputShape.data(), inputShape.size()),
            Ort::Value::CreateTensor<float>(cpu, second, 3 * edge * edge, inputShape.data(), inputShape.size()),
        };
        constexpr std::array<const char *, 2> inputNames{"first", "second"};
        constexpr std::array<const char *, 1> outputNames{"flow"};
        const auto outputs = flow->session.Run(flow->run, inputNames.data(), inputs.data(), inputs.size(),
                                               outputNames.data(), outputNames.size());
        const auto shape = outputs[0].GetTensorTypeAndShapeInfo();
        if (shape.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT ||
            shape.GetShape() != std::vector<int64_t>{1, 2, edge, edge}) return 0;
        std::copy_n(outputs[0].GetTensorData<float>(), 2 * edge * edge, vectors);
        return 1;
    } catch (...) { return 0; }
}
#else
MSAITracker *ms_ai_open(const char *, int32_t) { return nullptr; }
void ms_ai_close(MSAITracker *) { }
void ms_ai_stop(MSAITracker *) { }
int32_t ms_ai_run(MSAITracker *, float *, float *, float *, float *) { return 0; }
MSOpticalFlow *ms_flow_open(const char *) { return nullptr; }
void ms_flow_close(MSOpticalFlow *) {}
void ms_flow_stop(MSOpticalFlow *) {}
int32_t ms_flow_run(MSOpticalFlow *, float *, float *, float *) { return 0; }
#endif

#if defined(MS_AI_ONNX)
#include <cmath>

struct MSPrivacyDetector {
    MSPrivacyDetector(const char *path, int32_t edge, int32_t family)
        : session(environment(), path, options()), edge(edge), family(family) {}
    Ort::Session session;
    int64_t edge;
    int32_t family;
};

MSPrivacyDetector *ms_privacy_open(const char *path, int32_t edge, int32_t family) {
    if (!path || edge < 32 || edge > 640 || (family != 0 && family != 1)) return nullptr;
    try {
        auto detector = std::make_unique<MSPrivacyDetector>(path, edge, family);
        Ort::AllocatorWithDefaultOptions allocator;
        if (detector->session.GetInputCount() != 1) return nullptr;
        const auto inputType = detector->session.GetInputTypeInfo(0);
        const auto tensorInfo = inputType.GetTensorTypeAndShapeInfo();
        const auto input = detector->session.GetInputNameAllocated(0, allocator);
        if (tensorInfo.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT ||
            tensorInfo.GetShape() != std::vector<int64_t>{1, 3, edge, edge} ||
            std::string(input.get()) != (family == 0 ? "images" : "input")) return nullptr;
        return detector.release();
    } catch (...) { return nullptr; }
}

void ms_privacy_close(MSPrivacyDetector *detector) { delete detector; }

namespace {
void appendDetection(std::vector<MSPrivacyDetection> &rows, MSPrivacyDetection item, float threshold) {
    if (std::isfinite(item.score) && item.score >= threshold && item.score <= 1 &&
        std::isfinite(item.x1) && std::isfinite(item.y1) && std::isfinite(item.x2) && std::isfinite(item.y2) &&
        item.x2 > item.x1 && item.y2 > item.y1) rows.push_back(item);
}

bool yoloDetections(MSPrivacyDetector &detector, Ort::Value &input, float threshold,
                    std::vector<MSPrivacyDetection> &rows) {
    const char *inputName = "images";
    const char *outputName = "output0";
    const auto result = detector.session.Run(Ort::RunOptions{nullptr}, &inputName, &input, 1, &outputName, 1);
    const auto info = result[0].GetTensorTypeAndShapeInfo();
    const auto shape = info.GetShape();
    if (info.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT ||
        shape.size() != 2 || shape[0] < 0 || shape[1] != 7) return false;
    if (shape[0] == 0) return true;
    const float *data = result[0].GetTensorData<float>();
    for (int64_t index = 0; index < shape[0]; ++index, data += 7) {
        if (data[0] != 0 || data[5] != 0) continue;
        appendDetection(rows, {data[1], data[2], data[3], data[4], data[6]}, threshold);
    }
    return true;
}

bool faceDetections(MSPrivacyDetector &detector, Ort::Value &input, float threshold,
                    std::vector<MSPrivacyDetection> &rows) {
    const char *inputName = "input";
    const std::array<const char *, 9> names {
        "cls_8", "cls_16", "cls_32", "obj_8", "obj_16", "obj_32", "bbox_8", "bbox_16", "bbox_32",
    };
    const auto outputs = detector.session.Run(Ort::RunOptions{nullptr}, &inputName, &input, 1, names.data(), names.size());
    for (size_t level = 0; level < 3; ++level) {
        const int stride = 8 << level;
        const int columnCount = static_cast<int>(detector.edge) / stride;
        const size_t count = columnCount * columnCount;
        for (size_t head = 0; head < 3; ++head) {
            const auto info = outputs[level + 3 * head].GetTensorTypeAndShapeInfo();
            if (info.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT ||
                info.GetElementCount() != count * (head == 2 ? 4 : 1)) return false;
        }
        const float *classes = outputs[level].GetTensorData<float>();
        const float *objects = outputs[level + 3].GetTensorData<float>();
        const float *boxes = outputs[level + 6].GetTensorData<float>();
        for (size_t index = 0; index < count; ++index, boxes += 4) {
            const float score = std::sqrt(std::clamp(classes[index], 0.0f, 1.0f) *
                                          std::clamp(objects[index], 0.0f, 1.0f));
            if (score < threshold) continue;
            const float x = (static_cast<float>(index % columnCount) + boxes[0]) * stride;
            const float y = (static_cast<float>(index / columnCount) + boxes[1]) * stride;
            const float halfWidth = std::exp(boxes[2]) * stride / 2;
            const float halfHeight = std::exp(boxes[3]) * stride / 2;
            appendDetection(rows, {x - halfWidth, y - halfHeight, x + halfWidth, y + halfHeight, score}, threshold);
        }
    }
    return true;
}
}

int32_t ms_privacy_run(MSPrivacyDetector *detector, float *image, float threshold,
                       MSPrivacyDetection *detections, size_t capacity) {
    if (!detector || !image || !detections || capacity == 0 || capacity > 4096) return -1;
    try {
        const auto cpu = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
        const auto edge = detector->edge;
        const std::array<int64_t, 4> shape{1, 3, edge, edge};
        auto input = Ort::Value::CreateTensor<float>(cpu, image, 3 * edge * edge, shape.data(), shape.size());
        std::vector<MSPrivacyDetection> rows;
        if (detector->family == 0 ? !yoloDetections(*detector, input, threshold, rows)
                                  : !faceDetections(*detector, input, threshold, rows)) return -1;
        const size_t count = std::min(rows.size(), capacity);
        std::partial_sort(rows.begin(), rows.begin() + count, rows.end(),
                          [](const auto &a, const auto &b) { return a.score > b.score; });
        std::copy_n(rows.begin(), count, detections);
        return static_cast<int32_t>(count);
    } catch (...) { return -1; }
}
#else
MSPrivacyDetector *ms_privacy_open(const char *, int32_t, int32_t) { return nullptr; }
void ms_privacy_close(MSPrivacyDetector *) {}
int32_t ms_privacy_run(MSPrivacyDetector *, float *, float, MSPrivacyDetection *, size_t) { return -1; }
#endif

#if defined(MS_AI_ONNX)
struct MSXFeat {
    explicit MSXFeat(const char *path) : session(environment(), path, options()) {}
    Ort::Session session;
};

MSXFeat *ms_xfeat_open(const char *path) {
    if (!path) return nullptr;
    try {
        auto model = std::make_unique<MSXFeat>(path);
        if (model->session.GetInputCount() != 1 || model->session.GetOutputCount() != 3) return nullptr;
        auto type = model->session.GetInputTypeInfo(0);
        if (type.GetTensorTypeAndShapeInfo().GetShape() != std::vector<int64_t>{1, 1, 384, 384}) return nullptr;
        return model.release();
    } catch (...) { return nullptr; }
}

void ms_xfeat_close(MSXFeat *session) { delete session; }

int32_t ms_xfeat_run(MSXFeat *model, float *image, MSXFeatPoint *features, size_t capacity) {
    if (!model || !image || !features || capacity == 0) return -1;
    try {
        const auto cpu = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
        constexpr std::array<int64_t, 4> shape{1, 1, 384, 384};
        const char *inputName = "image";
        constexpr std::array<const char *, 3> outputNames{"keypoints", "scores", "descriptors"};
        auto input = Ort::Value::CreateTensor<float>(cpu, image, 384 * 384, shape.data(), shape.size());
        const auto outputs = model->session.Run(Ort::RunOptions{nullptr}, &inputName, &input, 1,
                                                 outputNames.data(), outputNames.size());
        constexpr size_t count = 1024;
        const std::array<std::vector<int64_t>, 3> shapes{{{1, count, 2}, {1, count}, {1, count, 64}}};
        for (size_t index = 0; index < outputs.size(); ++index) {
            const auto info = outputs[index].GetTensorTypeAndShapeInfo();
            if (info.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT || info.GetShape() != shapes[index]) return -1;
        }
        const auto *xy = outputs[0].GetTensorData<float>();
        const auto *scores = outputs[1].GetTensorData<float>();
        const auto *descriptors = outputs[2].GetTensorData<float>();
        size_t used = 0;
        for (size_t index = 0; index < count && used < capacity; ++index) {
            const auto score = scores[index], x = xy[2 * index], y = xy[2 * index + 1];
            if (!(std::isfinite(score) && score > 0 && x >= 0 && y >= 0 && x < 384 && y < 384)) continue;
            const auto *descriptor = descriptors + index * 64;
            if (!std::all_of(descriptor, descriptor + 64, [](float value) { return std::isfinite(value); })) continue;
            auto &feature = features[used++];
            feature.x = x;
            feature.y = y;
            feature.score = score;
            std::copy_n(descriptor, 64, feature.descriptor);
        }
        return static_cast<int32_t>(used);
    } catch (...) { return -1; }
}
#else
MSXFeat *ms_xfeat_open(const char *) { return nullptr; }
void ms_xfeat_close(MSXFeat *) {}
int32_t ms_xfeat_run(MSXFeat *, float *, MSXFeatPoint *, size_t) { return -1; }
#endif
