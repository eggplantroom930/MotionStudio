// Deterministic perspective fixture for the same tracking bridge used on iPad.
#include "OpenCVTrackingBridge.h"
#include <opencv2/imgproc.hpp>

#include <array>
#include <cassert>
#include <cmath>
#include <cstdio>
#include <memory>

namespace {
constexpr int width = 480;
constexpr int height = 320;
constexpr int frames = 46;
constexpr int hiddenFrom = 20;
constexpr int visibleAgain = 26;

using Face = std::array<cv::Point3f, 4>;
const Face front{{{-62, -50, -54}, {62, -50, -54}, {62, 50, -54}, {-62, 50, -54}}};
const Face side{{{62, -50, -54}, {62, -50, 54}, {62, 50, 54}, {62, 50, -54}}};

cv::Mat texture(uint64_t seed) {
    cv::RNG rng(seed);
    cv::Mat image(112, 128, CV_8UC4, cv::Scalar(64, 70, 76, 255));
    for (int i = 0; i < 230; ++i) {
        const auto color = rng.uniform(85, 252);
        cv::circle(image, {rng.uniform(2, 126), rng.uniform(2, 110)}, rng.uniform(1, 5),
                   cv::Scalar(color, color, color, 255), cv::FILLED, cv::LINE_AA);
    }
    return image;
}

std::array<cv::Point2f, 4> project(const Face& face, int frame) {
    const float yaw = (15 + std::min(frame, 33) * 1.15f) * CV_PI / 180;
    const float pitch = 0.12f * std::sin(frame * 0.11f);
    std::array<cv::Point2f, 4> projected{};
    for (size_t i = 0; i < face.size(); ++i) {
        const auto& p = face[i];
        const float x = std::cos(yaw) * p.x + std::sin(yaw) * p.z;
        const float z = -std::sin(yaw) * p.x + std::cos(yaw) * p.z;
        const float depth = 520 - frame * 1.35f + std::sin(pitch) * p.y + std::cos(pitch) * z;
        const float y = std::cos(pitch) * p.y - std::sin(pitch) * z;
        projected[i] = {142 + frame * 2.7f + 465 * x / depth, 158 + 7 * std::sin(frame * 0.09f) + 465 * y / depth};
    }
    return projected;
}

void paint(cv::Mat& frame, const cv::Mat& image, const std::array<cv::Point2f, 4>& face) {
    const std::array<cv::Point2f, 4> flat{{{0, 0}, {127, 0}, {127, 111}, {0, 111}}};
    const auto warp = cv::getPerspectiveTransform(flat.data(), face.data());
    cv::warpPerspective(image, frame, warp, frame.size(), cv::INTER_LINEAR, cv::BORDER_TRANSPARENT);
}

cv::Rect footprint(int frame) {
    const auto a = project(front, frame);
    const auto b = project(side, frame);
    std::vector<cv::Point2f> points(a.begin(), a.end());
    points.insert(points.end(), b.begin(), b.end());
    return cv::boundingRect(points);
}
}

int main(int argc, char** argv) {
    const auto faceA = texture(22);
    const auto faceB = texture(71);
    const auto distractor = texture(121);
    const auto seed = footprint(0);
    using Tracker = std::unique_ptr<MSOpenCVTracker, decltype(&ms_cv_tracker_destroy)>;
    const auto create = [&](int mode) {
        return Tracker(ms_cv_tracker_create(mode, static_cast<double>(seed.x) / width, static_cast<double>(seed.y) / height,
                                            static_cast<double>(seed.width) / width, static_cast<double>(seed.height) / height),
                       ms_cv_tracker_destroy);
    };
    auto spatial = create(3);
    auto classical = create(1);
    assert(spatial && classical);
    if (argc > 1) assert(ms_cv_tracker_set_xfeat_model(spatial.get(), argv[1]) == 1);

    int spatialBefore = 0, spatialAfter = 0, classicalBefore = 0, classicalAfter = 0;
    int resumedAt = -1;
    double sumError = 0;
    for (int i = 0; i < frames; ++i) {
        cv::Mat frame(height, width, CV_8UC4, cv::Scalar(28, 31, 35, 255));
        distractor.copyTo(frame(cv::Rect(337, 20, distractor.cols, distractor.rows)));
        const bool hidden = i >= hiddenFrom && i < visibleAgain;
        if (!hidden) {
            paint(frame, faceB, project(side, i));
            paint(frame, faceA, project(front, i));
        }
        MSOpenCVObservation spatialResult{}, classicalResult{};
        int spatialState = ms_cv_tracker_step(spatial.get(), frame.data, width, height, frame.step, &spatialResult);
        int classicalState = ms_cv_tracker_step(classical.get(), frame.data, width, height, frame.step, &classicalResult);
        assert(spatialState >= 0 && classicalState >= 0);
        if (hidden) {
            assert(spatialState == 0 && classicalState == 0); // The visible distractor must not be accepted.
        } else if (i < hiddenFrom) {
            spatialBefore += spatialState;
            classicalBefore += classicalState;
        } else {
            spatialAfter += spatialState;
            classicalAfter += classicalState;
            if (resumedAt < 0 && spatialState == 1) {
                assert(spatialResult.reacquired == 1);
                resumedAt = i;
            }
        }
        if (!hidden && i > 0 && spatialState == 1) {
            const auto expected = footprint(i);
            const double dx = (spatialResult.x + spatialResult.width / 2) * width - (expected.x + expected.width / 2.0);
            const double dy = (spatialResult.y + spatialResult.height / 2) * height - (expected.y + expected.height / 2.0);
            sumError += dx * dx + dy * dy;
        }
    }

    const int measured = spatialBefore + spatialAfter - 1;
    const double rms = measured > 0 ? std::sqrt(sumError / measured) : 999;
    std::printf("Accepted frames before/after: %s %d/%d, baseline %d/%d; reacquired frame %d; center RMS %.2f px\n",
                argc > 1 ? "XFeat" : "spatial", spatialBefore, spatialAfter, classicalBefore, classicalAfter, resumedAt, rms);
    assert(spatialBefore >= 17 && spatialAfter >= 15);
    assert(resumedAt >= visibleAgain && resumedAt <= visibleAgain + 2);
    assert(rms < 22);
}
