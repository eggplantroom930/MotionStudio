#include "OpenCVTrackingBridge.h"

#include <opencv2/calib3d.hpp>
#include <opencv2/features2d.hpp>
#include <opencv2/imgproc.hpp>
#include <opencv2/video/tracking.hpp>
#include <algorithm>
#include <cmath>
#include <memory>
#include <set>
#include <utility>
#include <vector>

namespace {
struct Settings {
    int featureLimit;
    int minimumInliers;
    int pyramidLevels;
    float backtrackLimit;
    bool planar;
    bool recover;
};

struct Match {
    cv::Point2f anchor;
    cv::Point2f position;
};

cv::Rect2f boundsOf(const std::vector<cv::Point2f>& points) {
    cv::Point2f low = points.front();
    cv::Point2f high = low;
    for (const auto& point : points) {
        low.x = std::min(low.x, point.x);
        low.y = std::min(low.y, point.y);
        high.x = std::max(high.x, point.x);
        high.y = std::max(high.y, point.y);
    }
    return cv::Rect2f(low, high);
}

bool contains(const cv::Size& size, const cv::Point2f& point) {
    return point.x >= 0 && point.x < size.width && point.y >= 0 && point.y < size.height;
}

cv::Mat regionMask(const cv::Size& size, const std::vector<cv::Point2f>& corners) {
    std::vector<cv::Point> polygon;
    for (const auto& point : corners) {
        polygon.emplace_back(cvRound(point.x), cvRound(point.y));
    }
    cv::Mat mask = cv::Mat::zeros(size, CV_8U);
    cv::fillConvexPoly(mask, polygon, cv::Scalar(255));
    return mask;
}
}

struct MSOpenCVTracker {
    Settings settings;
    cv::Rect2d selection;
    cv::Mat previous;
    cv::Mat transform;
    cv::Ptr<cv::ORB> orb;
    cv::Mat referenceDescriptors;
    std::vector<cv::KeyPoint> referenceKeys;
    std::vector<cv::Point2f> anchorCorners;
    std::vector<cv::Point2f> corners;
    std::vector<cv::Point2f> normalizedSelectionMask;
    std::vector<cv::Point2f> anchorMask;
    std::vector<cv::Point2f> activeMask;
    std::vector<Match> support;

    const std::vector<cv::Point2f>& maskedArea() const {
        return activeMask.empty() ? corners : activeMask;
    }

    void replenish(const cv::Mat& gray) {
        const int remaining = settings.featureLimit - static_cast<int>(support.size());
        if (remaining < settings.minimumInliers) return;
        cv::Mat mask = regionMask(gray.size(), maskedArea());
        const cv::Rect2f bounds = boundsOf(maskedArea());
        const int spacing = std::max(3, cvRound(std::min(bounds.width, bounds.height) / 18));
        for (const auto& point : support) {
            cv::circle(mask, point.position, spacing, cv::Scalar(0), cv::FILLED);
        }
        std::vector<cv::Point2f> found;
        cv::goodFeaturesToTrack(gray, found, remaining, 0.008, spacing, mask);
        std::vector<cv::Point2f> anchors;
        if (!found.empty()) cv::perspectiveTransform(found, anchors, transform.inv());
        for (size_t index = 0; index < found.size(); ++index) {
            support.push_back({anchors[index], found[index]});
        }
    }

    bool initialize(const cv::Mat& gray) {
        const float left = selection.x * gray.cols;
        const float top = selection.y * gray.rows;
        const float right = (selection.x + selection.width) * gray.cols;
        const float bottom = (selection.y + selection.height) * gray.rows;
        anchorCorners = {{left, top}, {right, top}, {right, bottom}, {left, bottom}};
        corners = anchorCorners;
        for (const auto& point : normalizedSelectionMask) {
            anchorMask.emplace_back(point.x * gray.cols, point.y * gray.rows);
        }
        activeMask = anchorMask;
        transform = cv::Mat::eye(3, 3, CV_64F);
        replenish(gray);
        if (settings.recover) {
            orb = cv::ORB::create(500, 1.2f, 8, 12, 0, 2, cv::ORB::HARRIS_SCORE, 23, 10);
            orb->detectAndCompute(gray, regionMask(gray.size(), maskedArea()), referenceKeys, referenceDescriptors);
        }
        previous = gray;
        return static_cast<int>(support.size()) >= settings.minimumInliers;
    }

