#include "OpenCVTrackingBridge.h"
#if defined(MS_AI_ONNX)
#include "../AITracker/AITracker.h"
#endif

#include <opencv2/calib3d.hpp>
#include <opencv2/features2d.hpp>
#include <opencv2/imgproc.hpp>
#include <opencv2/video/tracking.hpp>
#include <algorithm>
#include <cmath>
#include <iterator>
#include <memory>
#include <set>
#include <utility>
#include <vector>

int32_t ms_cv_speed_derivatives(const double *times, const double *values, size_t count,
                                int32_t method, double *slopes) {
    if (!times || !values || !slopes || count < 4 || (method != 1 && method != 2)) return 0;
    for (size_t i = 0; i < count; ++i) {
        if (!std::isfinite(times[i]) || !std::isfinite(values[i]) || (i > 0 && times[i] <= times[i - 1])) return 0;
    }
    try {
        if (method == 1) {
            cv::KalmanFilter filter(2, 1, 0, CV_64F);
            filter.measurementMatrix.at<double>(0, 0) = 1;
            filter.measurementNoiseCov.at<double>(0, 0) = 0.00035;
            cv::Mat measurement(1, 1, CV_64F);
            const auto run = [&](bool backward) {
                const size_t start = backward ? count - 1 : 0;
                filter.statePost.at<double>(0) = values[start];
                filter.statePost.at<double>(1) = 0;
                cv::setIdentity(filter.errorCovPost, cv::Scalar(0.04));
                for (size_t step = 0; step < count; ++step) {
                    const size_t i = backward ? count - 1 - step : step;
                    if (step > 0) {
                        const double dt = times[i] - times[backward ? i + 1 : i - 1];
                        filter.transitionMatrix.at<double>(0, 1) = dt;
                        cv::setIdentity(filter.processNoiseCov, cv::Scalar(0.003 * std::abs(dt)));
                        filter.predict();
                        measurement.at<double>(0) = values[i];
                        filter.correct(measurement);
                    }
                    const double velocity = filter.statePost.at<double>(1);
                    slopes[i] = backward ? 0.5 * (slopes[i] + velocity) : velocity;
                }
            };
            run(false);
            run(true);
        } else {
            size_t left = 0, right = 0;
            std::vector<cv::Point2f> samples;
            samples.reserve(43);
            for (size_t i = 0; i < count; ++i) {
                while (left < i && times[left] < times[i] - 0.55) ++left;
                while (right + 1 < count && times[right + 1] <= times[i] + 0.55) ++right;
                const size_t start = left == right && left > 0 ? left - 1 : left;
                const size_t end = left == right && right + 1 < count ? right + 1 : right;
                const size_t stride = std::max<size_t>(1, (end - start + 41) / 42);
                samples.clear();
                for (size_t j = start; j < end; j += stride) {
                    samples.emplace_back(times[j] - times[i], values[j] - values[i]);
                }
                samples.emplace_back(times[end] - times[i], values[end] - values[i]);
                cv::Vec4f fit;
                cv::fitLine(samples, fit, cv::DIST_HUBER, 0.014, 0.001, 0.001);
                slopes[i] = std::abs(fit[0]) > 0.05 ? fit[1] / fit[0] : 0;
            }
        }
        return 1;
    } catch (const cv::Exception &) { return 0; }
}

