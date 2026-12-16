#ifndef MOTIONSTUDIO_OPENCV_TRACKING_BRIDGE_H
#define MOTIONSTUDIO_OPENCV_TRACKING_BRIDGE_H

#include <stddef.h>
#include <stdint.h>
#if defined(__APPLE__)
#include <CoreVideo/CoreVideo.h>
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef struct MSOpenCVTracker MSOpenCVTracker;
typedef struct MSCameraMotion MSCameraMotion;

typedef struct {
    double x;
    double y;
} MSOpenCVPoint;

typedef struct {
    double x, y, width, height;
} MSOpenCVRect;

typedef struct {
    double x;
    double y;
    double width;
    double height;
    MSOpenCVPoint top_left;
    MSOpenCVPoint top_right;
    MSOpenCVPoint bottom_right;
    MSOpenCVPoint bottom_left;
    double rotation_degrees;
    double scale;
    double error_x;
    double error_y;
    double confidence;
    int32_t inliers;
    int32_t candidates;
    int32_t reacquired;
} MSOpenCVObservation;

// The seed and returned boxes use normalized coordinates with a top-left origin.
MSOpenCVTracker *ms_cv_tracker_create(int32_t mode, double x, double y, double width, double height);
// Configure the optional XFeat appearance model on the spatial tracker before the first frame.
int32_t ms_cv_tracker_set_xfeat_model(MSOpenCVTracker *tracker, const char *path);
// Convex selection polygon in normalized top-left coordinates. Configure before the first frame.
int32_t ms_cv_tracker_set_mask(MSOpenCVTracker *tracker, const MSOpenCVPoint *points, size_t count);
// Copies the polygon from the most recent tracked frame, returning the number written.
size_t ms_cv_tracker_copy_mask(const MSOpenCVTracker *tracker, MSOpenCVPoint *points, size_t capacity);
void ms_cv_tracker_destroy(MSOpenCVTracker *tracker);
// Frame memory is borrowed only for this call. The error fields use proxy pixels.
// 1 is accepted, 0 is lost and -1 is an invalid argument or backend error.
int32_t ms_cv_tracker_step(MSOpenCVTracker *tracker, const uint8_t *bgra, int32_t width, int32_t height,
                           size_t stride, MSOpenCVObservation *observation);
#if defined(__APPLE__)
int32_t ms_cv_tracker_step_pixel_buffer(MSOpenCVTracker *tracker, CVPixelBufferRef frame,
                                       MSOpenCVObservation *observation);
#endif
const char *ms_cv_version(void);
// Estimates local derivatives on an irregular timeline. 1 uses Kalman and 2 uses Huber regression.
int32_t ms_cv_speed_derivatives(const double *times, const double *log_sizes, size_t count,
                                int32_t method, double *derivatives);
MSCameraMotion *ms_cv_camera_create(void);
void ms_cv_camera_destroy(MSCameraMotion *camera);
// Writes normalized previous-to-current translation. Zero denotes a fresh or unreliable segment.
int32_t ms_cv_camera_step(MSCameraMotion *camera, const uint8_t *bgra, int32_t width, int32_t height,
                          size_t stride, MSOpenCVPoint *motion);
// Uses verified background features while excluding the normalized subject bounds.
int32_t ms_cv_camera_step_background(MSCameraMotion *camera, const uint8_t *bgra, int32_t width, int32_t height,
                                     size_t stride, MSOpenCVRect excluded, MSOpenCVPoint *motion);
#if defined(__APPLE__)
int32_t ms_cv_camera_step_pixel_buffer(MSCameraMotion *camera, CVPixelBufferRef frame, MSOpenCVPoint *motion);
int32_t ms_cv_camera_step_background_pixel_buffer(MSCameraMotion *camera, CVPixelBufferRef frame,
                                                  MSOpenCVRect excluded, MSOpenCVPoint *motion);
#endif

#ifdef __cplusplus
}
#endif
#endif