    std::vector<Match> opticalFlow(const cv::Mat& gray) const {
        if (support.empty()) return {};
        std::vector<cv::Point2f> positions;
        for (const auto& point : support) positions.push_back(point.position);
        std::vector<cv::Point2f> forward, backward;
        std::vector<uint8_t> status, reverseStatus;
        std::vector<float> error;
        const cv::Size window(21, 21);
        cv::calcOpticalFlowPyrLK(previous, gray, positions, forward, status, error, window, settings.pyramidLevels);

        std::vector<cv::Point2f> verified;
        std::vector<size_t> indices;
        for (size_t index = 0; index < forward.size(); ++index) {
            if (status[index] && error[index] <= 32 && contains(gray.size(), forward[index])) {
                verified.push_back(forward[index]);
                indices.push_back(index);
            }
        }
        if (verified.empty()) return {};
        cv::calcOpticalFlowPyrLK(gray, previous, verified, backward, reverseStatus, error, window, settings.pyramidLevels);

        std::vector<Match> matches;
        for (size_t index = 0; index < verified.size(); ++index) {
            const auto& original = support[indices[index]];
            if (reverseStatus[index] && cv::norm(backward[index] - original.position) <= settings.backtrackLimit) {
                matches.push_back({original.anchor, verified[index]});
            }
        }
        return matches;
    }

    std::vector<Match> recoverMatches(const cv::Mat& gray) const {
        if (referenceDescriptors.empty()) return {};
        std::vector<cv::KeyPoint> keys;
        cv::Mat descriptors;
        orb->detectAndCompute(gray, cv::noArray(), keys, descriptors);
        if (descriptors.rows < 2) return {};
        std::vector<std::vector<cv::DMatch>> candidates;
        cv::BFMatcher(cv::NORM_HAMMING).knnMatch(referenceDescriptors, descriptors, candidates, 2);

        std::vector<Match> matches;
        std::set<int> used;
        for (const auto& pair : candidates) {
            if (pair.size() == 2 && pair[0].distance < 0.72f * pair[1].distance && used.insert(pair[0].trainIdx).second) {
                matches.push_back({referenceKeys[pair[0].queryIdx].pt, keys[pair[0].trainIdx].pt});
            }
        }
        return matches;
    }