namespace {
struct Settings {
    int featureLimit;
    int minimumInliers;
    int pyramidLevels;
    float backtrackLimit;
    bool planar;
    bool recover;
    bool spatial = false;
};

struct Match {
    cv::Point2f anchor;
    cv::Point2f position;
};

struct Appearance {
    std::vector<cv::Point2f> anchors;
    cv::Mat descriptors;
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
#if defined(MS_AI_ONNX)
    std::unique_ptr<MSXFeat, decltype(&ms_xfeat_close)> xfeat{nullptr, ms_xfeat_close};
#endif
    Appearance initialAppearance;
    Appearance recentAppearance;
    bool lost = false;
    int stableFrames = 0;
    int spatialStep = 0;
    double initialArea = 0;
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
        initialArea = cv::contourArea(maskedArea());
        transform = cv::Mat::eye(3, 3, CV_64F);
        replenish(gray);
        if (settings.recover) {
            if (!neuralAppearance()) {
                orb = cv::ORB::create(500, 1.2f, 8, 12, 0, 2, cv::ORB::HARRIS_SCORE, 23, 10);
                if (settings.spatial) {
                    orb = cv::ORB::create(1100, 1.2f, 8, 9, 0, 2, cv::ORB::HARRIS_SCORE, 23, 9);
                }
            }
            initialAppearance = appearance(gray);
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

    bool neuralAppearance() const {
#if defined(MS_AI_ONNX)
        return xfeat != nullptr;
#else
        return false;
#endif
    }

    Appearance detectAppearance(const cv::Mat& gray, const cv::Mat& mask = {}) const {
        Appearance result;
#if defined(MS_AI_ONNX)
        if (xfeat) {
            constexpr int edge = 384;
            const double scale = static_cast<double>(edge) / std::max(gray.cols, gray.rows);
            const cv::Size resized(std::max(1, cvRound(gray.cols * scale)), std::max(1, cvRound(gray.rows * scale)));
            const cv::Rect inset((edge - resized.width) / 2, (edge - resized.height) / 2, resized.width, resized.height);
            cv::Mat image(edge, edge, CV_32F, cv::Scalar(114));
            cv::Mat raster;
            cv::resize(gray, raster, resized, 0, 0, scale < 1 ? cv::INTER_AREA : cv::INTER_LINEAR);
            raster.convertTo(image(inset), CV_32F);
            std::vector<MSXFeatPoint> features(1024);
            const auto count = ms_xfeat_run(xfeat.get(), image.ptr<float>(), features.data(), features.size());
            if (count < 0) return result;
            const auto sx = static_cast<float>(gray.cols) / resized.width;
            const auto sy = static_cast<float>(gray.rows) / resized.height;
            for (int index = 0; index < count; ++index) {
                const auto &feature = features[index];
                const cv::Point2f point((feature.x - inset.x + 0.5f) * sx - 0.5f, (feature.y - inset.y + 0.5f) * sy - 0.5f);
                if (!contains(gray.size(), point)) continue;
                if (!mask.empty() && !mask.at<uint8_t>(static_cast<int>(point.y), static_cast<int>(point.x))) continue;
                result.anchors.push_back(point);
                result.descriptors.push_back(cv::Mat(1, 64, CV_32F, features[index].descriptor));
            }
            return result;
        }
#endif
        std::vector<cv::KeyPoint> keys;
        orb->detectAndCompute(gray, mask, keys, result.descriptors);
        cv::KeyPoint::convert(keys, result.anchors);
        return result;
    }

    Appearance appearance(const cv::Mat& gray) const {
        auto reference = detectAppearance(gray, regionMask(gray.size(), maskedArea()));
        if (!reference.anchors.empty()) {
            std::vector<cv::Point2f> anchors;
            cv::perspectiveTransform(reference.anchors, anchors, transform.inv());
            reference.anchors = std::move(anchors);
        }
        return reference;
    }

    std::vector<Match> matchAppearance(const Appearance& reference, const Appearance& candidate) const {
        if (reference.descriptors.empty() || candidate.descriptors.rows < 2) return {};
        std::vector<std::vector<cv::DMatch>> candidates;
        cv::BFMatcher matcher(neuralAppearance() ? cv::NORM_L2 : cv::NORM_HAMMING);
        matcher.knnMatch(reference.descriptors, candidate.descriptors, candidates, 2);
        std::vector<cv::DMatch> reverse;
        if (settings.spatial || lost) matcher.match(candidate.descriptors, reference.descriptors, reverse);

        const auto ratio = neuralAppearance() ? 0.88f : 0.72f;
        std::vector<Match> matches;
        std::set<int> used;
        for (const auto& pair : candidates) {
            if (pair.size() != 2 || pair[0].distance >= ratio * pair[1].distance) continue;
            const auto& first = pair[0];
            if (!reverse.empty() && reverse[first.trainIdx].trainIdx != first.queryIdx) continue;
            if (used.insert(first.trainIdx).second) {
                matches.push_back({reference.anchors[first.queryIdx], candidate.anchors[first.trainIdx]});
            }
        }
        return matches;
    }

    bool recover(const cv::Mat& gray, MSOpenCVObservation& output) {
        const auto candidate = detectAppearance(gray);
        if (settings.spatial && solve(matchAppearance(recentAppearance, candidate), gray.size(), true, output)) {
            return true;
        }
        return solve(matchAppearance(initialAppearance, candidate), gray.size(), true, output);
    }

    bool refineSpatialBounds(const cv::Mat& color, MSOpenCVObservation& output) {
        // A turning object's current silhouette can move away from features on
        // a single visible face. Refine inside a small, motion-proposed window.
        // Explicit user outlines still follow the points they selected.
        if (!activeMask.empty() || (++spatialStep % 4 != 0 && !output.reacquired)) return false;
        const auto box = boundsOf(corners);
        if (box.width < 16 || box.height < 16) return false;
        const auto paddingX = box.width * 0.38f;
        const auto paddingY = box.height * 0.25f;
        const cv::Rect searchArea = cv::Rect(cv::Point(cvFloor(box.x - paddingX), cvFloor(box.y - paddingY)),
                                            cv::Point(cvCeil(box.br().x + paddingX), cvCeil(box.br().y + paddingY)))
                                   & cv::Rect(0, 0, color.cols, color.rows);
        if (searchArea.width < 20 || searchArea.height < 20) return false;
        const float scale = std::min(1.0f, 192.0f / std::max(searchArea.width, searchArea.height));
        cv::Mat crop, bgr;
        cv::resize(color(searchArea), crop, cv::Size(), scale, scale, cv::INTER_AREA);
        cv::cvtColor(crop, bgr, cv::COLOR_BGRA2BGR);
        cv::Mat labels(bgr.size(), CV_8U, cv::Scalar(cv::GC_PR_BGD));

        std::vector<cv::Point> polygon;
        for (const auto& point : corners) {
            polygon.emplace_back(cvRound((point.x - searchArea.x) * scale), cvRound((point.y - searchArea.y) * scale));
        }
        cv::fillConvexPoly(labels, polygon, cv::Scalar(cv::GC_PR_FGD));
        const cv::Rect frame(0, 0, bgr.cols, bgr.rows);
        cv::rectangle(labels, frame, cv::Scalar(cv::GC_BGD), 1);

        std::vector<cv::Point> seeds;
        for (const auto& point : support) {
            cv::Point local(cvRound((point.position.x - searchArea.x) * scale), cvRound((point.position.y - searchArea.y) * scale));
            // LK corners at the old box boundary can belong to the background.
            if (local.x > 1 && local.y > 1 && local.x + 2 < bgr.cols && local.y + 2 < bgr.rows &&
                cv::pointPolygonTest(polygon, local, true) >= 4 * scale) {
                labels.at<uint8_t>(local) = cv::GC_FGD;
                seeds.push_back(local);
            }
        }
        if (seeds.size() < 12) return false;

        cv::Mat foreground, background;
        try {
            cv::grabCut(bgr, labels, cv::Rect(), background, foreground, 1, cv::GC_INIT_WITH_MASK);
        } catch (const cv::Exception&) {
            return false;
        }
        cv::Mat components, stats, centers;
        const auto count = cv::connectedComponentsWithStats(labels & 1, components, stats, centers);
        std::vector<int> votes(count);
        for (const auto& seed : seeds) {
            const auto label = components.at<int>(seed);
            if (label > 0) ++votes[label];
        }
        const auto picked = std::max_element(votes.begin(), votes.end());
        if (*picked * 2 < static_cast<int>(seeds.size()) || *picked < 12) return false;
        const auto region = static_cast<int>(std::distance(votes.begin(), picked));
        const auto* properties = stats.ptr<int>(region);
        // A component that runs up to the clipped search border is incomplete.
        if (properties[cv::CC_STAT_LEFT] <= 1 || properties[cv::CC_STAT_TOP] <= 1 ||
            properties[cv::CC_STAT_LEFT] + properties[cv::CC_STAT_WIDTH] >= bgr.cols - 1 ||
            properties[cv::CC_STAT_TOP] + properties[cv::CC_STAT_HEIGHT] >= bgr.rows - 1) return false;

        const cv::Rect2f silhouette(searchArea.x + properties[cv::CC_STAT_LEFT] / scale,
                                   searchArea.y + properties[cv::CC_STAT_TOP] / scale,
                                   properties[cv::CC_STAT_WIDTH] / scale, properties[cv::CC_STAT_HEIGHT] / scale);
        const auto overlap = (box & silhouette).area();
        const auto area = silhouette.area();
        if (overlap < 0.48 * (box.area() + area - overlap) || area < box.area() * 0.55 || area > box.area() * 2.0) {
            return false;
        }

        const float weight = output.reacquired ? 0.85f : 0.66f;
        const cv::Rect2f refined(box.x + (silhouette.x - box.x) * weight, box.y + (silhouette.y - box.y) * weight,
                                 box.width + (silhouette.width - box.width) * weight,
                                 box.height + (silhouette.height - box.height) * weight);
        for (auto& point : corners) {
            point = {refined.x + (point.x - box.x) * refined.width / box.width,
                     refined.y + (point.y - box.y) * refined.height / box.height};
        }
        // Record the new extent, without increasing the feature match confidence.
        const auto normalized = [&](const cv::Point2f& point) {
            return MSOpenCVPoint{static_cast<double>(point.x) / color.cols, static_cast<double>(point.y) / color.rows};
        };
        output.x = refined.x / color.cols;
        output.y = refined.y / color.rows;
        output.width = refined.width / color.cols;
        output.height = refined.height / color.rows;
        output.top_left = normalized(corners[0]);
        output.top_right = normalized(corners[1]);
        output.bottom_right = normalized(corners[2]);
        output.bottom_left = normalized(corners[3]);
        output.scale = cv::norm(corners[1] - corners[0]) / (selection.width * color.cols);
        return true;
    }

    void advanceSpatialReference(const cv::Mat& gray, const MSOpenCVObservation& observation) {
        if (observation.reacquired || observation.confidence < 0.70 || observation.inliers < 12) {
            stableFrames = 0;
        } else if (++stableFrames == (neuralAppearance() ? 12 : 8)) {
            auto reference = appearance(gray);
            if (reference.descriptors.rows >= 12) recentAppearance = std::move(reference);
            stableFrames = 0;
        }

        // Successive views of a turning object need not share a single plane.
        // Rebase after measured motion, keeping the original identity descriptors.
        for (auto* reference : {&initialAppearance, &recentAppearance}) {
            if (reference->anchors.empty()) continue;
            std::vector<cv::Point2f> updated;
            cv::perspectiveTransform(reference->anchors, updated, transform);
            reference->anchors = std::move(updated);
        }
        anchorCorners = corners;
        anchorMask = activeMask;
        for (auto& point : support) point.anchor = point.position;
        transform = cv::Mat::eye(3, 3, CV_64F);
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
        const double threshold = settings.spatial ? 2.7 : (settings.planar ? 1.8 : 1.6);
        if (settings.planar) {
            nextTransform = cv::findHomography(anchors, positions, cv::RANSAC, threshold, inliers, 800, 0.995);
        } else {
            cv::Mat affine = settings.spatial
                ? cv::estimateAffine2D(anchors, positions, inliers, cv::RANSAC, threshold, 800, 0.995, 15)
                : cv::estimateAffinePartial2D(anchors, positions, inliers, cv::RANSAC, threshold, 800, 0.995, 15);
            if (affine.empty() || cv::determinant(affine.colRange(0, 2)) <= 0) return false;
            nextTransform = cv::Mat::eye(3, 3, CV_64F);
            affine.copyTo(nextTransform.rowRange(0, 2));
        }
        if (nextTransform.empty() || !cv::checkRange(nextTransform)) return false;
        const int count = cv::countNonZero(inliers);
        const bool confirmingIdentity = reacquired && lost;
        const int minimumInliers = confirmingIdentity ? std::max(8, settings.minimumInliers) : settings.minimumInliers;
        const double minimumRatio = confirmingIdentity ? 0.60 : 0.50;
        if (count < minimumInliers || count < static_cast<double>(matches.size()) * minimumRatio) return false;

        std::vector<cv::Point2f> nextCorners, nextMask, projected;
        cv::perspectiveTransform(anchorCorners, nextCorners, nextTransform);
        if (!anchorMask.empty()) cv::perspectiveTransform(anchorMask, nextMask, nextTransform);
        cv::perspectiveTransform(anchors, projected, nextTransform);
        const auto& footprint = nextMask.empty() ? nextCorners : nextMask;
        const auto& anchorFootprint = anchorMask.empty() ? anchorCorners : anchorMask;
        if (!std::all_of(footprint.begin(), footprint.end(), [&](const auto& point) { return contains(size, point); })
            || !cv::isContourConvex(footprint) || !cv::isContourConvex(nextCorners)) return false;
        const double anchorArea = cv::contourArea(anchorFootprint);
        const double area = cv::contourArea(footprint);
        const double areaRatio = area / initialArea;
        if (areaRatio < 0.06 || areaRatio > 16) return false;
        if (settings.spatial && !reacquired && (area < anchorArea * 0.50 || area > anchorArea * 2.0)) return false;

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
        if (cv::contourArea(hull) < anchorArea * (confirmingIdentity ? 0.07 : 0.025)) return false;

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
            std::atan2(edge.y, edge.x) * 180.0 / CV_PI, cv::norm(edge) / (selection.width * size.width),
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
            case 3: tracker->settings = {220, 8, 4, 1.25f, false, true, true}; break;
            default: return nullptr;
        }
        return tracker.release();
    } catch (...) {
        return nullptr;
    }
}

int32_t ms_cv_tracker_set_xfeat_model(MSOpenCVTracker* tracker, const char* path) {
#if defined(MS_AI_ONNX)
    if (!tracker || !path || !tracker->settings.spatial || !tracker->previous.empty()) return 0;
    tracker->xfeat.reset(ms_xfeat_open(path));
    return tracker->xfeat ? 1 : 0;
#else
    (void)tracker;
    (void)path;
    return 0;
#endif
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
        const bool accepted = (!tracker->lost && tracker->solve(tracker->opticalFlow(gray), gray.size(), false, *output))
            || (tracker->settings.recover && tracker->recover(gray, *output));
        if (!accepted) {
            tracker->lost = true;
            tracker->stableFrames = 0;
            return 0;
        }
        tracker->lost = false;
        const bool freshOutline = tracker->settings.spatial && tracker->refineSpatialBounds(color, *output);
        if (freshOutline || static_cast<int>(tracker->support.size()) < tracker->settings.featureLimit / 2) {
            tracker->replenish(gray);
        }
        if (tracker->settings.spatial) tracker->advanceSpatialReference(gray, *output);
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