    bool solve(const std::vector<Match>& matches, const cv::Size& size, bool reacquired, MSOpenCVObservation& output) {
        if (static_cast<int>(matches.size()) < settings.minimumInliers) return false;
        std::vector<cv::Point2f> anchors, positions;
        for (const auto& point : matches) {
            anchors.push_back(point.anchor);
            positions.push_back(point.position);
        }
        cv::Mat inliers;
        cv::Mat nextTransform;
        const double threshold = settings.planar ? 1.8 : 1.6;
        if (settings.planar) {
            nextTransform = cv::findHomography(anchors, positions, cv::RANSAC, threshold, inliers, 800, 0.995);
        } else {
            cv::Mat affine = cv::estimateAffinePartial2D(anchors, positions, inliers, cv::RANSAC, threshold, 800, 0.995, 15);
            if (affine.empty()) return false;
            nextTransform = cv::Mat::eye(3, 3, CV_64F);
            affine.copyTo(nextTransform.rowRange(0, 2));
        }
        if (nextTransform.empty() || !cv::checkRange(nextTransform)) return false;
        const int count = cv::countNonZero(inliers);
        if (count < settings.minimumInliers || count * 2 < static_cast<int>(matches.size())) return false;

        std::vector<cv::Point2f> nextCorners, nextMask, projected;
        cv::perspectiveTransform(anchorCorners, nextCorners, nextTransform);
        if (!anchorMask.empty()) cv::perspectiveTransform(anchorMask, nextMask, nextTransform);
        cv::perspectiveTransform(anchors, projected, nextTransform);
        const auto& footprint = nextMask.empty() ? nextCorners : nextMask;
        const auto& anchorFootprint = anchorMask.empty() ? anchorCorners : anchorMask;
        if (!std::all_of(footprint.begin(), footprint.end(), [&](const auto& point) { return contains(size, point); })
            || !cv::isContourConvex(footprint) || !cv::isContourConvex(nextCorners)) return false;
        const double initialArea = cv::contourArea(anchorFootprint);
        const double areaRatio = cv::contourArea(footprint) / initialArea;
        if (areaRatio < 0.06 || areaRatio > 16) return false;

        std::vector<cv::Point2f> covered;
        std::vector<Match> nextSupport;
        double squaredX = 0, squaredY = 0;
        for (size_t index = 0; index < matches.size(); ++index) {
            if (!inliers.ptr<uint8_t>()[index]) continue;
            const auto error = projected[index] - positions[index];
            squaredX += error.x * error.x;
            squaredY += error.y * error.y;
            covered.push_back(anchors[index]);
            nextSupport.push_back(matches[index]);
        }
        std::vector<cv::Point2f> hull;
        cv::convexHull(covered, hull);
        if (cv::contourArea(hull) < initialArea * 0.025) return false;

        transform = nextTransform;
        support = std::move(nextSupport);
        corners = std::move(nextCorners);
        activeMask = std::move(nextMask);
        const cv::Rect2f bounds = boundsOf(maskedArea());
        const auto edge = corners[1] - corners[0];
        const auto normalized = [&](const cv::Point2f& point) {
            return MSOpenCVPoint{static_cast<double>(point.x) / size.width, static_cast<double>(point.y) / size.height};
        };
        output = {
            bounds.x / size.width, bounds.y / size.height, bounds.width / size.width, bounds.height / size.height,
            normalized(corners[0]), normalized(corners[1]), normalized(corners[2]), normalized(corners[3]),
            std::atan2(edge.y, edge.x) * 180.0 / CV_PI, cv::norm(edge) / cv::norm(anchorCorners[1] - anchorCorners[0]),
            std::sqrt(squaredX / count), std::sqrt(squaredY / count),
            static_cast<double>(count) / matches.size() / (1 + std::sqrt((squaredX + squaredY) / count) / 4),
            count, static_cast<int32_t>(matches.size()), reacquired ? 1 : 0
        };
        return true;
    }
};

MSOpenCVTracker* ms_cv_tracker_create(int32_t mode, double x, double y, double width, double height) {
    if (!(x >= 0 && y >= 0 && width > 0 && height > 0 && x + width <= 1.000001 && y + height <= 1.000001)) return nullptr;
    try {
        auto tracker = std::make_unique<MSOpenCVTracker>();
        tracker->selection = {x, y, width, height};
        switch (mode) {
            case 0: tracker->settings = {64, 4, 2, 1.1f, false, false}; break;
            case 1: tracker->settings = {160, 6, 3, 0.8f, false, true}; break;
            case 2: tracker->settings = {220, 8, 3, 0.8f, true, true}; break;
            default: return nullptr;
        }
        return tracker.release();
    } catch (...) {
        return nullptr;
    }
}

int32_t ms_cv_tracker_set_mask(MSOpenCVTracker* tracker, const MSOpenCVPoint* points, size_t count) {
    if (!tracker || !points || count < 3 || count > 32 || !tracker->previous.empty()) return 0;
    try {
        std::vector<cv::Point2f> polygon;
        polygon.reserve(count);
        for (size_t i = 0; i < count; ++i) {
            const auto& point = points[i];
            if (!(point.x >= -0.000001 && point.y >= -0.000001 && point.x <= 1.000001 && point.y <= 1.000001)) return 0;
            polygon.emplace_back(std::clamp(point.x, 0.0, 1.0), std::clamp(point.y, 0.0, 1.0));
        }
        if (!cv::isContourConvex(polygon) || cv::contourArea(polygon) < 0.0000001) return 0;
        tracker->normalizedSelectionMask = std::move(polygon);
        return 1;
    } catch (...) {
        return 0;
    }
}

size_t ms_cv_tracker_copy_mask(const MSOpenCVTracker* tracker, MSOpenCVPoint* points, size_t capacity) {
    if (!tracker || tracker->previous.empty() || !points || tracker->activeMask.size() > capacity) return 0;
    for (size_t i = 0; i < tracker->activeMask.size(); ++i) {
        points[i] = {static_cast<double>(tracker->activeMask[i].x) / tracker->previous.cols,
                     static_cast<double>(tracker->activeMask[i].y) / tracker->previous.rows};
    }
    return tracker->activeMask.size();
}

void ms_cv_tracker_destroy(MSOpenCVTracker* tracker) {
    delete tracker;
}

int32_t ms_cv_tracker_step(MSOpenCVTracker* tracker, const uint8_t* bgra, int32_t width, int32_t height,
                           size_t stride, MSOpenCVObservation* output) {
    if (!tracker || !bgra || !output || width <= 0 || height <= 0 || stride < static_cast<size_t>(width) * 4) return -1;
    *output = {};
    try {
        cv::Mat color(height, width, CV_8UC4, const_cast<uint8_t*>(bgra), stride);
        cv::Mat gray;
        cv::cvtColor(color, gray, cv::COLOR_BGRA2GRAY);
        if (tracker->previous.empty()) return tracker->initialize(gray) ? 1 : 0;
        if (gray.size() != tracker->previous.size()) return -1;
        const bool accepted = tracker->solve(tracker->opticalFlow(gray), gray.size(), false, *output)
            || (tracker->settings.recover && tracker->solve(tracker->recoverMatches(gray), gray.size(), true, *output));
        if (!accepted) return 0;
        if (static_cast<int>(tracker->support.size()) < tracker->settings.featureLimit / 2) {
            tracker->replenish(gray);
        }
        tracker->previous = gray;
        return 1;
    } catch (...) {
        return -1;
    }
}

const char* ms_cv_version(void) {
    return CV_VERSION;
}

struct MSCameraMotion {
    cv::Mat previous;
    cv::Mat window;
    cv::Mat previousBackground;
    cv::Rect recentExclusion;
};

MSCameraMotion* ms_cv_camera_create() {
    try { return new MSCameraMotion(); }
    catch (...) { return nullptr; }
}

void ms_cv_camera_destroy(MSCameraMotion* camera) { delete camera; }

int32_t ms_cv_camera_step(MSCameraMotion* camera, const uint8_t* bgra, int32_t width, int32_t height,
                          size_t stride, MSOpenCVPoint* motion) {
    if (!camera || !bgra || !motion || width < 4 || height < 4 || stride < static_cast<size_t>(width) * 4) return -1;
    *motion = {};
    try {
        cv::Mat color(height, width, CV_8UC4, const_cast<uint8_t*>(bgra), stride);
        cv::Mat gray, current;
        cv::cvtColor(color, gray, cv::COLOR_BGRA2GRAY);
        gray.convertTo(current, CV_32F, 1.0 / 255);
        if (camera->window.size() != current.size()) {
            cv::createHanningWindow(camera->window, current.size(), CV_32F);
            camera->previous.release();
        }
        current -= cv::mean(current)[0];
        cv::multiply(current, camera->window, current);
        auto previous = std::exchange(camera->previous, current);
        if (previous.empty()) return 0;
        double response;
        const auto shift = cv::phaseCorrelate(previous, current, cv::noArray(), &response);
        if (!(response >= 0.26 && std::abs(shift.x) < width * 0.15 && std::abs(shift.y) < height * 0.15)) return 0;
        *motion = {shift.x / width, shift.y / height};
        return 1;
    } catch (...) {
        return -1;
    }
}

namespace {
cv::Rect pixelExclusion(MSOpenCVRect excluded, cv::Size size) {
    if (!(excluded.width > 0 && excluded.height > 0)) return {};
    const double dx = excluded.width * 0.12, dy = excluded.height * 0.12;
    const int x = cvFloor(std::clamp(excluded.x - dx, 0.0, 1.0) * size.width);
    const int y = cvFloor(std::clamp(excluded.y - dy, 0.0, 1.0) * size.height);
    const int right = cvCeil(std::clamp(excluded.x + excluded.width + dx, 0.0, 1.0) * size.width);
    const int bottom = cvCeil(std::clamp(excluded.y + excluded.height + dy, 0.0, 1.0) * size.height);
    return {x, y, right - x, bottom - y};
}

float median(std::vector<float>& values) {
    auto middle = values.begin() + values.size() / 2;
    std::nth_element(values.begin(), middle, values.end());
    return *middle;
}
}

int32_t ms_cv_camera_step_background(MSCameraMotion* camera, const uint8_t* bgra, int32_t width, int32_t height,
                                     size_t stride, MSOpenCVRect excluded, MSOpenCVPoint* motion) {
    if (!camera || !bgra || !motion || width < 4 || height < 4 || stride < static_cast<size_t>(width) * 4) return -1;
    *motion = {};
    try {
        cv::Mat gray;
        cv::cvtColor(cv::Mat(height, width, CV_8UC4, const_cast<uint8_t*>(bgra), stride), gray, cv::COLOR_BGRA2GRAY);
        const auto currentExclusion = pixelExclusion(excluded, gray.size());
        const auto previousExclusion = std::exchange(camera->recentExclusion, currentExclusion);
        const auto previous = std::exchange(camera->previousBackground, gray);
        if (previous.empty() || previous.size() != gray.size()) return 0;
        cv::Mat mask(gray.size(), CV_8U, cv::Scalar(255));
        if (!previousExclusion.empty()) mask(previousExclusion).setTo(0);

        std::vector<cv::Point2f> start, next, matched, back;
        cv::goodFeaturesToTrack(previous, start, 240, 0.008, 8, mask);
        if (start.size() < 10) return 0;
        std::vector<uint8_t> status, reverseStatus;
        std::vector<float> error;
        cv::calcOpticalFlowPyrLK(previous, gray, start, next, status, error);
        std::vector<size_t> indices;
        for (size_t i = 0; i < next.size(); ++i) {
            if (!status[i] || error[i] > 24 || !contains(gray.size(), next[i])) continue;
            if (currentExclusion.contains(cv::Point(next[i]))) continue;
            indices.push_back(i);
            matched.push_back(next[i]);
        }
        if (matched.size() < 10) return 0;
        cv::calcOpticalFlowPyrLK(gray, previous, matched, back, reverseStatus, error);

        std::vector<cv::Point2f> offsets, anchors;
        std::vector<float> xs, ys;
        for (size_t i = 0; i < matched.size(); ++i) {
            const auto point = start[indices[i]];
            if (!reverseStatus[i] || cv::norm(back[i] - point) > 0.9) continue;
            const auto delta = matched[i] - point;
            xs.push_back(delta.x);
            ys.push_back(delta.y);
            offsets.push_back(delta);
            anchors.push_back(point);
        }
        if (anchors.size() < 10) return 0;
        const cv::Point2f robust(median(xs), median(ys));
        cv::Point2d sum;
        size_t inliers = 0;
        unsigned quadrants = 0;
        for (size_t i = 0; i < offsets.size(); ++i) {
            if (cv::norm(offsets[i] - robust) > 1.8) continue;
            sum.x += offsets[i].x;
            sum.y += offsets[i].y;
            ++inliers;
            const unsigned quadrant = (anchors[i].x >= width / 2) + 2 * (anchors[i].y >= height / 2);
            quadrants |= 1u << quadrant;
        }
        if (inliers < 10 || inliers * 2 < offsets.size() || !(quadrants & (quadrants - 1))) return 0;
        const double dx = sum.x / inliers / width, dy = sum.y / inliers / height;
        if (std::abs(dx) >= 0.15 || std::abs(dy) >= 0.15) return 0;
        *motion = {dx, dy};
        return 1;
    } catch (...) {
        return -1;
    }
}
